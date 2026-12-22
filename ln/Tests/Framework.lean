module

public import LN.Test
import LN.Root

/-! `LN.Test` tested with itself: small runs of the runner on made-up cases, in a temporary tree. -/

namespace Tests

open System (FilePath)
open LN LN.Test

/-- Fails for about one value in eight. -/
def flaky : Case := prop "sample.flaky" (Gen.list 0 5 (Gen.nat 0 99)) fun xs => check (xs.length < 5) "five long"

def samples (text : String := "one\ntwo\n") : List Case := [
  test "sample.good" (pure ()),
  test "sample.bad" (checkEq "sum" (1 + 1) 3),
  flaky,
  golden "sample.golden" (pure text),
  bench "sample.bench" (throw (IO.userError "a benchmark ran"))
]

structure Run where
  exit : UInt32
  out : String
  ndjson : String

/-- A temporary tree with a `seeds.lock`, and a way to run `cases` in it. -/
def inTree {α : Type} (body : FilePath → (List Case → List String → IO Run) → IO α) : IO α :=
  IO.FS.withTempDir fun dir => do
    IO.FS.writeFile (dir / "seeds.lock") "default = 7\nsample.good = 8\n"
    let file := dir / "out.ndjson"
    body dir fun cases args => do
      let text ← IO.mkRef ""
      let exit ← runIn dir (fun s => text.modify (· ++ s)) cases (["--ndjson", file.toString] ++ args)
      let ndjson ← if ← file.pathExists then IO.FS.readFile file else pure ""
      return { exit, out := ← text.get, ndjson }

