#!/bin/bash
# Compile the 13 modules (LeanNative's 11 that examples/simple needs, Simple.App, the driver Trace) for one platform.
# usage: compile.sh WORK_DIR TOOLCHAIN_PREFIX LAKE_TOOLCHAIN_ID PLATFORM MINOS
#   lean-silicon's objects go to WORK_DIR/out/PLATFORM/obj; for macos, clang's (from Lean's own C) to out/macos/ref.
set -u
W="$1"; F="$2"; TC="$3"; P="$4"; MIN="$5"
FW="$W/leannative/framework/lean"; OUT="$W/out/$P"
LS="$W/lean-silicon/.lake/build/bin/lean-silicon"
mkdir -p "$OUT/obj" "$OUT/ref" "$OUT/logs"
fail=0
now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
one() {
  dir="$1"; mod="$2"; mainflag="$3"
  rel=$(echo "$mod" | tr . /); base=$(echo "$mod" | tr . _)
  a=$(now)
  (cd "$W/driver" && lake "+$TC" env "$LS" --arch arm64 --format macho64 --platform "$P" --minos "$MIN" $mainflag \
     --setup "$dir/.lake/build/ir/$rel.setup.json" compile-file "$dir/$rel.lean" "$OUT/obj/$base.o") > "$OUT/logs/silicon-$base.log" 2>&1
  rc=$?; [ $rc = 0 ] || fail=1
  b=$(now)
  line="$mod silicon rc=$rc $(echo "$b - $a" | bc)s"
  if [ "$P" = macos ]; then
    xcrun clang -arch arm64 "-mmacosx-version-min=$MIN" -O2 -DNDEBUG -w "-I$F/include" -c "$dir/.lake/build/ir/$rel.c" -o "$OUT/ref/$base.o" || fail=1
    line="$line, clang $(echo "$(now) - $b" | bc)s"
  fi
  echo "$line | $(tail -1 "$OUT/logs/silicon-$base.log" | sed 's/ ->.*(/ (/')"
}
for m in Event Html Wire Erase Program Cmd Json Selftest Cli CmdCli Native; do one "$FW" "LeanNative.$m" --no-main; done
one "$W/leannative/examples/simple" Simple.App --no-main
one "$W/driver" Trace ""
exit $fail
