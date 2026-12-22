import Lean

/-!
Import and banned-symbol lint for `LN.Core.*` and `LN.UI*`.
Verifies:
1. No core/UI module imports `Lean.*`, `Init.System.IO`, or `Std.Time` at runtime
   (only `meta` imports in `LN.UI` / `LN.UI.Types` may touch `LN.Meta.UiSchema`).
2. No constant defined in `LN.Core.*` or `LN.UI*` references `IO`, `EIO`, `BaseIO`,
   `Task`, `Float`, `Float32`, or `Lean.Json` in its type or value.
-/

open Lean

private def bannedConst (n : Name) : Bool :=
  let s := n.toString
  s == "IO" || s.startsWith "IO." ||
  s == "EIO" || s.startsWith "EIO." ||
  s == "BaseIO" || s.startsWith "BaseIO." ||
  s == "Task" || s.startsWith "Task." ||
  s == "Float" || s.startsWith "Float." ||
  s == "Float32" || s.startsWith "Float32." ||
  s == "Lean.Json" || s.startsWith "Lean.Json." ||
  s.startsWith "Lean.Data.Json"

private def bannedRuntimeImport (n : Name) : Bool :=
  let s := n.toString
  s == "Lean" || s.startsWith "Lean." ||
  s == "Init.System.IO" || s.startsWith "Init.System.IO." ||
  s == "Std.Time" || s.startsWith "Std.Time." ||
  s == "LN.Meta" || s.startsWith "LN.Meta."

private def isAuditedMod (ms : String) : Bool :=
  ms == "LN.UI" || ms.startsWith "LN.Core." || ms.startsWith "LN.UI." ||
  ms == "LN.Render.Patch" || ms == "LN.Render.Diff" || ms == "LN.Render.Proofs" || ms == "LN.Render.Wire"

private def usedInInfo (info : ConstantInfo) : Array Name :=
  let t := info.type.getUsedConstants
  match info.value? (allowOpaque := true) with
  | some v => t ++ v.getUsedConstants
  | none => t

def main (args : List String) : IO UInt32 := do
  let extra := args.map fun s => s.splitOn "." |>.foldl Name.mkStr Name.anonymous
  let modules : List Name :=
    [`LN.Core.Codec, `LN.Core.Schema, `LN.Core.Tree, `LN.Core.Check, `LN.Core.Wire, `LN.Core.Sat,
     `LN.Core.Cmd, `LN.Core.Rt, `LN.Core.RtProofs, `LN.Core.Cap, `LN.Core.Worker,
     `LN.UI.Types, `LN.UI,
     `LN.Render.Patch, `LN.Render.Diff, `LN.Render.Proofs, `LN.Render.Wire] ++ extra
  initSearchPath (← findSysroot)
  let imports := modules.toArray.map fun m => ({ module := m, importAll := true } : Import)
  let env ← importModules imports {} 0 (loadExts := false)
  let mut errs := 0
  -- 1. Check direct runtime imports of each audited module
  for idx in [0:env.header.moduleNames.size] do
    let modName := env.header.moduleNames[idx]!.toString
    if isAuditedMod modName then
      let mdata := env.header.moduleData[idx]!
      for imp in mdata.imports do
        if !imp.isMeta && bannedRuntimeImport imp.module then
          errs := errs + 1
          IO.eprintln s!"check-imports: {modName} has banned runtime import {imp.module}"
  -- 2. Check all constants in audited modules for banned references
  let mut constCount := 0
  for (c, info) in env.constants.toList do
    let some midx := env.getModuleIdxFor? c | continue
    let modName := env.header.moduleNames[midx.toNat]!.toString
    if isAuditedMod modName then
      constCount := constCount + 1
      for u in usedInInfo info do
        if bannedConst u then
          errs := errs + 1
          IO.eprintln s!"check-imports: {c} (in {modName}) references banned constant {u}"
  IO.println s!"check-imports: checked {constCount} constants across core/UI, {errs} violations"
  return if errs == 0 then 0 else 1
