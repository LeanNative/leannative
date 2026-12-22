module

public import LN.Test
import Examples.Simple
import LN.Render.CAbi
import LN.Render.Diff
import LN.Render.Proofs
import LN.Render.Wire
import LN.UI

/-! Tests for the pure-Lean shared reconciler `LN.Render`:
- `diff_self` and `apply_diff` on random and structured `Wire UI` trees
- Keyed sibling reuse (`moveChild`), early keyed removal (`removeChild`), and in-place slot/prop/decor updates
- Canonical `Patch UI` / `List (Patch UI)` codec roundtrip, negative cases, and golden `render.patch-format.txt`
- `LN.Render.CAbi` end-to-end session driving `Examples.Simple` through `Event` bytes and `Patch` bytes
-/

namespace Tests

open LN LN.Render LN.Test

private def renderHex (b : ByteArray) : String :=
  String.join (b.toList.map fun x => String.ofList ((Nat.toDigits 16 (x.toNat + 256)).drop 1))

private def samplePatches : List (String × Nat × Patch UI) :=
  let rootTree : Wire UI := (Html.identified "r" (Html.text "hi" .title) : Html Unit).toWire
  let childTree : Wire UI := (Html.identified "n0" (Html.text "Buy milk" .body) : Html Unit).toWire
  let d : Decor := { tone := .positive, mono := true, symbol := "star" }
  let btnProps : UI.Props .button := ⟨"Add", .primary⟩
  let btnSlots : UI.Slot .button → Bool := fun | .onClick => true
  [ ("replaceRoot", 0, .replaceRoot rootTree)
  , ("updateDecor", 1, .updateDecor [0, 1] d)
  , ("updateProps", 2, .updateProps [0, 0, 0] .button btnProps)
  , ("updateSlots", 3, .updateSlots [0, 2, 1, 0] .button btnSlots)
  , ("insertChild", 4, .insertChild [0, 2] 2 childTree)
  , ("removeChild", 5, .removeChild [0, 2] 2)
  , ("moveChild", 6, .moveChild [0] 2 0) ]

private def renderGoldenText : String :=
  let singles := samplePatches.map fun (name, tag, p) =>
    s!"{name} {tag} {renderHex p.encode}\n"
  let batch := s!"batch 255 {renderHex (Patch.encodeList (samplePatches.map (·.2.2)))}\n"
  String.join singles ++ batch

private instance {σ : Schema} [Schema.Data σ] : Repr (Wire σ) := ⟨fun w _ => repr w.encode.toList⟩

private def genRenderDecor : Gen Decor := do
  return { tone := ← Gen.oneOf .standard [.tint, .positive, .warning]
           mono := ← Gen.bool
           symbol := ← Gen.string "ab" 0 3
           swipe := ← Gen.oneOf .none [.leading, .trailing] }

private def genRenderWire : (depth : Nat) → Gen (Wire UI)
  | 0 => return (Html.divider : Html Unit).toWire
  | depth + 1 => do
    let kids ← Gen.list 0 4 (genRenderWire depth)
    let kids := kids.mapIdx fun i c =>
      match c with
      | .node k _ d p h cs =>
        -- Mix keyed and unkeyed children so both paths are fuzzed
        .node k (if i % 2 == 0 then some s!"k{i}" else none) d p h cs
    let word := Gen.string "abé" 0 5
    let tap : Option Unit := if ← Gen.bool then some () else none
    let h : Html Unit ← Gen.oneOf (.col []) [
      .row [], .text (← word) .body, .button (← word) .primary tap,
      .labeled (← word) (← word), .divider, .spacer]
    let d ← if ← Gen.bool then genRenderDecor else pure {}
    let base := (h.decor d).toWire
    match base with
    | .node k i dep p on _ =>
      if k == .col || k == .row then return .node k i dep p on kids
      else return base

private def mkRows (names : List String) : Wire UI :=
  (Html.list (names.map fun n =>
    Html.identified s!"row-{n}" (Html.text n .body)) : Html Unit).toWire

