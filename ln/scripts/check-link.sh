#!/usr/bin/env bash
# Real link check: link Tests.AppLinkSample from emitted C WITHOUT LN_Meta_UiSchema.c and WITHOUT libLean.a.
# Verifies zero UiSchema/Elab symbols, small binary size, and working execution.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

lake build Tests.AppLinkSample >/dev/null

SYSROOT="$(lake env lean --print-prefix)"
INC="$SYSROOT/include"
LIBDIR="$SYSROOT/lib/lean"
OS="$(uname -s)"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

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
  Tests/AppLinkSample
)

cat > "$TMP/lean_init_stub.c" <<'EOF'
void lean_initialize_runtime_module(void);
void lean_initialize(void) { lean_initialize_runtime_module(); }
EOF

OBJS=()
if [ "$OS" = "Darwin" ]; then
  CC_CMD=(xcrun clang -O2 -DNDEBUG -w -I"$INC")
  LINK_FLAGS=(-Wl,-dead_strip)
  EXTRA_LIBS=(-lc++ -liconv)
else
  # Compile with host cc so standard C headers (stddef.h, glibc) resolve cleanly;
  # link Lean's bundled static libc++ archives so libcadical.a / libleanrt.a resolve std::__1::*.
  CC_BIN="cc"
  CC_CMD=("$CC_BIN" -O2 -DNDEBUG -w -ffunction-sections -fdata-sections -I"$INC")
  LINK_FLAGS=(-Wl,--gc-sections)
  CXX_STATIC=()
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
fi

for m in "${MODS[@]}"; do
  base="${m//\//_}"
  "${CC_CMD[@]}" -c ".lake/build/ir/$m.c" -o "$TMP/$base.o"
  OBJS+=("$TMP/$base.o")
done
"${CC_CMD[@]}" -c "$TMP/lean_init_stub.c" -o "$TMP/lean_init_stub.o"
OBJS+=("$TMP/lean_init_stub.o")

# Link explicitly WITHOUT LN_Meta_UiSchema and WITHOUT libLean.a!
LIBS=()
for lib in libStd.a libInit.a libleanrt.a libcadical.a libgmp.a libuv.a; do
  if [ -f "$LIBDIR/$lib" ]; then
    LIBS+=("$LIBDIR/$lib")
  elif [ -f "$SYSROOT/lib/$lib" ]; then
    LIBS+=("$SYSROOT/lib/$lib")
  fi
done

if [ "$OS" = "Darwin" ]; then
  xcrun clang -O2 "${LINK_FLAGS[@]}" -o "$TMP/app-link-sample" "${OBJS[@]}" "${LIBS[@]}" "${EXTRA_LIBS[@]}"
else
  "$CC_BIN" -O2 "${LINK_FLAGS[@]}" -o "$TMP/app-link-sample" "${OBJS[@]}" -Wl,--start-group "${LIBS[@]}" ${CXX_STATIC[@]+"${CXX_STATIC[@]}"} -Wl,--end-group "${EXTRA_LIBS[@]}"
fi

if nm "$TMP/app-link-sample" 2>/dev/null | grep -E 'UiSchema|Lean_Elab'; then
  echo "check-link: linked binary contains UiSchema or Lean.Elab symbols!" >&2
  exit 1
fi

if [ "$OS" = "Darwin" ]; then
  strip -x "$TMP/app-link-sample"
  MAX_SIZE=3145728
else
  strip --strip-all "$TMP/app-link-sample"
  MAX_SIZE=4194304
fi

OUT="$("$TMP/app-link-sample")"
echo "check-link: $OUT"
[[ "$OUT" == ok\ bytes=*count=3 ]] || { echo "check-link: unexpected output: $OUT" >&2; exit 1; }

SIZE="$(wc -c < "$TMP/app-link-sample" | tr -d ' ')"
echo "check-link: stripped binary size = $SIZE bytes (limit $MAX_SIZE)"
if [ "$SIZE" -gt "$MAX_SIZE" ]; then
  echo "check-link: stripped binary too large ($SIZE > $MAX_SIZE bytes)" >&2
  exit 1
fi
