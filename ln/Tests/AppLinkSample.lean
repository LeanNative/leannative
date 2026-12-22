module

public import Init.System.IO
import LN.UI
import Tests.Simple

/-! Minimal app executable used by `scripts/check-link.sh` to verify a real link without `LN.Meta.UiSchema` or `libLean.a`. -/

open LN Tests

public def main : IO UInt32 := do
  let m : Simple.Model := { count := 2, name := "Ada", notes := ["milk"] }
  let v := Simple.view m
  let w := UI.toWire v
  let b := w.encode
  let some w' := Tree.decode (σ := UI) b | IO.eprintln "decode failed"; return 1
  unless w == w' && w.hash == w'.hash do IO.eprintln "mismatch"; return 1
  let some e := w.touch? 0 [0, 0, 1, 2] 0 | IO.eprintln "touch failed"; return 1
  let some msg := v.dispatch e | IO.eprintln "dispatch failed"; return 1
  let m' := Simple.update msg m
  IO.println s!"ok bytes={b.size} hash={w.hash} count={m'.count}"
  return 0
