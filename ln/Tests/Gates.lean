module

public import LN.Test
import LN.Root

/-! Core gates (#158 items 1–2): axiom audit (with negative tests for a planted `sorry` and a planted imported `axiom`),
core import/symbol lint, and a real link without `LN.Meta.UiSchema` or `libLean.a`. -/

namespace Tests

open LN LN.Test System

private def runCmd (cwd : FilePath) (cmd : String) (args : Array String)
    (env : Array (String × Option String) := #[]) : IO IO.Process.Output :=
  IO.Process.output { cmd, args, cwd := some cwd, env }

private def withTempDir {α : Type} (name : String) (f : FilePath → IO α) : IO α := do
  let dir : FilePath := s!"/tmp/ln-gate-{name}-{← IO.monoNanosNow}"
  IO.FS.createDirAll dir
  try f dir finally IO.FS.removeDirAll dir

private def leanPathWith (root extra : FilePath) : IO String := do
  let out ← runCmd root "lake" #["env", "printenv", "LEAN_PATH"]
  let base := out.stdout.trimAscii.copy
  return if base.isEmpty then extra.toString else s!"{extra}:{base}"

public def gates : List Case := [
  test "gates.axioms" do
    let some root ← LN.findRoot | throw (IO.userError "no ln.lock")
    let out ← runCmd root "lake" #["env", "lean", "--run", "scripts/check-axioms.lean", "--floor", "2500"]
    check (out.exitCode == 0) s!"check-axioms failed ({out.exitCode}):\n{out.stdout}{out.stderr}",

  test "gates.axioms-rejects-sorry" do
    let some root ← LN.findRoot | throw (IO.userError "no ln.lock")
    withTempDir "sorry" fun dir => do
      IO.FS.writeFile (dir / "BadSorry.lean") "theorem bad : False := sorry\n"
      let lp ← leanPathWith root dir
      let comp ← runCmd root "lake" #["env", "lean", "-R", dir.toString, (dir / "BadSorry.lean").toString, "-o", (dir / "BadSorry.olean").toString]
        #[("LEAN_PATH", some lp)]
      check (comp.exitCode == 0) s!"failed to compile BadSorry:\n{comp.stdout}{comp.stderr}"
      let out ← runCmd root "lake" #["env", "lean", "--run", "scripts/check-axioms.lean",
          "--floor", "0", "--prefix", "BadSorry", "--module", "BadSorry"]
        #[("LEAN_PATH", some lp)]
      check (out.exitCode != 0) s!"check-axioms accepted a planted sorry!\n{out.stdout}{out.stderr}"
      check ((out.stderr.splitOn "sorryAx").length > 1) s!"expected sorryAx in stderr:\n{out.stderr}",

  test "gates.axioms-rejects-imported-axiom" do
    let some root ← LN.findRoot | throw (IO.userError "no ln.lock")
    withTempDir "axiom" fun dir => do
      IO.FS.writeFile (dir / "BadAxBase.lean") "axiom plantedAxiom : False\n"
      IO.FS.writeFile (dir / "BadAxUse.lean") "import BadAxBase\ntheorem bad : False := plantedAxiom\n"
      let lp ← leanPathWith root dir
      let c1 ← runCmd root "lake" #["env", "lean", "-R", dir.toString, (dir / "BadAxBase.lean").toString, "-o", (dir / "BadAxBase.olean").toString]
        #[("LEAN_PATH", some lp)]
      check (c1.exitCode == 0) s!"failed to compile BadAxBase:\n{c1.stdout}{c1.stderr}"
      let c2 ← runCmd root "lake" #["env", "lean", "-R", dir.toString, (dir / "BadAxUse.lean").toString, "-o", (dir / "BadAxUse.olean").toString]
        #[("LEAN_PATH", some lp)]
      check (c2.exitCode == 0) s!"failed to compile BadAxUse:\n{c2.stdout}{c2.stderr}"
      let out ← runCmd root "lake" #["env", "lean", "--run", "scripts/check-axioms.lean",
          "--floor", "0", "--prefix", "BadAxUse", "--module", "BadAxUse"]
        #[("LEAN_PATH", some lp)]
      check (out.exitCode != 0) s!"check-axioms accepted a planted imported axiom!\n{out.stdout}{out.stderr}"
      check ((out.stderr.splitOn "plantedAxiom").length > 1) s!"expected plantedAxiom in stderr:\n{out.stderr}",

  test "gates.imports" do
    let some root ← LN.findRoot | throw (IO.userError "no ln.lock")
    let out ← runCmd root "lake" #["env", "lean", "--run", "scripts/check-imports.lean"]
    check (out.exitCode == 0) s!"check-imports failed ({out.exitCode}):\n{out.stdout}{out.stderr}",

  test "gates.real-link" do
    let some root ← LN.findRoot | throw (IO.userError "no ln.lock")
    let out ← runCmd root "bash" #["scripts/check-link.sh"]
    check (out.exitCode == 0) s!"check-link failed ({out.exitCode}):\n{out.stdout}{out.stderr}"
]

end Tests
