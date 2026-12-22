module

public import Init.System.IO
public import LN.Test.Gen

/-! A test case: a stable id, a kind, and what to run. -/

public section

namespace LN.Test

open System (FilePath)

inductive Kind where
  | test | prop | golden | bench
  deriving BEq, Repr

def Kind.name : Kind → String
  | .test => "test" | .prop => "prop" | .golden => "golden" | .bench => "bench"

inductive Status where
  | passed | failed | skipped
  deriving BEq, Repr

def Status.name : Status → String
  | .passed => "passed" | .failed => "failed" | .skipped => "skipped"

structure Outcome where
  status : Status
  message : String := ""
  deriving BEq, Repr

/-- What the runner gives a case. -/
structure Ctx where
  seed : UInt64
  goldenDir : FilePath
  /-- Rewrite goldens instead of comparing. -/
  update : Bool := false

structure Case where
  /-- Lower-case words joined by dots and dashes. It names the case for good: `--only`, NDJSON and goldens use it. -/
  id : String
  kind : Kind
  run : Ctx → IO Outcome

/-- An id needs no quoting in a shell and is a file name. -/
def validId (id : String) : Bool :=
  let word (s : String) := !s.isEmpty && s.all fun c => c.isLower || c.isDigit || c == '-'
  !id.startsWith "-" && (id.splitOn ".").all word

/-! ## Checks. They live in `Except String`, so a property is pure, and lift into a test's `IO`. -/

scoped instance : MonadLift (Except String) IO where
  monadLift
    | .ok a => pure a
    | .error e => throw (IO.userError e)

def check (cond : Bool) (message : String) : Except String Unit :=
  if cond then .ok () else .error message

def checkEq {α : Type} [BEq α] [Repr α] (what : String) (got expected : α) : Except String Unit :=
  check (got == expected) s!"{what}: got {repr got}, expected {repr expected}"

/-! ## The kinds -/

/-- A test fails by throwing. -/
def test (id : String) (body : IO Unit) : Case where
  id
  kind := .test
  run _ := do body; return { status := .passed }

structure Counterexample (α : Type) where
  /-- Counted from 1. -/
  attempt : Nat
  value : α
  why : String
  deriving BEq, Repr

/-- The first of `count` values drawn from `seed` that `holds` refuses. -/
def findCounterexample {α : Type} (gen : Gen α) (holds : α → Except String Unit) (count : Nat) (seed : UInt64) :
    Option (Counterexample α) := Id.run do
  let mut g : SplitMix := ⟨seed⟩
  for i in [0:count] do
    let (value, g') := StateT.run gen g
    g := g'
    if let .error why := holds value then return some { attempt := i + 1, value, why }
  return none

/-- `holds` for `count` generated values. There is no shrinking: the message shows the value as drawn. -/
def prop {α : Type} [Repr α] (id : String) (gen : Gen α) (holds : α → Except String Unit) (count : Nat := 100) :
    Case where
  id
  kind := .prop
  run ctx := do
    match findCounterexample gen holds count ctx.seed with
    | none => return { status := .passed }
    | some c =>
      return { status := .failed, message := s!"value {c.attempt} of {count}: {c.why}\ncounterexample: {repr c.value}" }

/-- The first line where two texts differ. -/
def firstDifference (expected got : String) : String := go 1 (expected.splitOn "\n") (got.splitOn "\n")
where
  go (n : Nat) : List String → List String → String
    | [], [] => "no difference"
    | e :: es, g :: gs => if e == g then go (n + 1) es gs else s!"line {n}: expected {repr e}, got {repr g}"
    | e :: _, [] => s!"line {n}: expected {repr e}, got the end"
    | [], g :: _ => s!"line {n}: expected the end, got {repr g}"

/-- `content` equals `golden/<id>.txt`, byte for byte. `--update` writes the file instead. -/
def golden (id : String) (content : IO String) : Case where
  id
  kind := .golden
  run ctx := do
    let got ← content
    let name := s!"golden/{id}.txt"
    let file := ctx.goldenDir / s!"{id}.txt"
    let old ← if ← file.pathExists then some <$> IO.FS.readFile file else pure none
    if old == some got then return { status := .passed }
    if ctx.update then
      IO.FS.createDirAll ctx.goldenDir
      IO.FS.writeFile file got
      return { status := .passed, message := s!"wrote {name}" }
    match old with
    | none => return { status := .failed, message := s!"{name} does not exist; --update writes it" }
    | some old => return { status := .failed, message := s!"{name}, {firstDifference old got}; --update rewrites it" }

/-- A benchmark. Nothing measures one yet, so it is reported as skipped and its body never runs. -/
def bench (id : String) (_body : IO Unit) : Case where
  id
  kind := .bench
  run _ := return { status := .skipped, message := "benchmarks are not measured yet" }

end LN.Test
