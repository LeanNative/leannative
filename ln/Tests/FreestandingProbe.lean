module
prelude

public import Init.Util
public import LN.Core.Rt
public import LN.Render.Diff
public import LN.Render.Wire
public import Tests.Simple

/-!
Freestanding execution gate (`scripts/check-freestanding.sh`):
Compiles and executes real `LN.Core` + `LN.UI` + `LN.Render` + `Tests.Simple` AND their real
transitive pure `Init.*` closure via `lean-silicon` WITHOUT `--no-init`, linking ONLY against
`lean-silicon emit-mini-rt --small-nat` + `rt/mini_supp.c` + `rt/freestanding_main.c` + system libc
(ZERO `libleanrt`, `libInit`, `libStd`, `libgmp`, `libuv`, `libc++`, or `libleanshared`).
-/

public section

namespace Tests.FreestandingProbe

open LN LN.Render Tests

/-- Representative nodes covering all 29 `LN.UI` kinds, each uniquely identified. -/
def everyKindProbe : List (Html String) :=
  let b := (Html.button "OK" .plain (some "ok") : Html String)
  [ .text "a" .title, .col [.divider], .row [.spacer], b, .field "p" "v" id (some "go"), .toggle "t" true toString
  , .divider, .spacer, .input .email "l" "p" "v" id none, .list [.identified "r" (.text "row" .body)]
  , .section "h" "f" [.identified "r" (.text "row" .body)], .labeled "l" "v"
  , .screen "s" (some "back") [.divider] (depth := 1), .toolbar [b] (placement := .confirm)
  , .tabs ["a", "b"] ["x", "y"] 1 toString [.divider], .split 1 [.identified "s" (.screen "s" none [])]
  , .sheet "s" none [.divider] (size := .medium), .alert "t" "m" [b] (style := .actionSheet)
  , .picker "p" ["a", "b"] 1 toString, .progress "p", .icon "star", .qr "text", .share "s" "path" (file := true)
  , .link "l" "https://example.com", .page "index.html", .document "d" true id, .empty "t" "i" "m" [b]
  , .disclosure "d" false toString [.divider], .stepper "s" 2 1 3 toString (detail := "2 of 3") ]
    |>.map fun h => h.identified ("id-" ++ UI.kindName h.kind)

/-- Apply a list of `Simple.Msg` updates to a `Simple.Model`. -/
def applyMsgs (m : Simple.Model) (ms : List Simple.Msg) : Simple.Model :=
  ms.foldl (fun acc msg => Simple.update msg acc) m

/-- First state of the freestanding `Simple` trace (positive count, trimmed draft, note added, link opened). -/
def modelA (seed : UInt8) : Simple.Model :=
  applyMsgs {}
    [ .inc, .inc, .inc
    , .name ("Ada-" ++ toString seed.toNat)
    , .draft "  eggs  "
    , .addNote
    , .openSite
    , .opened true ]

/-- Second state of the freestanding `Simple` trace (negative count `-2`, second note, failed open). -/
def modelB (seed : UInt8) : Simple.Model :=
  applyMsgs (modelA seed)
    [ .dec, .dec, .dec, .dec, .dec
    , .draft ("milk-" ++ toString seed.toNat)
    , .addNote
    , .opened false ]

/-- Minimal pure `App` wrapping `Tests.Simple` for freestanding `Rt.start` + `Rt.step` execution. -/
def simpleApp : App UI Simple.Model Simple.Msg where
  init := ({}, Cmd.none)
  update msg m := (Simple.update msg m, Cmd.none)
  view _ m := Simple.view m

/-- Check that every node in `everyKindProbe` encodes, decodes identically, and has no faults. -/
def checkAllKinds : List (Html String) → Bool
  | [] => true
  | h :: hs =>
    let w := UI.toWire h
    let b := w.encode
    (Tree.decode (σ := UI) b == some w) && h.fault?.isNone && checkAllKinds hs

/-- Hash all 29 UI kinds' canonical wire bytes into a single deterministic `UInt64`. -/
def hashAllKinds : List (Html String) → UInt64 → UInt64
  | [], acc => acc
  | h :: hs, acc =>
    let w := UI.toWire h
    let b := w.encode
    let acc1 := Tree.mix acc w.hash
    let acc2 := Tree.fnvFrom b b.size 0 acc1
    hashAllKinds hs acc2

