module

public import Lean.Data.Json.Printer
public import LN.Test.Case
public import LN.Test.Seeds

/-!
The runner behind `lake exe lntest`. Without `--stamp` everything it writes is a function of the tree and the
arguments: no time, and no absolute path unless a case's own failure message holds one (an `IO` error names the
file it is about). `lntest` ends at the first panic: see `LN.ExitOnPanic`.
-/

public section

namespace LN.Test

open System (FilePath)
open Lean (Json)

structure Options where
  /-- A case's id, or the start of several. -/
  only : Option String := none
  seed : Option UInt64 := none
  freshSeeds : Bool := false
  ndjson : Option FilePath := none
  stamp : Bool := false
  update : Bool := false
  list : Bool := false
  help : Bool := false

def usage : String :=
"usage: lake exe lntest [options]
  --only <id>      only this case, or every case whose id starts with it
  --seed <n>       this seed for every case, instead of seeds.lock's
  --fresh-seeds    one new seed for every case, from the clock; it is printed
  --ndjson <path>  also write one JSON object a line for each case
  --stamp          add each case's milliseconds (the output is then different every time)
  --update         rewrite the goldens that differ
  --list           print the ids and kinds, and run nothing
exit status: 0 all passed or skipped, 1 a case failed, or panicked and so ended the run, 2 wrong usage
"

def parseArgs (args : List String) (o : Options := {}) : Except String Options :=
  match args with
  | [] => if o.seed.isSome && o.freshSeeds then .error "--seed and --fresh-seeds exclude each other" else .ok o
  | "--only" :: id :: rest => once "--only" o.only do parseArgs rest { o with only := some id }
  | "--seed" :: n :: rest => once "--seed" o.seed do parseArgs rest { o with seed := some (← parseSeed n) }
  | "--ndjson" :: p :: rest => once "--ndjson" o.ndjson do parseArgs rest { o with ndjson := some p }
  | "--fresh-seeds" :: rest => parseArgs rest { o with freshSeeds := true }
  | "--stamp" :: rest => parseArgs rest { o with stamp := true }
  | "--update" :: rest => parseArgs rest { o with update := true }
  | "--list" :: rest => parseArgs rest { o with list := true }
  | "--help" :: rest => parseArgs rest { o with help := true }
  | [a] => .error <| if ["--only", "--seed", "--ndjson"].contains a then s!"{a} needs a value" else unknown a
  | a :: _ => .error (unknown a)
where
  unknown (a : String) := s!"unknown argument {repr a}"
  once {α : Type} (flag : String) (old : Option α) (next : Except String Options) : Except String Options :=
    if old.isSome then .error s!"{flag} is given twice" else next

structure Result where
  id : String
  kind : Kind
  status : Status
  seed : UInt64
  message : String
  ms : Nat

/-- The command that runs one case again exactly as it ran. -/
def repro (id : String) (seed : UInt64) : String := s!"lake exe lntest --only {id} --seed {seed}"

/-- One NDJSON line, keys in alphabetical order. The seed is a string: many JSON readers round numbers past 2^53. -/
def Result.json (r : Result) (stamp : Bool) : String :=
  Json.compress <| Json.mkObj <| [
    ("id", .str r.id), ("kind", .str r.kind.name), ("status", .str r.status.name), ("seed", .str (toString r.seed)),
    ("message", .str r.message), ("repro", .str (repro r.id r.seed))
  ] ++ if stamp then [("ms", .num r.ms)] else []

/-- The case with this id, or else every case whose id starts with it. -/
def select (cases : List Case) : Option String → List Case
  | none => cases
  | some only =>
    match cases.filter (·.id == only) with
    | [] => cases.filter (·.id.startsWith only)
    | exact => exact

/-- What is wrong with the list of cases itself, or with the seeds given to them. -/
def problem? (cases : List Case) (seeds : Seeds) : Option String := Id.run do
  let mut seen : List String := []
  for c in cases do
    if !validId c.id then return some s!"{repr c.id} is not a case id"
    if seen.contains c.id then return some s!"two cases have the id {c.id}"
    seen := c.id :: seen
  for (id, _) in seeds.cases do
    if !seen.contains id then return some s!"seeds.lock names {id}, which is no case"
  return none

/-- Runs one case; whatever it throws is its failure. A panic is not thrown: it ends the process. -/
def runCase (c : Case) (ctx : Ctx) : IO Result := do
  let start ← IO.monoMsNow
  let outcome ← try c.run ctx catch e => pure { status := .failed, message := toString e }
  let ms := (← IO.monoMsNow) - start
  return { id := c.id, kind := c.kind, seed := ctx.seed, ms, status := outcome.status, message := outcome.message }

/-- `lntest` on `cases`, for the tree at `root`, printing with `out`. -/
def runIn (root : FilePath) (out : String → IO Unit) (cases : List Case) (args : List String) : IO UInt32 := do
  let wrong (e : String) : IO UInt32 := do out s!"lntest: {e}\n"; return 2
  let o ← match parseArgs args with
    | .ok o => pure o
    | .error e => return ← wrong s!"{e}\n{usage}"
  if o.help then out usage; return 0
  let seeds ← match Seeds.parse (← try IO.FS.readFile (root / "seeds.lock") catch _ => pure "") with
    | .ok s => pure s
    | .error e => return ← wrong s!"seeds.lock: {e}"
  if let some e := problem? cases seeds then return ← wrong e
  let chosen := select cases o.only
  if chosen.isEmpty then return ← wrong s!"no case is, or starts with, {repr (o.only.getD "")}"
  if o.list then
    for c in chosen do out s!"{c.id}\t{c.kind.name}\n"
    return 0
  let mut fixed := o.seed
  if o.freshSeeds then
    let fresh := (SplitMix.next ⟨(← IO.monoNanosNow).toUInt64⟩).1
    out s!"seed {fresh}\n"
    fixed := some fresh
  let file ← match o.ndjson with
    | none => pure none
    | some p => try some <$> IO.FS.Handle.mk p .write catch e => return ← wrong s!"--ndjson: {e}"
  let mut passed := 0
  let mut failed := 0
  let mut skipped := 0
  for c in chosen do
    let r ← runCase c { seed := fixed.getD (seeds.of c.id), goldenDir := root / "golden", update := o.update }
    -- line by line, so a run that dies shows which case it reached
    if let some h := file then h.putStrLn (r.json o.stamp); h.flush
    let time := if o.stamp then s!" ({r.ms} ms)" else ""
    match r.status with
    | .passed =>
      passed := passed + 1
      if o.stamp || !r.message.isEmpty then out s!"passed {r.id}{time}{if r.message.isEmpty then "" else ": " ++ r.message}\n"
    | .skipped => skipped := skipped + 1; out s!"skipped {r.id}{time}: {r.message}\n"
    | .failed => failed := failed + 1; out s!"failed {r.id}{time}: {r.message}\n{repro r.id r.seed}\n"
  out s!"{passed} passed, {failed} failed, {skipped} skipped\n"
  return if failed == 0 then 0 else 1

end LN.Test