/-- What `lntest panic-sample <dir>` runs. The panic's default value, 0, satisfies the property. -/
public def panicSamples : List Case := [
  test "sample.good" (pure ()),
  prop "sample.panics" (Gen.nat 3 9) fun n => check (#[1, 2, 3][n]! < 5) "big",
  test "sample.after" (pure ())
]

def hasLine (text line : String) : Bool := (text.splitOn "\n").contains line

public def framework : List Case := [
  -- the reference outputs of SplitMix64 for seed 1234567
  test "gen.splitmix64" do
    let five : Gen (List UInt64) := do return [← Gen.u64, ← Gen.u64, ← Gen.u64, ← Gen.u64, ← Gen.u64]
    checkEq "outputs" (five.run 1234567)
      [6457827717110365317, 3203168211198807973, 9817491932198370423, 4593380528125082431, 16408922859458223821],

  prop "gen.nat-in-range"
    (do let lo ← Gen.nat 0 50; let hi ← Gen.nat lo 100; return (lo, hi, ← Gen.nat lo hi))
    fun (lo, hi, n) => check (lo ≤ n && n ≤ hi) "out of range",

  prop "seeds.round-trip" Gen.u64 fun s => do checkEq "parsed" (← parseSeed (toString s)) s,

  test "seeds.refuses" do
    for s in ["", "-1", "007", "0x10", "1_0", "18446744073709551616"] do
      check (parseSeed s matches .error _) s!"accepted the seed {repr s}"
    checkEq "largest" (← parseSeed "18446744073709551615") 18446744073709551615
    check (Seeds.parse "a.b = 1\n" matches .error _) "accepted a file without a default",

  test "runner.output-is-deterministic" do
    inTree fun _ run => do
      let a ← run samples []
      let b ← run samples []
      check (a.ndjson == b.ndjson) "two runs wrote different NDJSON"
      check (a.out == b.out) "two runs printed different text"
      checkEq "lines" (a.ndjson.splitOn "\n").length (samples.length + 1)
      check ((a.ndjson.splitOn "\"ms\"").length == 1) "a time without --stamp"
      let stamped ← run samples ["--stamp"]
      checkEq "times with --stamp" (stamped.ndjson.splitOn "\"ms\":").length (samples.length + 1),

  -- what a run writes, whole: the text, then the NDJSON
  golden "runner.output" do
    inTree fun _ run => do let r ← run samples []; return s!"{r.out}{r.ndjson}",

  test "runner.repro-line" do
    checkEq "repro" (repro "a.b" 7) "lake exe lntest --only a.b --seed 7"
    inTree fun _ run => do
      let r ← run samples []
      for id in ["sample.bad", "sample.flaky", "sample.golden"] do
        check (hasLine r.out s!"lake exe lntest --only {id} --seed 7") s!"no repro line for {id}:\n{r.out}"
      check (!hasLine r.out "lake exe lntest --only sample.good --seed 8") "a repro line for a case that passed"
      -- the printed command replays the failure: the same line of NDJSON
      let again ← run samples ["--only", "sample.flaky", "--seed", "7"]
      check (hasLine r.ndjson (again.ndjson.replace "\n" "")) s!"the replay differs:\n{again.ndjson}\n{r.ndjson}",

  test "runner.seeds" do
    inTree fun _ run => do
      let seedOf (r : Run) := (r.ndjson.splitOn "\"seed\":\"").drop 1 |>.map fun s => (s.splitOn "\"").headD ""
      checkEq "from seeds.lock" (seedOf (← run samples [])) ["8", "7", "7", "7", "7"]
      checkEq "from --seed" (seedOf (← run samples ["--seed", "9"])) ["9", "9", "9", "9", "9"]
      let fresh ← run samples ["--fresh-seeds", "--only", "sample.good"]
      check (hasLine fresh.out s!"seed {(seedOf fresh).headD "?"}") s!"the fresh seed is not printed:\n{fresh.out}",

  test "runner.exit-status" do
    inTree fun _ run => do
      let exit (args : List String) (cases := samples) := do return (← run cases args).exit
      checkEq "all passed" (← exit ["--only", "sample.good"]) 0
      checkEq "skipped only" (← exit ["--only", "sample.bench"]) 0
      checkEq "a failure" (← exit []) 1
      for args in [["--nope"], ["--only"], ["--seed", "x"], ["--only", "zzz"], ["--seed", "1", "--seed", "2"],
          ["--seed", "1", "--fresh-seeds"]] do
        checkEq s!"{args}" (← exit args) 2
      checkEq "two cases with one id" (← exit [] (samples ++ samples)) 2
      checkEq "an id with a space" (← exit [] [test "a b" (pure ())]) 2
      checkEq "a seed for no case" (← exit [] [flaky]) 2,

  -- in a process of its own, for the panic ends it
  test "runner.panic-ends-the-run" do
    IO.FS.withTempDir fun dir => do
      IO.FS.writeFile (dir / "seeds.lock") "default = 7\n"
      let child ← IO.Process.output {
        cmd := (← IO.appPath).toString, args := #["panic-sample", dir.toString]
        env := #[("LEAN_ABORT_ON_PANIC", none), ("LEAN_BACKTRACE", some "0")] }
      checkEq "exit status" child.exitCode 1
      checkEq "stdout" child.stdout ""
      check ((child.stderr.splitOn "index out of bounds").length == 2) s!"not one panic message:\n{child.stderr}"
      let reached := (← IO.FS.readFile (dir / "out.ndjson")).splitOn "\n"
      check (reached.length == 2 && reached.head!.startsWith "{\"id\":\"sample.good\"")
        s!"the NDJSON is not the one case before the panic:\n{reached}",

  test "runner.only" do
    let c (id : String) := test id (pure ())
    let ids (only : Option String) := (select [c "a.b", c "a.b-c", c "a.c"] only).map (·.id)
    checkEq "none" (ids none) ["a.b", "a.b-c", "a.c"]
    checkEq "a whole id" (ids (some "a.b")) ["a.b"]
    checkEq "a prefix" (ids (some "a.b-")) ["a.b-c"]
    checkEq "a longer prefix" (ids (some "a.")) ["a.b", "a.b-c", "a.c"]
    inTree fun _ run => do
      let r ← run samples ["--list", "--only", "sample.g"]
      checkEq "--list" r.out "sample.good\ttest\nsample.golden\tgolden\n"
      checkEq "--list runs nothing" r.ndjson "",

  test "prop.replays-its-counterexample" do
    let gen := Gen.list 0 5 (Gen.nat 0 99)
    let holds (xs : List Nat) := check (xs.length < 5) "five long"
    let some first := findCounterexample gen holds 100 7 | throw (IO.userError "seed 7 found no counterexample")
    for i in [0:100] do
      checkEq s!"replay {i + 1}" (findCounterexample gen holds 100 7) (some first)
    let others := (List.range 20).filterMap fun s => (findCounterexample gen holds 100 s.toUInt64).map (·.value)
    check (others.any (· != first.value)) "twenty other seeds all found the same counterexample",

  test "golden.pass-fail-update" do
    inTree fun dir run => do
      let file := dir / "golden" / "sample.golden.txt"
      let go (text : String) (args : List String := []) := run (samples text) (["--only", "sample.golden"] ++ args)
      let missing ← go "one\ntwo\n"
      checkEq "missing" missing.exit 1
      check (!(← file.pathExists)) "a run without --update wrote the golden"
      checkEq "--update" (← go "one\ntwo\n" ["--update"]).exit 0
      checkEq "written" (← IO.FS.readFile file) "one\ntwo\n"
      checkEq "equal" (← go "one\ntwo\n").exit 0
      let differs ← go "one\nthree\n"
      checkEq "differs" differs.exit 1
      check ((differs.out.splitOn "golden/sample.golden.txt, line 2: expected \"two\", got \"three\"").length == 2)
        s!"the message does not say where:\n{differs.out}"
      checkEq "a failing run leaves the golden" (← IO.FS.readFile file) "one\ntwo\n"
      checkEq "rewritten" (← go "one\nthree\n" ["--update"]).exit 0
      checkEq "content" (← IO.FS.readFile file) "one\nthree\n",

  test "tree.every-file-is-a-module" do
    let some root ← findRoot | throw (IO.userError "no ln.lock")
    let mut files := #[root / "LN.lean", root / "Tests.lean"]
    for dir in ["LN", "Tests"] do files := files ++ (← (root / dir).walkDir)
    for f in files do
      if f.extension == some "lean" then
        check ((← IO.FS.readFile f).startsWith "module\n") s!"{f.fileName.getD ""} does not begin with `module`"
]

end Tests
