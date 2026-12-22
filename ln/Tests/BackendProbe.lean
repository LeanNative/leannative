module

public import Init.System.IO
import LN.UI
import Tests.Simple

/-! Deterministic probe compiled through both C and `lean-silicon` (`scripts/check-backends.sh`). -/

open LN Tests

private def hex (b : ByteArray) : String :=
  String.join (b.toList.map fun x => String.ofList ((Nat.toDigits 16 (x.toNat + 256)).drop 1))

private def everyKindProbe : List (Html String) :=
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
    |>.map fun h => h.identified s!"id-{(UI.kindName h.kind)}"

private def deepTree : Nat → Html String
  | 0 => .divider
  | n + 1 => .col [deepTree n]

private def wideRows (n : Nat) : Html String :=
  .list ((List.range n).map fun i =>
    .identified s!"row-{i}" (.row [.text s!"item {i}" .body, .button "Del" .destructive (some s!"del-{i}")]))

public def main : IO UInt32 := do
  -- 1. All 29 UI kinds: wire bytes, hash, decode round-trip, fault?
  for h in everyKindProbe do
    let w := UI.toWire h
    let b := w.encode
    let ok := Tree.decode (σ := UI) b == some w && h.fault?.isNone
    IO.println s!"kind {UI.kindName h.kind} {b.size} {w.hash} {ok} {hex b}"
  -- 2. Simple app over 3 states + event round-trip & dispatch
  let states : List Simple.Model :=
    [ {}, { count := 3, name := "Ada", draft := " eggs ", notes := ["milk"] },
      { count := -2, name := "Bob", draft := "", notes := ["a", "b", "c"], status := "ok" } ]
  for m in states do
    let v := Simple.view m
    let w := v.toWire
    let b := w.encode
    let decOk := Tree.decode (σ := UI) b == some w
    let some e := w.touch? 5 [0, 0, 1, 2] 0 | IO.eprintln "simple touch"; return 1
    let some e' := Event.decode e.encode | IO.eprintln "event decode"; return 1
    let adv := w.advertises e'
    let msg := (v.dispatch e').map (reprStr ·) |>.getD "none"
    IO.println s!"simple {b.size} {w.hash} {decOk} {adv} {msg} {v.allIds.length}"
  -- 3. Wide list (2,000 rows) + deep tree (maxDepth - 1)
  let wt := wideRows 2000
  let ww := UI.toWire wt
  let wb := ww.encode
  let wDec := Tree.decode (σ := UI) wb == some ww
  let some we := ww.touch? 1 [1999, 1] 0 | IO.eprintln "wide touch"; return 1
  let wMsg := (wt.dispatch we).getD "none"
  IO.println s!"wide {wb.size} {ww.hash} {wDec} {wt.allIds.length} {wMsg}"
  let dt := deepTree (maxDepth - 1)
  let dw := dt.toWire
  let db := dw.encode
  let dDec := Tree.decode (σ := UI) db == some dw
  IO.println s!"deep {db.size} {dw.hash} {dDec} {dt.fault?.isNone}"
  return 0