public def render : List Case := [
  golden "render.patch-format" do
    return renderGoldenText,

  test "render.every-patch-roundtrip" do
    for (name, _, p) in samplePatches do
      let enc := p.encode
      check (Patch.decode enc == some p) s!"{name} failed single Patch decode/encode roundtrip"
      check (Patch.decode (σ := UI) (enc.push 0) == none) s!"{name} accepted trailing byte"
    let ps := samplePatches.map (·.2.2)
    let benc := Patch.encodeList ps
    check (Patch.decodeList benc == some ps) "batch failed decodeList/encodeList roundtrip"
    check (Patch.decodeList (σ := UI) (benc.push 0) == none) "batch accepted trailing byte"
    check (Patch.decodeList (σ := UI) ⟨#[2, 0]⟩ == none) "wrong patch version accepted"
    check (Patch.decodeList (σ := UI) ⟨#[1, 1, 7]⟩ == none) "unknown patch tag 7 accepted"
    check (Patch.decodeList (σ := UI) ⟨#[1, 0x80, 0]⟩ == none) "non-canonical varint count accepted",

  test "render.diff-self-and-minimal-simple" do
    let m0 : Examples.Simple.Model := {}
    let w0 := (Examples.Simple.view {} m0).toWire
    check (diff w0 w0 == []) "diff w0 w0 was not empty"
    -- Increment count: only the single count text node props should change!
    let m1 : Examples.Simple.Model := { m0 with count := 1 }
    let w1 := (Examples.Simple.view {} m1).toWire
    let ps1 := diff w0 w1
    checkEq "increment count emits 1 patch" ps1.length 1
    match ps1 with
    | [.updateProps _ .text _] => pure ()
    | _ => check false "increment count did not emit a single updateProps .text patch"
    check (applyPatches ps1 w0 == some w1) "applyPatches failed on count increment"
    -- Typing a note enables Add button via updateSlots (in-place on unkeyed button!) + updates draft props
    let m2 : Examples.Simple.Model := { m1 with draft := "milk" }
    let w2 := (Examples.Simple.view {} m2).toWire
    let ps2 := diff w1 w2
    check (applyPatches ps2 w1 == some w2) "applyPatches failed on draft typing"
    check (ps2.any fun | .updateSlots _ .button _ => true | _ => false)
      "enabling Add button should reuse button via updateSlots"
    check (ps2.all fun | .replaceRoot _ => false | .insertChild .. => false | .removeChild .. => false | _ => true)
      "typing draft should not insert/remove/replace nodes",

  test "render.keyed-move-and-early-remove" do
    let a := mkRows ["a", "b", "c"]
    let b := mkRows ["c", "a", "b"]
    let psMove := diff a b
    check (applyPatches psMove a == some b) "applyPatches failed on keyed move"
    check (psMove.any fun | .moveChild [] 2 0 => true | _ => false) "expected moveChild [] 2 0"
    check (psMove.all fun | .insertChild .. => false | .removeChild .. => false | _ => true)
      "keyed reorder should not insert or remove children"
    -- Removing the first row of a 50-row list emits a single removeChild, not 50 moves
    let big := mkRows ((List.range 50).map toString)
    let afterDel := mkRows (((List.range 50).drop 1).map toString)
    let psDel := diff big afterDel
    checkEq "deleting head of 50-row list emits 1 patch" psDel.length 1
    check (psDel == [.removeChild [] 0]) "expected single removeChild [] 0"
    check (applyPatches psDel big == some afterDel) "applyPatches failed on head removal",

  prop "render.apply-diff-random"
    (do return (← genRenderWire 3, ← genRenderWire 3)) (count := 200)
    fun (a, b) => do
      check (diff a a == []) "diff a a != []"
      let ps := diff a b
      check (applyPatches ps a == some b) "applyPatches (diff a b) a != some b"
      let enc := Patch.encodeList ps
      check (Patch.decodeList enc == some ps) "Patch.decodeList (Patch.encodeList (diff a b)) != some ps",

  test "render.cabi-simple-roundtrip" do
    let h ← LN.Render.CAbi.lnSimpleInit 390 0
    check (h != 0) "lnSimpleInit returned 0"
    try
      -- Initial takePatches returns version=1, status=0, frame=0, [replaceRoot w0]
      let initBytes ← LN.Render.CAbi.lnSimpleTakePatches h
      check (initBytes.size > 4 && initBytes[0]! == 1 && initBytes[1]! == 0) "bad initial StepResult header"
      let (w0, frame0) ← match Codec.nat.get initBytes 2 with
        | some (f, j) =>
          match (Codec.list (α := Patch UI)).get initBytes j with
          | some ([.replaceRoot w], k) =>
            checkEq "initial bytes consumed" k initBytes.size
            pure (w, f)
          | _ => throw (IO.userError "expected single replaceRoot in initial patches")
        | none => throw (IO.userError "failed to parse initial frame")
      checkEq "initial frame" frame0 0
      -- Tap +1 (at [0, 0, 1, 2], slot 0)
      let some evInc := w0.touch? frame0 [0, 0, 1, 2] 0 (Codec.alone ()) | throw (IO.userError "touch +1 failed")
      let res1 ← LN.Render.CAbi.lnSimpleStepEvent h evInc.encode
      check (res1.size > 4 && res1[0]! == 1 && res1[1]! == 0) "bad step1 header"
      let some (f1, j1) := Codec.nat.get res1 2 | throw (IO.userError "bad frame1")
      let some (ps1, k1) := (Codec.list (α := Patch UI)).get res1 j1 | throw (IO.userError "bad patches1")
      checkEq "step1 bytes consumed" k1 res1.size
      checkEq "frame1" f1 1
      let some w1 := applyPatches ps1 w0 | throw (IO.userError "applyPatches step1 failed")
      check (w1 == (Examples.Simple.view {} { count := 1 }).toWire) "step1 wire mismatch"
      -- Tap leannative.com (at [0, 3, 0], slot 0) -> triggers openUrl ask
      let some evOpen := w1.touch? f1 [0, 3, 0] 0 (Codec.alone ()) | throw (IO.userError "touch open failed")
      let res2 ← LN.Render.CAbi.lnSimpleStepEvent h evOpen.encode
      let some (f2, j2) := Codec.nat.get res2 2 | throw (IO.userError "bad frame2")
      checkEq "frame2" f2 2
      let some (ps2, _) := (Codec.list (α := Patch UI)).get res2 j2 | throw (IO.userError "bad patches2")
      let some w2 := applyPatches ps2 w1 | throw (IO.userError "applyPatches step2 failed")
      -- Replaying evOpen while button is disabled (opening = true) emits reject (status = 1)
      let resRej ← LN.Render.CAbi.lnSimpleStepEvent h evOpen.encode
      check (resRej.size > 3 && resRej[0]! == 1 && resRej[1]! == 1) "expected reject status=1 while opening"
      -- Drain asks: should contain 1 call ask with id=0, cap=0x0101, req=Codec.alone "https://leannative.com"
      let askBytes ← LN.Render.CAbi.lnSimpleDrainAsks h
      check (askBytes.size > 3 && askBytes[0]! == 1 && askBytes[1]! == 1 && askBytes[2]! == 0)
        "expected 1 call ask from openUrl"
      -- Reply ok(true) to callId=0
      let res3 ← LN.Render.CAbi.lnSimpleReplyCap h 0 1 0 (Codec.alone true)
      let some (f3, j3) := Codec.nat.get res3 2 | throw (IO.userError "bad frame3")
      let some (ps3, _) := (Codec.list (α := Patch UI)).get res3 j3 | throw (IO.userError "bad patches3")
      let some w3 := applyPatches ps3 w2 | throw (IO.userError "applyPatches step3 failed")
      checkEq "frame3" f3 3
      check (w3 == (Examples.Simple.view {} { count := 1, status := "opened https://leannative.com" }).toWire)
        "step3 wire mismatch"
    finally
      LN.Render.CAbi.lnSimpleFree h
]

end Tests
