#!/usr/bin/env bash
# Compile and execute ln/rt/test_mini_rc.c against lean-silicon emit-mini-rt and ln/rt/mini_supp.c.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

LS="${LEAN_SILICON:?set LEAN_SILICON to the lean-silicon binary}"
[ -x "$LS" ] || { echo "check-mini-rc: LEAN_SILICON is not executable: $LS" >&2; exit 2; }

OS="$(uname -s)"
ARCH="$(uname -m)"
if [ "$OS" = "Darwin" ] && [ "$ARCH" = "arm64" ]; then
  SILICON_FLAGS=(--arch arm64 --format macho64 --platform macos --minos 15.0)
  CC_CMD=(xcrun clang -arch arm64 -mmacosx-version-min=15.0 -O2 -Wall -Wextra -Werror)
  LINK_FLAGS=(-Wl,-dead_strip)
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "x86_64" ]; then
  SILICON_FLAGS=(--arch x86_64 --format elf64)
  CC_CMD=(cc -O2 -Wall -Wextra -Werror)
  LINK_FLAGS=(-Wl,--gc-sections -no-pie)
elif [ "$OS" = "Linux" ] && [ "$ARCH" = "aarch64" ]; then
  SILICON_FLAGS=(--arch arm64 --format elf64)
  CC_CMD=(cc -O2 -Wall -Wextra -Werror)
  LINK_FLAGS=(-Wl,--gc-sections -no-pie)
else
  echo "check-mini-rc: unsupported host $OS $ARCH" >&2
  exit 2
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

"$LS" "${SILICON_FLAGS[@]}" --quiet emit-mini-rt --small-nat "$TMP/minirt.o" >/dev/null
"${CC_CMD[@]}" -DHOSTED -c rt/mini_supp.c -o "$TMP/mini_supp.o"
"${CC_CMD[@]}" -c rt/test_mini_rc.c -o "$TMP/test_mini_rc.o"
"${CC_CMD[@]}" "${LINK_FLAGS[@]}" -o "$TMP/test_mini_rc" "$TMP/test_mini_rc.o" "$TMP/mini_supp.o" "$TMP/minirt.o"
"$TMP/test_mini_rc"
