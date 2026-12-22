module

public import Init.System.IO

/-! Where `ln/` is, for the executables: they read `ln.lock`, `seeds.lock` and `golden/` from there. -/

public section

namespace LN

open System (FilePath)

/-- The nearest directory at or above `dir` that holds `ln.lock`, or whose `ln/` does. -/
partial def rootAbove (dir : FilePath) : IO (Option FilePath) := do
  if ← (dir / "ln.lock").pathExists then return some dir
  if ← (dir / "ln" / "ln.lock").pathExists then return some (dir / "ln")
  match dir.parent with
  | some up => if up == dir then return none else rootAbove up
  | none => return none

def findRoot : IO (Option FilePath) := do rootAbove (← IO.currentDir)

end LN
