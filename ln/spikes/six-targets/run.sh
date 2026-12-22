#!/bin/bash
# Link examples/simple's app code for the six targets of a runtime bundle, through Lean's C and clang, and run it on
# the five that run on a Mac: macOS and Catalyst in both architectures (Intel under Rosetta) and the iOS simulator.
#   run.sh WORK_DIR LEANNATIVE_REPO ARM64_TOOLCHAIN X86_64_TOOLCHAIN BUNDLE
# The toolchains are two macOS builds of one Lean++ release; BUNDLE is what `lntool runtime make` made of them.
# WORK_DIR must not exist yet. The simulator run makes a device, and deletes it at the end.
set -eu
[ $# = 5 ] || { sed -n 2,7p "$0"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd); W=$1; LN=$2; ARM=$(cd "$3" && pwd); INTEL=$(cd "$4" && pwd); BUNDLE=$(cd "$5" && pwd)
LN_REV=d8049b1cfcd5dc0df7811b99a0ab98b199a1c3f2
[ ! -e "$W" ] || { echo "$W exists" >&2; exit 2; }
mkdir -p "$W"; W=$(cd "$W" && pwd)

echo "== the app's C, from each toolchain"
app() {  # app NAME TOOLCHAIN
  mkdir -p "$W/$1/leannative" "$W/$1/driver"
  git -C "$LN" archive "$LN_REV" framework/lean examples/simple | tar -x -C "$W/$1/leannative"
  cp "$HERE/../arm64-link/driver/Trace.lean" "$HERE/../arm64-link/driver/lakefile.toml" "$W/$1/driver/"
  # without the toolchain files `lake` is the one on PATH
  rm "$W/$1/leannative/framework/lean/lean-toolchain" "$W/$1/leannative/examples/simple/lean-toolchain"
  (cd "$W/$1/driver" && PATH="$2/bin:$PATH" lake build Trace > "$W/$1/build.log" 2>&1) || { tail -20 "$W/$1/build.log"; exit 1; }
  # libleancpp's lean_initialize starts the compiler; an app has this line in framework/native/c/leannative.c
  printf 'void lean_initialize_runtime_module(void);\nvoid lean_initialize(void) { lean_initialize_runtime_module(); }\n' \
    > "$W/$1/driver/.lake/build/ir/init.c"
}
app arm64 "$ARM"; app x86_64 "$INTEL"

echo "== links"
link() {  # link BUNDLE_TARGET CLANG_TARGET SDK
  arch=${1##*-}; o="$W/out/$1"; mkdir -p "$o"; sdk=$(xcrun --sdk "$3" --show-sdk-path); extra=()
  tc=$ARM; [ "$arch" = arm64 ] || tc=$INTEL
  case $2 in *macabi) extra=(-iframework "$sdk/System/iOSSupport/System/Library/Frameworks" "-L$sdk/System/iOSSupport/usr/lib");; esac
  i=0
  while read -r c; do
    i=$((i + 1)); xcrun clang -target "$2" -isysroot "$sdk" -O2 -DNDEBUG -w "-I$tc/include" -c "$c" -o "$o/$i.o"
  done < <(find "$W/$arch" -path '*/.lake/build/ir/*' -name '*.c')
  xcrun clang -target "$2" -isysroot "$sdk" ${extra[@]+"${extra[@]}"} -Wl,-dead_strip -o "$o/trace" "$o"/*.o "$BUNDLE/$1"/*.a -lc++ \
    > "$o/link.log" 2>&1 || { cat "$o/link.log"; exit 1; }
  echo "$1: $i objects, 0 undefined, $(grep -c warning: "$o/link.log" || true) warnings,$(xcrun vtool -show-build "$o/trace" | awk '/platform|minos/ {printf " %s %s", $1, $2}'), $(lipo -archs "$o/trace")"
}
link macos-arm64 arm64-apple-macos15.0 macosx
link macos-x86_64 x86_64-apple-macos15.0 macosx
link catalyst-arm64 arm64-apple-ios17.0-macabi macosx
link catalyst-x86_64 x86_64-apple-ios17.0-macabi macosx
link iossim-arm64 arm64-apple-ios17.0-simulator iphonesimulator
link ios-arm64 arm64-apple-ios17.0 iphoneos

echo "== runs"
cd "$W/out"
for t in macos-arm64 macos-x86_64 catalyst-arm64 catalyst-x86_64; do "$t/trace" > "$t.txt"; done
sim=$(xcrun simctl create ln-spike-six-targets "iPhone 16"); trap 'xcrun simctl shutdown "$sim"; xcrun simctl delete "$sim"' EXIT
xcrun simctl boot "$sim"; xcrun simctl bootstatus "$sim" > /dev/null
xcrun simctl spawn "$sim" "$PWD/iossim-arm64/trace" > iossim-arm64.txt
for t in macos-x86_64 catalyst-arm64 catalyst-x86_64 iossim-arm64; do
  cmp macos-arm64.txt "$t.txt"; echo "$t: the same $(wc -c < "$t.txt" | tr -d ' ') bytes as macos-arm64"
done
