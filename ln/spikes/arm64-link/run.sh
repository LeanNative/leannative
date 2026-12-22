#!/bin/bash
# Reproduce the mixed arm64 link spike from scratch.
#   run.sh WORK_DIR LEAN_SILICON_REPO LEANNATIVE_REPO TOOLCHAIN_PREFIX LAKE_TOOLCHAIN_ID [IOS_LIBS_DIR]
# Any failed link of a full program, or any output that differs, ends the script with an error.
# WORK_DIR must not exist yet (nothing is ever removed). TOOLCHAIN_PREFIX holds bin/leanc, include/ and lib/lean of the
# Lean++ toolchain; LAKE_TOOLCHAIN_ID is its elan name. IOS_LIBS_DIR holds static arm64 libgmp.a and libuv.a (the
# stock v4.35.0 toolchain's lib/ has them); without it the iOS links are skipped.
# Needs: Xcode, elan, and gmp and libuv from Homebrew (this fork build links them; a release bundles its own).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
[ $# -ge 5 ] || { sed -n 2,9p "$0"; exit 2; }
W="$1"; SIL="$2"; LN="$3"; F="$4"; TC="$5"; IOSLIBS="${6:-}"
SIL_REV=ec9ecb1; LN_REV=d8049b1cfcd5dc0df7811b99a0ab98b199a1c3f2
[ ! -e "$W" ] || { echo "$W exists" >&2; exit 2; }
mkdir -p "$W/out/macos/logs" "$W/lean-silicon" "$W/leannative" "$W/driver"; W=$(cd "$W" && pwd)
export LEAN_NUM_THREADS="${LEAN_NUM_THREADS:-5}"
GMP=$(brew --prefix gmp)/lib; UV=$(brew --prefix libuv)/lib; L="$F/lib/lean"
undef() { grep -c '", referenced from' "$1" || true; }
same() { if cmp "$1" "$2"; then echo "$3: identical ($(wc -c < "$1" | tr -d ' ') bytes, $(wc -l < "$1" | tr -d ' ') lines)"; else echo "$3: OUTPUT DIFFERS"; exit 1; fi; }
# the undefined names in a link log, without lean_initialize (not a lean.h inline)
names() { grep '", referenced from' "$1" | sed 's/.*"\(.*\)".*/\1/' | grep -v '^_lean_initialize$' | sort || true; }

echo "== 1. sources"
git -C "$SIL" archive "$SIL_REV" | tar -x -C "$W/lean-silicon"
git -C "$LN" archive "$LN_REV" | tar -x -C "$W/leannative"
cp "$HERE/driver/Trace.lean" "$HERE/driver/lakefile.toml" "$HERE/driver/lean-toolchain" "$W/driver/"

echo "== 2. lean-silicon"
(cd "$W/lean-silicon" && /usr/bin/time -p lake "+$TC" build lean-silicon) > "$W/out/silicon-build.log" 2>&1
grep real "$W/out/silicon-build.log"

echo "== 3. the app on the fork toolchain (.olean, .c)"
(cd "$W/driver" && /usr/bin/time -p lake "+$TC" build Trace) > "$W/out/app-build.log" 2>&1
grep real "$W/out/app-build.log"

echo "== 4. objects (macos)"
bash "$HERE/compile.sh" "$W" "$F" "$TC" macos 14.0
cd "$W/out/macos"

echo "== 5. reference: Lean's C, clang, leanc"
/usr/bin/time -p "$F/bin/leanc" -o trace-ref ref/*.o > logs/link-ref.log 2>&1

LIBS="$L/libLean.a $L/libStd.a $L/libInit.a $L/libleanrt.a $L/libcadical.a"
# minos 27.3: the fork's local archives are built for the SDK's own version
STRIP=-Wl,-dead_strip
mix() { out=$1; shift; r=0
  /usr/bin/time -p xcrun clang -arch arm64 -mmacosx-version-min=27.3 $STRIP -o "$out" "$@" $LIBS \
    "$GMP/libgmp.dylib" "-L$UV" -luv -lc++ > "logs/link-$out.log" 2>&1 || r=$?
  echo "$out: link rc=$r, undefined $(undef "logs/link-$out.log"), $(grep real "logs/link-$out.log") s"; }

echo "== 6. lean-silicon objects, no shim"
"$F/bin/leanc" -o x-leanc-noshim obj/*.o > logs/link-leanc-noshim.log 2>&1 || true
echo "as leanc links: undefined $(undef logs/link-leanc-noshim.log)"
mix x-noshim obj/*.o
names logs/link-x-noshim.log > undefined.txt
cat undefined.txt

echo "== 7. the shim: every lean.h inline (the one to use); and only those names, for comparison"
python3 "$HERE/gen_shim.py" "$F/include/lean/lean.h" shim.c --all
python3 "$HERE/gen_shim.py" "$F/include/lean/lean.h" shim-exact.c undefined.txt
for s in shim shim-exact; do
  xcrun clang -arch arm64 -mmacosx-version-min=14.0 -O2 -DNDEBUG "-I$F/include" -c $s.c -o $s.o
done
mix trace-mixed obj/*.o shim.o
mix trace-mixed-exact obj/*.o shim-exact.o
mix trace-clang ref/*.o shim.o
STRIP=; mix trace-mixed-nostrip obj/*.o shim.o; STRIP=-Wl,-dead_strip  # so dead stripping hides no missing name

echo "== 8. run and compare"
ALL="trace-mixed trace-mixed-exact trace-mixed-nostrip trace-clang"
for t in trace-ref $ALL; do ./$t > $t.txt; done
for t in $ALL; do same $t.txt trace-ref.txt $t; done
./trace-ref 20000 > long-ref.txt; ./trace-mixed 20000 > long-mixed.txt; same long-mixed.txt long-ref.txt "20000 messages"
stat -f '%z %N' trace-ref $ALL shim.o shim-exact.o

. "$HERE/more_part.sh"

[ -n "$IOSLIBS" ] || { echo "all steps passed (iOS links skipped)"; exit 0; }
echo "== 13. the same link for iOS (linked only, not run)"
for spec in "ios 2 iphoneos arm64-apple-ios17.0" "iossim 7 iphonesimulator arm64-apple-ios17.0-simulator"; do
  set -- $spec
  bash "$HERE/compile.sh" "$W" "$F" "$TC" "$1" 17.0 > "$W/out/compile-$1.log" || { cat "$W/out/compile-$1.log"; exit 1; }
  cd "$W/out/$1"; mkdir -p lib
  for a in libLean libStd libInit libleanrt libcadical; do python3 "$W/leannative/framework/native/scripts/retarget_ar.py" "$2" 17.0 "$L/$a.a" "lib/$a.a" > /dev/null; done
  for a in libgmp libuv; do python3 "$W/leannative/framework/native/scripts/retarget_ar.py" "$2" 17.0 "$IOSLIBS/$a.a" "lib/$a.a" > /dev/null; done
  SDK=$(xcrun --sdk "$3" --show-sdk-path)
  xcrun clang -target "$4" -isysroot "$SDK" -O2 -DNDEBUG "-I$F/include" -c ../macos/shim.c -o shim.o
  r=0; xcrun clang -target "$4" -isysroot "$SDK" -Wl,-dead_strip -o trace obj/*.o shim.o lib/*.a -lc++ > logs/link.log 2>&1 || r=$?
  echo "$1: link rc=$r, undefined $(undef logs/link.log), $(grep -c warning: logs/link.log || true) warnings, $(stat -f %z trace 2>/dev/null || echo no) bytes"
  [ $r = 0 ] || { cat logs/link.log; exit 1; }
done
echo "all steps passed"
