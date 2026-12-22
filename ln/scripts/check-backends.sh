#!/usr/bin/env bash
# Compare core + UI output compiled through C vs lean-silicon byte-for-byte.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

LS="${LEAN_SILICON:?set LEAN_SILICON to the lean-silicon binary}"
[ -x "$LS" ] || { echo "check-backends: LEAN_SILICON is not executable: $LS" >&2; exit 2; }

lake build Tests.BackendProbe >/dev/null

SYSROOT="$(lake env lean --print-prefix)"
INC="$SYSROOT/include"
LIBDIR="$SYSROOT/lib/lean"
OS="$(uname -s)"
ARCH="$(uname -m)"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/c" "$TMP/silicon" "$TMP/logs"

MODS=(
  LN/Core/Codec
  LN/Core/Schema
  LN/Core/Tree
  LN/Core/Check
  LN/Core/Wire
  LN/Core/Sat
  LN/UI/Types
  LN/UI
  Tests/Simple
  Tests/BackendProbe
)

CXX_STATIC=()
if [ "$OS" = "Darwin" ] && [ "$ARCH" = "arm64" ]; then
  SILICON_FLAGS=(--arch arm64 --format macho64 --platform macos --minos 15.0)
  CC_CMD=(xcrun clang -arch arm64 -mmacosx-version-min=15.0 -O2 -DNDEBUG -w)
  SHIM_CC="xcrun clang -arch arm64"
  LINK_FLAGS=(-Wl,-dead_strip)
  EXTRA_LIBS=(-lc++ -liconv)
elif [ "$OS" = "Linux" ] && { [ "$ARCH" = "x86_64" ] || [ "$ARCH" = "aarch64" ]; }; then
  if [ "$ARCH" = "x86_64" ]; then
    SILICON_FLAGS=(--arch x86_64 --format elf64)
  else
    SILICON_FLAGS=(--arch arm64 --format elf64)
  fi
  # Compile with host cc so standard C headers (stddef.h, glibc) resolve cleanly;
  # link Lean's bundled static libc++ archives so libcadical.a / libleanrt.a resolve std::__1::*.
  CC_BIN="cc"
  CC_CMD=("$CC_BIN" -O2 -DNDEBUG -w -ffunction-sections -fdata-sections)
  SHIM_CC="$CC_BIN"
  LINK_FLAGS=(-Wl,--gc-sections)
  CXX_DYNAMIC=()
  for lib in libc++.a libc++abi.a libunwind.a; do
    if [ -f "$SYSROOT/lib/$lib" ]; then
      CXX_STATIC+=("$SYSROOT/lib/$lib")
    elif [ -f "$SYSROOT/lib/libc/$lib" ]; then
      CXX_STATIC+=("$SYSROOT/lib/libc/$lib")
    fi
  done
  if [ ${#CXX_STATIC[@]} -eq 0 ]; then
    for dir in "$SYSROOT/lib" "$SYSROOT/lib/libc"; do
      if [ -f "$dir/libc++.so" ] || [ -f "$dir/libc++.so.1" ]; then
        CXX_DYNAMIC+=(-L"$dir" -Wl,-rpath,"$dir")
      fi
    done
    if [ ${#CXX_DYNAMIC[@]} -gt 0 ]; then
      CXX_DYNAMIC+=(-lc++)
    else
      CXX_DYNAMIC=(-lstdc++)
    fi
  fi
  EXTRA_LIBS=("${CXX_DYNAMIC[@]}" -lm -ldl -lpthread)
else
  echo "check-backends: unsupported host $OS $ARCH" >&2
  exit 2
fi

SHIM_CC="$SHIM_CC" python3 "$ROOT/scripts/gen_shim.py" "$INC/lean/lean.h" "$TMP/shim.c" >/dev/null
"${CC_CMD[@]}" -I"$INC" -c "$TMP/shim.c" -o "$TMP/shim.o"

C_OBJS=("$TMP/shim.o")
S_OBJS=("$TMP/shim.o")

for m in "${MODS[@]}"; do
  base="${m//\//_}"
  mainflag=(--no-main)
  if [ "$m" = "Tests/BackendProbe" ]; then
    mainflag=()
  fi
  "${CC_CMD[@]}" -I"$INC" -c ".lake/build/ir/$m.c" -o "$TMP/c/$base.o"
  C_OBJS+=("$TMP/c/$base.o")
  lake env "$LS" "${SILICON_FLAGS[@]}" ${mainflag[@]+"${mainflag[@]}"} --quiet \
    --setup ".lake/build/ir/$m.setup.json" \
    compile-file "$m.lean" "$TMP/silicon/$base.o" > "$TMP/logs/silicon-$base.log" 2>&1 \
    || { echo "check-backends: lean-silicon failed on $m" >&2; cat "$TMP/logs/silicon-$base.log" >&2; exit 1; }
  S_OBJS+=("$TMP/silicon/$base.o")
done

LIBS=()
for lib in libStd.a libInit.a libleanrt.a libcadical.a libgmp.a libuv.a; do
  if [ -f "$LIBDIR/$lib" ]; then
    LIBS+=("$LIBDIR/$lib")
  elif [ -f "$SYSROOT/lib/$lib" ]; then
    LIBS+=("$SYSROOT/lib/$lib")
  fi
done

if [ "$OS" = "Darwin" ]; then
  "${CC_CMD[@]}" "${LINK_FLAGS[@]}" -o "$TMP/probe-c" "${C_OBJS[@]}" "${LIBS[@]}" "${EXTRA_LIBS[@]}"
  "${CC_CMD[@]}" "${LINK_FLAGS[@]}" -o "$TMP/probe-silicon" "${S_OBJS[@]}" "${LIBS[@]}" "${EXTRA_LIBS[@]}"
else
  "${CC_CMD[@]}" "${LINK_FLAGS[@]}" -o "$TMP/probe-c" "${C_OBJS[@]}" -Wl,--start-group "${LIBS[@]}" ${CXX_STATIC[@]+"${CXX_STATIC[@]}"} -Wl,--end-group "${EXTRA_LIBS[@]}"
  "${CC_CMD[@]}" "${LINK_FLAGS[@]}" -o "$TMP/probe-silicon" "${S_OBJS[@]}" -Wl,--start-group "${LIBS[@]}" ${CXX_STATIC[@]+"${CXX_STATIC[@]}"} -Wl,--end-group "${EXTRA_LIBS[@]}"
fi

"$TMP/probe-c" > "$TMP/out-c.txt"
"$TMP/probe-silicon" > "$TMP/out-silicon.txt"

cmp "$TMP/out-c.txt" "$TMP/out-silicon.txt" || {
  echo "check-backends: C and lean-silicon outputs differ!" >&2
  diff -u "$TMP/out-c.txt" "$TMP/out-silicon.txt" | head -40 >&2
  exit 1
}

BYTES="$(wc -c < "$TMP/out-c.txt" | tr -d ' ')"
LINES="$(wc -l < "$TMP/out-c.txt" | tr -d ' ')"
echo "check-backends: C and lean-silicon outputs identical ($LINES lines, $BYTES bytes)"
