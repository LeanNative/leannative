#!/bin/bash
# Fetch Lean's official macOS x86_64 release and keep only the static libraries a native app links, for the
# x86_64 (Intel) slice of a Mac Catalyst build. Lean installs only the host's architecture (arm64 here), and
# Catalyst apps are universal. Nothing from the download is run: it is checked against the release's
# published SHA-256, and only lib/ archives (plus include/, to compare headers) are extracted.
#
#   fetch_lean_x86_64.sh <dest dir> [version]      (version defaults to framework/lean/lean-toolchain)
#
# Then: export LEAN_X86_64_PREFIX=<dest dir>/lean-<version>-darwin  (ios_lean_sources.sh … maccatalyst reads it)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DEFAULT_VERSION="4.38.0-lnpp.4"
if [ -f "$HERE/../../lean/lean-toolchain" ] && grep -q ':v' "$HERE/../../lean/lean-toolchain"; then
  DEFAULT_VERSION="$(sed 's/.*:v//' "$HERE/../../lean/lean-toolchain" | tr -d '[:space:]')"
fi
DEST="${1:?destination directory}"; VERSION="${2:-$DEFAULT_VERSION}"
# the darwin (x86_64) asset of each release, with the digest GitHub publishes for it
EXTRACT_EXTRAS=""
case "$VERSION" in
  4.35.0)
    REPO="leanprover/lean4"
    SHA256=0b43be5c7ecfb36016566a41005ab62bdb04743e6bfd5837e45f796ef4750b4e
    ;;
  4.38.0-lnpp.3)
    REPO="leanplusplus/lean4"
    SHA256=1c03a9b3051c5f09472b1250bb9dbfc74cd356ca0f83877283314b3b37b87be3
    EXTRACT_EXTRAS="lean/libcadical.a libcrypto.a"
    ;;
  4.38.0-lnpp.4)
    echo "v4.38.0-lnpp.4 ships arm64 macOS and Linux x86_64 only (no darwin x86_64 asset);" \
         "leave LEAN_X86_64_PREFIX unset for arm64-only Mac Catalyst builds" >&2
    exit 2
    ;;
  *) echo "no pinned checksum for $VERSION: add the darwin asset's sha256 from" \
          "https://github.com/leanplusplus/lean4/releases/tag/v$VERSION" >&2; exit 2 ;;
esac
NAME="lean-$VERSION-darwin"
URL="https://github.com/$REPO/releases/download/v$VERSION/$NAME.tar.zst"
command -v zstd >/dev/null || { echo "needs zstd (brew install zstd)" >&2; exit 2; }
mkdir -p "$DEST"
ARCHIVE="$DEST/$NAME.tar.zst"
if [ ! -f "$ARCHIVE" ] || [ "$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)" != "$SHA256" ]; then
  curl -fL --retry 3 -o "$ARCHIVE.part" "$URL"
  mv "$ARCHIVE.part" "$ARCHIVE"
fi
GOT="$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)"
[ "$GOT" = "$SHA256" ] || { echo "checksum mismatch for $URL: got $GOT, want $SHA256" >&2; exit 1; }
rm -rf "${DEST:?}/$NAME"
BASE_LIBS="lean/libLean.a lean/libStd.a lean/libInit.a lean/libleanrt.a libuv.a libgmp.a"
ALL_LIBS="$BASE_LIBS${EXTRACT_EXTRAS:+ $EXTRACT_EXTRAS}"
TAR_MEMBERS=()
for l in $ALL_LIBS; do
  TAR_MEMBERS+=("$NAME/lib/$l")
done
TAR_MEMBERS+=("$NAME/include")
# tar stops reading after the last requested member and zstd then gets SIGPIPE. The archive's
# checksum was verified above, so tar's exit status is the extraction result that matters.
set +o pipefail
zstd -dc "$ARCHIVE" | tar -x -C "$DEST" -f - "${TAR_MEMBERS[@]}"
set -o pipefail
for l in $ALL_LIBS; do
  lipo -info "$DEST/$NAME/lib/$l" | grep -q 'architecture: x86_64' || { echo "$l is not x86_64" >&2; exit 1; }
done
echo "$URL"
echo "sha256 $GOT"
echo "export LEAN_X86_64_PREFIX=\"$DEST/$NAME\""
