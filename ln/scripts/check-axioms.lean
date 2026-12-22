import Lean

/-!
Axiom audit for `ln/` core modules.
Not a `module`, and loads every audited module with `importAll := true` so private
declarations are inspected too. Fails if any constant in the audited namespaces depends
on an axiom beyond `propext`, `Classical.choice`, and `Quot.sound`, or if the theorem
count drops below `--floor`.
-/

open Lean

private def allowedAxioms : List Name := [``propext, ``Classical.choice, ``Quot.sound]

private def parseName (s : String) : Name :=
  s.splitOn "." |>.foldl Name.mkStr Name.anonymous

structure Opts where
  floor : Nat := 2800
  modules : List Name := []
  prefixes : List String := []

private def parseArgs : List String → Opts → Except String Opts
  | [], o => .ok o
  | "--floor" :: n :: rest, o =>
    match n.toNat? with
    | some k => parseArgs rest { o with floor := k }
    | none => .error s!"bad --floor: {n}"
  | "--prefix" :: p :: rest, o => parseArgs rest { o with prefixes := o.prefixes ++ [p] }
  | "--module" :: m :: rest, o => parseArgs rest { o with modules := o.modules ++ [parseName m] }
  | arg :: _, _ => .error s!"unknown argument: {arg}"

private def matchesPrefix (prefixes : List String) (modName : String) : Bool :=
  prefixes.any fun p => modName == p || modName.startsWith (p ++ ".")

def main (args : List String) : IO UInt32 := do
  let opts ← match parseArgs args {} with
    | .ok o => pure o
    | .error e => IO.eprintln s!"check-axioms: {e}"; return 2
  let modules := if opts.modules.isEmpty then
      [`LN.Core.Codec, `LN.Core.Schema, `LN.Core.Tree, `LN.Core.Check, `LN.Core.Wire, `LN.Core.Sat,
       `LN.Core.Cmd, `LN.Core.Rt, `LN.Core.RtProofs, `LN.Core.Cap, `LN.Core.Worker,
       `LN.UI.Types, `LN.UI,
       `LN.Render.Patch, `LN.Render.Diff, `LN.Render.Proofs, `LN.Render.Wire]
    else opts.modules
  let prefixes := if opts.prefixes.isEmpty then ["LN.Core", "LN.UI", "LN.Render"] else opts.prefixes
  initSearchPath (← findSysroot)
  let imports := modules.toArray.map fun m => ({ module := m, importAll := true } : Import)
  let env ← importModules imports {} 0 (loadExts := false)
  let mut thmCount := 0
  let mut badCount := 0
  let ctx : Core.Context := { fileName := "<check-axioms>", fileMap := FileMap.ofString "" }
  for (c, info) in env.constants.toList do
    let some midx := env.getModuleIdxFor? c | continue
    let modName := env.header.moduleNames[midx.toNat]!.toString
    if matchesPrefix prefixes modName then
      if let .thmInfo _ := info then
        thmCount := thmCount + 1
      let axioms ← match ← ((collectAxioms c : CoreM (Array Name)).run ctx { env }).toIO' with
        | .ok (ax, _) => pure ax.toList
        | .error e => IO.eprintln s!"check-axioms: error collecting axioms for {c}: {← e.toMessageData.toString}"; return 1
      let extra := axioms.filter fun a => !allowedAxioms.contains a
      if !extra.isEmpty then
        badCount := badCount + 1
        IO.eprintln s!"check-axioms: {c} (in {modName}) uses non-standard axioms: {extra}"
  IO.println s!"check-axioms: {thmCount} theorems audited (floor {opts.floor}), {badCount} bad constants"
  if badCount > 0 then
    return 1
  if thmCount < opts.floor then
    IO.eprintln s!"check-axioms: theorem count {thmCount} is below floor {opts.floor}"
    return 1
  return 0
