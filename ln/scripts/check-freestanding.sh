#!/usr/bin/env bash
# Freestanding execution gate (#158):
# Compiles real LN.Core + LN.UI + LN.Render + Tests.Simple + Tests.FreestandingProbe AND all
# transitive Init.* modules via lean-silicon WITHOUT `--no-init`, links ONLY against `mini_rt.o` +
# `mini_supp.o` + `rt/freestanding_main.c` + system libc (ZERO libleanrt, libInit, libStd, libgmp,
# libuv, libc++, libleanshared), checks dynamic dependencies, runs real Init + module initializers,
# verifies bit-for-bit digest parity against the Lean interpreter, and asserts zero transient leaks.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

LS="${LEAN_SILICON:?set LEAN_SILICON to the lean-silicon binary}"
[ -x "$LS" ] || { echo "check-freestanding: LEAN_SILICON is not executable: $LS" >&2; exit 2; }

OS="$(uname -s)"
ARCH="$(uname -m)"
if [ "$OS" = "Darwin" ] && [ "$ARCH" = "arm64" ]; then
  SILICON_FLAGS=(--arch arm64 --format macho64 --platform macos --minos 15.0)
  CC_CMD=(xcrun clang -arch arm64 -mmacosx-version-min=15.0 -O2 -Wall -Wextra -Werror)
  LINK_FLAGS=(-Wl,-dead_strip)
  JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "x86_64" ]; then
  SILICON_FLAGS=(--arch x86_64 --format elf64)
  CC_CMD=(cc -O2 -Wall -Wextra -Werror -ffunction-sections -fdata-sections)
  LINK_FLAGS=(-Wl,--gc-sections -no-pie)
  JOBS="$(nproc 2>/dev/null || echo 4)"
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "aarch64" ]; then
  SILICON_FLAGS=(--arch arm64 --format elf64)
  CC_CMD=(cc -O2 -Wall -Wextra -Werror -ffunction-sections -fdata-sections)
  LINK_FLAGS=(-Wl,--gc-sections -no-pie)
  JOBS="$(nproc 2>/dev/null || echo 4)"
else
  echo "check-freestanding: unsupported host $OS $ARCH" >&2
  exit 2
fi

lake build Tests.FreestandingProbe >/dev/null

SYSROOT="$(lake env lean --print-prefix)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/init-objs" "$TMP/ln-objs" "$TMP/err"

# 1. Discover transitive runtime closure (local LN.*/Tests.* + pure Init.*) of Tests.FreestandingProbe.
python3 - "$SYSROOT" "$ROOT" "$TMP" "Tests.FreestandingProbe" <<'PY'
import os, re, sys
sysroot, root, tmp, entry = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
src_root = os.path.join(sysroot, "src/lean")
def parse_imports(path):
    imps = []
    with open(path) as f:
        for line in f:
            s = line.strip()
            m = re.match(r'^(?:public\s+|private\s+)?(meta\s+)?import\s+(?:all\s+)?([A-Za-z0-9_.]+)', s)
            if m and not m.group(1):
                imps.append(m.group(2))
    return imps
visited, seen = [], set()
def dfs(mod):
    if mod in seen:
        return
    seen.add(mod)
    p_local = os.path.join(root, mod.replace('.', '/') + '.lean')
    p_sys = os.path.join(src_root, mod.replace('.', '/') + '.lean')
    p = p_local if os.path.exists(p_local) else p_sys
    if not os.path.exists(p):
        return
    for imp in parse_imports(p):
        dfs(imp)
    visited.append(mod)
dfs(entry)
init_mods = [m for m in visited if m.startswith("Init")]
ln_mods = [m for m in visited if not m.startswith("Init")]
forbidden = [m for m in init_mods if m == "Init.System.IO" or m.startswith("Init.System.IO.") or m == "Init.GrindInstances"]
if forbidden:
    raise SystemExit(f"check-freestanding: forbidden runtime imports in closure: {forbidden}")
with open(os.path.join(tmp, "init_mods.txt"), "w") as out:
    out.write("\n".join(init_mods) + "\n")
with open(os.path.join(tmp, "ln_mods.txt"), "w") as out:
    out.write("\n".join(ln_mods) + "\n")
print(f"check-freestanding: compiling {len(ln_mods)} LN/Tests + {len(init_mods)} transitive Init.* modules (no --no-init)...")
PY

# 2. Compile every transitive Init.* module with lean-silicon (no --no-init, 0 PANICs).
export LS TMP
lake env bash -c '
  JOBS="$1"; shift
  HOST_FLAGS=("$@")
  export HOST_FLAGS_STR="${HOST_FLAGS[*]}"
  cat "$TMP/init_mods.txt" | xargs -P "$JOBS" -I {} bash -c '\''
    m="$1"
    base="${m//./_}"
    read -ra flags <<< "$HOST_FLAGS_STR"
    "$LS" "${flags[@]}" --no-main --quiet compile-module "$m" "$TMP/init-objs/$base.o" >/dev/null 2>"$TMP/err/init_$base.err"
    rc=$?
    if [ $rc -ne 0 ]; then
      echo "check-freestanding: compile-module $m failed (rc=$rc)" >&2
      cat "$TMP/err/init_$base.err" >&2
      exit 1
    fi
    if grep -q "PANIC" "$TMP/err/init_$base.err"; then
      echo "check-freestanding: PANIC in compile-module $m:" >&2
      head -n 10 "$TMP/err/init_$base.err" >&2
      exit 1
    fi
  '\'' _ {}
