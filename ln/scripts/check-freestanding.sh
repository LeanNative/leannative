#!/usr/bin/env bash
# Freestanding execution gate (#158 item 4):
# Compiles Tests.FreestandingProbe + all transitive Init.* modules via lean-silicon WITHOUT
# `--no-init`, links ONLY against `mini_rt.o` + `mini_supp.o` + `rt/freestanding_main.c` + system
# libc (ZERO libleanrt, libInit, libStd, libgmp, libuv, libc++, libleanshared), checks dynamic
# dependencies, runs real Init + module initializers, and asserts exact output + zero leaks.
#
# Expanding this gate from the `prelude` probe to full `LN.Core` + `LN.UI` is tracked in
# https://github.com/leanplusplus/lean-silicon/issues/7 (compile-module `___boxed` wrapper
# emission for extern/cross-module symbols and remaining pure Init runtime helpers).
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
mkdir -p "$TMP/init-objs" "$TMP/init-err"

# 1. Discover transitive Init.* closure of Tests/FreestandingProbe.lean.
python3 - "$SYSROOT" "$TMP" "$ROOT/Tests/FreestandingProbe.lean" <<'PY'
import os, re, sys
sysroot, tmp, entry = sys.argv[1], sys.argv[2], sys.argv[3]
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
    p = os.path.join(src_root, mod.replace('.', '/') + '.lean')
    if not os.path.exists(p):
        return
    for imp in parse_imports(p):
        dfs(imp)
    visited.append(mod)
for imp in parse_imports(entry):
    dfs(imp)
with open(os.path.join(tmp, "init_mods.txt"), "w") as out:
    out.write("\n".join(visited) + "\n")
print(f"check-freestanding: compiling {len(visited)} transitive Init.* modules (no --no-init)...")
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
    "$LS" "${flags[@]}" --no-main --quiet compile-module "$m" "$TMP/init-objs/$base.o" >/dev/null 2>"$TMP/init-err/$base.err"
    rc=$?
    if [ $rc -ne 0 ]; then
      echo "check-freestanding: compile-module $m failed (rc=$rc)" >&2
      cat "$TMP/init-err/$base.err" >&2
      exit 1
    fi
    if grep -q "PANIC" "$TMP/init-err/$base.err"; then
      echo "check-freestanding: PANIC in compile-module $m:" >&2
      head -n 10 "$TMP/init-err/$base.err" >&2
      exit 1
    fi
  '\'' _ {}
' _ "$JOBS" "${SILICON_FLAGS[@]}"

# 3. Compile Tests.FreestandingProbe via lean-silicon (no --no-init).
lake env "$LS" "${SILICON_FLAGS[@]}" --no-main --quiet \
  --setup ".lake/build/ir/Tests/FreestandingProbe.setup.json" \
  compile-file "Tests/FreestandingProbe.lean" "$TMP/Tests_FreestandingProbe.o" >/dev/null 2>"$TMP/probe.err"
if grep -q "PANIC" "$TMP/probe.err"; then
  echo "check-freestanding: PANIC compiling Tests.FreestandingProbe:" >&2
  cat "$TMP/probe.err" >&2
  exit 1
fi

# 4. Emit MiniRt and link freestanding binary (ZERO libleanrt/libInit/libStd/libgmp/libuv/libc++).
"$LS" "${SILICON_FLAGS[@]}" --quiet emit-mini-rt --small-nat "$TMP/minirt.o" >/dev/null
"${CC_CMD[@]}" -DHOSTED -c rt/mini_supp.c -o "$TMP/mini_supp.o"
"${CC_CMD[@]}" -c rt/freestanding_main.c -o "$TMP/freestanding_main.o"
"${CC_CMD[@]}" "${LINK_FLAGS[@]}" \
  "$TMP/freestanding_main.o" "$TMP/mini_supp.o" "$TMP/minirt.o" \
  "$TMP/Tests_FreestandingProbe.o" "$TMP"/init-objs/*.o \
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
case "$OUT" in
  "freestanding: PASS (4/4 checks=0x3f, "*"transient_live=0)") ;;
  *)
    echo "check-freestanding: unexpected output: $OUT" >&2
    exit 1
    ;;
esac
