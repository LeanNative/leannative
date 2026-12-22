# sourced by run.sh in out/macos: four more programs, each built both ways (uses F, W, TC, HERE, L, GMP, UV, mix, undef, names, same)
MACOS="-arch arm64 -mmacosx-version-min=14.0"
# both NAME: driver/NAME.lean -> more/NAME.silicon.o (lean-silicon) and more/NAME.clang.o (Lean's C)
both() {
  cp "$HERE/driver/$1.lean" "$W/driver/"
  (cd "$W/driver" && lake "+$TC" env lean -o "$W/out/macos/more/$1.olean" -c "$W/out/macos/more/$1.c" "$1.lean")
  (cd "$W/driver" && lake "+$TC" env "$W/lean-silicon/.lake/build/bin/lean-silicon" --arch arm64 --format macho64 --platform macos --minos 14.0 \
     --quiet --mod-name "$1" compile-file "$1.lean" "$W/out/macos/more/$1.silicon.o" | sed 's/ ->.*(/ (/')
  xcrun clang $MACOS -O2 -DNDEBUG -w "-I$F/include" -c "more/$1.c" -o "more/$1.clang.o"
}
mkdir -p more

echo "== 9. LeanNative's selftest, view and serve commands (driver/Commands.lean)"
both Commands
NOTRACE=$(ls obj/*.o | grep -v /Trace); REFNOTRACE=$(ls ref/*.o | grep -v /Trace)
mix commands-mixed more/Commands.silicon.o $NOTRACE shim.o
mix commands-clang more/Commands.clang.o $REFNOTRACE shim.o
for m in selftest pure view serve pureserve; do
  for v in mixed clang; do r=0; ./commands-$v $m < "$HERE/driver/Commands.txt" > more/$m.$v.txt 2>&1 || r=$?; echo "exit $r" >> more/$m.$v.txt; done
  same more/$m.mixed.txt more/$m.clang.txt "$m"; tail -1 more/$m.mixed.txt
done
grep -h '^selftest:' more/selftest.mixed.txt more/pure.mixed.txt

echo "== 10. how much of each module those two programs link and run"
mkdir -p cov
for m in $(cd ref && ls *.o); do
  b=${m%.o}
  case "$b" in Trace) c="$W/driver/.lake/build/ir/Trace.c";; Simple_App) c="$W/leannative/examples/simple/.lake/build/ir/Simple/App.c";;
    *) c="$W/leannative/framework/lean/.lake/build/ir/$(echo "$b" | tr _ /).c";; esac
  xcrun clang $MACOS -O2 -DNDEBUG -w -fprofile-instr-generate "-I$F/include" -c "$c" -o "cov/$m"
done
COV=$(ls cov/*.o | grep -v /Trace)
mix cov-trace cov/Trace.o $COV shim.o -fprofile-instr-generate
mix cov-commands more/Commands.clang.o $COV shim.o -fprofile-instr-generate
LLVM_PROFILE_FILE=cov/trace.profraw ./cov-trace > cov/trace.txt; same cov/trace.txt trace-ref.txt "instrumented trace"
for m in selftest pure view serve pureserve; do LLVM_PROFILE_FILE=cov/$m.profraw ./cov-commands $m < "$HERE/driver/Commands.txt" > /dev/null 2>&1 || true; done
xcrun llvm-profdata merge -o cov/all.profdata cov/*.profraw
python3 "$HERE/cover.py" cov/all.profdata trace-mixed,commands-mixed $NOTRACE | tee more/coverage.txt

echo "== 11. lean.h inlines called from lean-silicon code: Ints.lean (fixed-width integers), Inlines.lean (others)"
for p in Ints Inlines; do
  both $p
  mix x-$p-noshim more/$p.silicon.o
  names logs/link-x-$p-noshim.log > more/$p.undefined.txt; echo "$p needs $(wc -l < more/$p.undefined.txt | tr -d ' ') inlines"
  mix $p-mixed more/$p.silicon.o shim.o
  mix $p-clang more/$p.clang.o shim.o
  ./$p-mixed > more/$p.mixed.txt; ./$p-clang > more/$p.clang.txt; same more/$p.mixed.txt more/$p.clang.txt $p
done
sort -u undefined.txt more/Ints.undefined.txt more/Inlines.undefined.txt > more/exercised.txt
if [ -s "$HERE/survey/missing-inlines.txt" ]; then
  echo "of the survey's $(wc -l < "$HERE/survey/missing-inlines.txt" | tr -d ' ') names, $(sort "$HERE/survey/missing-inlines.txt" | comm -12 - more/exercised.txt | wc -l | tr -d ' ') are called here; called and not in the survey: $(sort "$HERE/survey/missing-inlines.txt" | comm -13 - more/exercised.txt | tr '\n' ' ')"
  echo "not called here:"; sort "$HERE/survey/missing-inlines.txt" | comm -23 - more/exercised.txt | tr '\n' ' '; echo
fi

echo "== 12. where this recipe stops: Lean.Expr (driver/LeanExpr.lean)"
both LeanExpr
if [ -s "$HERE/survey/missing-inlines.txt" ]; then
  python3 "$HERE/gen_shim.py" "$F/include/lean/lean.h" more/shim-survey.c "$HERE/survey/missing-inlines.txt"
  xcrun clang $MACOS -O2 -DNDEBUG "-I$F/include" -c more/shim-survey.c -o more/shim-survey.o
  mix x-expr-survey-shim more/LeanExpr.silicon.o more/shim-survey.o; names logs/link-x-expr-survey-shim.log
fi
mix x-expr-full-shim more/LeanExpr.silicon.o shim.o; names logs/link-x-expr-full-shim.log
python3 "$HERE/gen_shim.py" "$F/include/lean/lean.h" more/shim-noinit.c --all --no-lean-initialize
xcrun clang $MACOS -O2 -DNDEBUG "-I$F/include" -c more/shim-noinit.c -o more/shim-noinit.o
for v in silicon clang; do
  r=0; "$F/bin/leanc" -o expr-$v more/LeanExpr.$v.o $([ $v = clang ] || echo more/shim-noinit.o) > logs/link-expr-$v.log 2>&1 || r=$?
  echo "expr-$v, linked by leanc with libleancpp: rc=$r, undefined $(undef logs/link-expr-$v.log)"; ./expr-$v > more/expr.$v.txt
done
same more/expr.silicon.txt more/expr.clang.txt "Lean.Expr with libleancpp"
