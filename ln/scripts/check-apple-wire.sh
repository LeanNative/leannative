#!/usr/bin/env bash
# Compile and execute ln/host/apple/test_ln_wire.c against golden/ui.wire-format.txt
# and golden/render.patch-format.txt. Works on both macOS and Linux.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [ "$(uname -s)" = "Darwin" ]; then
  CC_CMD=(xcrun clang -std=c11 -O2 -Wall -Wextra -Werror)
else
  CC_CMD=(cc -std=c11 -O2 -Wall -Wextra -Werror)
fi

"${CC_CMD[@]}" -Ihost/apple host/apple/LNWire.c host/apple/test_ln_wire.c -o "$TMP/test_ln_wire"
"$TMP/test_ln_wire" golden/ui.wire-format.txt golden/render.patch-format.txt