' _ "$JOBS" "${SILICON_FLAGS[@]}"

# 3. Compile every local LN.Core / LN.UI / LN.Render / Tests.Simple / Tests.FreestandingProbe module (no --no-init).
lake env bash -c '
  JOBS="$1"; shift
  HOST_FLAGS=("$@")
  export HOST_FLAGS_STR="${HOST_FLAGS[*]}"
  cat "$TMP/ln_mods.txt" | xargs -P "$JOBS" -I {} bash -c '\''
    m="$1"
    base="${m//./_}"
    rel="${m//.//}"
    read -ra flags <<< "$HOST_FLAGS_STR"
    "$LS" "${flags[@]}" --no-main --quiet \
      --setup ".lake/build/ir/$rel.setup.json" \
      compile-file "$rel.lean" "$TMP/ln-objs/$base.o" >/dev/null 2>"$TMP/err/ln_$base.err"
    rc=$?
    if [ $rc -ne 0 ]; then
      echo "check-freestanding: compile-file $rel.lean failed (rc=$rc)" >&2
      cat "$TMP/err/ln_$base.err" >&2
      exit 1
    fi
    if grep -q "PANIC" "$TMP/err/ln_$base.err"; then
      echo "check-freestanding: PANIC compiling $rel.lean:" >&2
      head -n 10 "$TMP/err/ln_$base.err" >&2
      exit 1
    fi
  '\'' _ {}
' _ "$JOBS" "${SILICON_FLAGS[@]}"

# 4. Emit MiniRt and link freestanding binary (ZERO libleanrt/libInit/libStd/libgmp/libuv/libc++).
"$LS" "${SILICON_FLAGS[@]}" --quiet emit-mini-rt --small-nat "$TMP/minirt.o" >/dev/null
"${CC_CMD[@]}" -DHOSTED -c rt/mini_supp.c -o "$TMP/mini_supp.o"
"${CC_CMD[@]}" -c rt/freestanding_main.c -o "$TMP/freestanding_main.o"
"${CC_CMD[@]}" "${LINK_FLAGS[@]}" \
  "$TMP/freestanding_main.o" "$TMP/mini_supp.o" "$TMP/minirt.o" \
  "$TMP"/ln-objs/*.o "$TMP"/init-objs/*.o \
  -o "$TMP/freestanding"

# 5. Verify dynamic library dependencies contain ONLY system libc / libSystem.
if [ "$OS" = "Darwin" ]; then
  DEPS="$(otool -L "$TMP/freestanding" | tail -n +2 | awk '{print $1}')"
  BAD="$(printf '%s\n' "$DEPS" | grep -v '^/usr/lib/libSystem\.B\.dylib$' || true)"
  if [ -n "$BAD" ]; then
    echo "check-freestanding: unexpected macOS dynamic dependencies:" >&2
    printf '%s\n' "$BAD" >&2
    exit 1
  fi
  echo "check-freestanding: otool -L clean (only /usr/lib/libSystem.B.dylib)"
else
  DEPS="$(ldd "$TMP/freestanding" | awk '{print $1}')"
  BAD="$(printf '%s\n' "$DEPS" | grep -Ev '^(linux-vdso\.so\.1|libc\.so\.[0-9]+|libm\.so\.[0-9]+|(/lib[^ ]*/)?ld-linux[^ ]*|statically)$' || true)"
  if [ -n "$BAD" ]; then
    echo "check-freestanding: unexpected Linux dynamic dependencies:" >&2
    ldd "$TMP/freestanding" >&2
    exit 1
  fi
  if ldd "$TMP/freestanding" | grep -Eq 'liblean|libgmp|libuv|libstdc\+\+|libc\+\+'; then
    echo "check-freestanding: forbidden runtime library linked:" >&2
    ldd "$TMP/freestanding" >&2
    exit 1
  fi
  echo "check-freestanding: ldd clean (system libc only)"
fi

# 6. Execute freestanding binary and assert exact expected output + zero transient leaks.
OUT="$("$TMP/freestanding")"
echo "$OUT"

# 7. Cross-check bit-for-bit parity against the Lean interpreter on the exact same seeds.
REF="$(lake env lean --stdin <<'LEAN'
import Tests.FreestandingProbe
open Tests.FreestandingProbe
private def hex64 (x : UInt64) : String :=
  let s := String.ofList (Nat.toDigits 16 x.toNat)
  String.ofList (List.replicate (16 - s.length) '0') ++ s
#eval IO.println s!"digests={hex64 (digest 0x2A)},{hex64 (digest 0x7F)},{hex64 (digest 0x00)},{hex64 (digest 0xFF)}, warmup={hex64 (digest 0x11)}"
LEAN
)"
REF_LINE="$(printf '%s\n' "$REF" | grep '^digests=' | head -n 1)"
[ -n "$REF_LINE" ] || { echo "check-freestanding: failed to compute Lean reference digests" >&2; exit 1; }

case "$OUT" in
  "freestanding: PASS (8/8 checks=0xff, ${REF_LINE}, "*"transient_live=0)")
    echo "check-freestanding: bit-for-bit parity with Lean interpreter verified ($REF_LINE)"
    ;;
  *)
    echo "check-freestanding: output mismatch (expected ${REF_LINE} and transient_live=0): $OUT" >&2
    exit 1
    ;;
esac