/-- Runs 8 independent freestanding checks across `LN.Core`, `LN.UI`, `LN.Render`, and `Tests.Simple`.
Returns bitmask `0xFF` (255) when every invariant holds. -/
@[export ln_fs_run]
def runCheck (seed : UInt8) : UInt64 :=
  let m0 := modelA seed
  let m1 := modelB seed
  -- Bit 0: Tests.Simple state machine (`update`, `greeting`, `trimAscii`, negative `Int` count)
  let simpleOk : UInt64 :=
    if decide (m0.count = 3) && decide (m1.count = -2) &&
       m1.notes == ["eggs", "milk-" ++ toString seed.toNat] &&
       m0.status == "opened https://leannative.com" &&
       m1.status == "the host could not open it" &&
       Simple.greeting m0 == "Hello, Ada-" ++ toString seed.toNat
    then 1 else 0
  let v0 := Simple.view m0
  let v1 := Simple.view m1
  -- Bit 1: LN.Core.Check (`Tree.fault?`, `allIds`)
  let checkOk : UInt64 :=
    if v0.fault?.isNone && v1.fault?.isNone && v1.allIds.length == v0.allIds.length + 1
    then 2 else 0
  let w0 := UI.toWire v0
  let w1 := UI.toWire v1
  let b0 := w0.encode
  let b1 := w1.encode
  -- Bit 2: LN.UI.toWire + LN.Core.Wire (`encode` / `decode` / `hash`)
  let wireOk : UInt64 :=
    if b0.size > 0 && b1.size > 0 &&
       Tree.decode (σ := UI) b0 == some w0 &&
       Tree.decode (σ := UI) b1 == some w1 &&
       decide (w0.hash ≠ w1.hash)
    then 4 else 0
  -- Bit 3: Event touch, canonical encode/decode, advertise, and dispatch
  let eventOk : UInt64 :=
    match w0.touch? 5 [0, 0, 1, 2] 0 with
    | some e =>
      match Event.decode e.encode with
      | some e' =>
        if w0.advertises e' && v0.dispatch e' == some .inc then 8 else 0
      | none => 0
    | none => 0
  -- Bit 4: LN.Render.diff + Patch.encodeList/decodeList + applyPatches
  let ps := diff w0 w1
  let pb := Patch.encodeList ps
  let renderOk : UInt64 :=
    if !ps.isEmpty && Patch.decodeList pb == some ps && applyPatches ps w0 == some w1
    then 16 else 0
  -- Bit 5: LN.Core.Codec canonical round-trip on negative/positive Int, Nat, List String
  let sample : Int × Nat × List String :=
    (-42 - Int.ofNat seed.toNat, seed.toNat * 300 + 7, ["α", "ln-fs-" ++ toString seed.toNat])
  let codecOk : UInt64 :=
    if decide (Codec.whole? (Codec.alone sample) = some sample) then 32 else 0
  -- Bit 6: LN.Core.Rt (`Rt.start` + `Rt.step` presenting frame 1 and rejecting bad path)
  let rtOk : UInt64 :=
    let (s0, outs0) := Rt.start simpleApp {}
    match s0.wire.touch? 0 [0, 0, 1, 2] 0 with
    | some evInc =>
      let (s1, outs1) := Rt.step simpleApp s0 (.event evInc)
      let badEv : Event := { frame := 0, path := [.id "missing"], kind := 0, slot := 0, body := ByteArray.empty }
      let (s2, outs2) := Rt.step simpleApp s1 (.event badEv)
      let presented1 := match outs1.toList with
        | Out.present 1 w :: _ => decide (w = s1.wire)
        | _ => false
      let rejected2 := match outs2.toList with
        | Out.reject .gone 1 w :: _ => decide (w = s1.wire)
        | _ => false
      if outs0.size == 1 && s1.frame == 1 && decide (s1.model.count = 1) &&
         presented1 && s2.frame == 1 && rejected2
      then 64 else 0
    | none => 0
  -- Bit 7: All 29 LN.UI kinds round-trip + fault-free
  let kindsOk : UInt64 :=
    Lean.effectThen seed fun _ =>
      let _ := Lean.keepEffect seed
      if everyKindProbe.length == 29 && checkAllKinds everyKindProbe then 128 else 0
  simpleOk + checkOk + wireOk + eventOk + renderOk + codecOk + rtOk + kindsOk

/-- Deterministic 64-bit digest over real `Simple` wires, events, patches, and all 29 UI kinds. -/
@[export ln_fs_digest]
def digest (seed : UInt8) : UInt64 :=
  let m0 := modelA seed
  let m1 := modelB seed
  let w0 := UI.toWire (Simple.view m0)
  let w1 := UI.toWire (Simple.view m1)
  let b0 := w0.encode
  let b1 := w1.encode
  let ps := diff w0 w1
  let pb := Patch.encodeList ps
  let evBytes := match w0.touch? 5 [0, 0, 1, 2] 0 with
    | some e => e.encode
    | none => ByteArray.empty
  let h0 : UInt64 := 0xcbf29ce484222325
  let h1 := Tree.mix (Tree.mix h0 w0.hash) w1.hash
  let h2 := Tree.fnvFrom b0 b0.size 0 h1
  let h3 := Tree.fnvFrom b1 b1.size 0 h2
  let h4 := Tree.fnvFrom pb pb.size 0 h3
  let h5 := Tree.fnvFrom evBytes evBytes.size 0 h4
  hashAllKinds everyKindProbe h5

end Tests.FreestandingProbe
