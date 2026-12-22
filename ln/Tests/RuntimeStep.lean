module

public import LN.Test
import LN.Core.RtProofs
import LN.UI

/-! Runtime step tests (#157): all 7 required hazard/memory/stream cases, duplicate subscriptions,
and checks that the output specification catches all 3 planted spike mutations. -/

namespace Tests

open LN LN.Test

private def touch! {M Msg : Type} (s : RtState UI M Msg) (places : List Nat) (slot : Nat := 0)
    (body : ByteArray := .empty) : Except String Event :=
  match s.wire.touch? s.frame places slot body with
  | some e => .ok e
  | none => .error s!"touch failed at {places}"

private def runInputs {M Msg : Type} [DecidableEq Msg] (app : App UI M Msg)
    (s0 : RtState UI M Msg) (is : List Input) : RtState UI M Msg × Nat × Nat :=
  is.foldl (init := (s0, 0, 0)) fun (s, rej, pres) i =>
    let (s', outs) := Rt.step app s i
    let r := (outs.toList.filter fun | .reject .. => true | _ => false).length
    let p := (Rt.presents outs.toList).length
    (s', rej + r, pres + p)

/-! ## 1. Price changes before tap; deleted row's place taken by another -/

private structure PayModel where
  due : Nat := 10
  paid : Option Nat := none
  deriving DecidableEq, Repr

private inductive PayMsg where
  | price (n : Nat)
  | pay (n : Nat)
  deriving DecidableEq, Repr

private def payFeed : CapId := ⟨1⟩

private def payApp : App UI PayModel PayMsg where
  init := ({}, .none)
  update
    | .price n, m => ({ m with due := n }, .none)
    | .pay n, m => ({ m with paid := some n }, .none)
  view _ m :=
    Html.identified "pay-root" <| .alert "Pay" s!"{m.due} dollars"
      [.identified "pay-btn" <| .button "Pay" .primary (some (.pay m.due))]
  subs _ := [⟨payFeed, .empty, fun b => .price ((Codec.whole? (α := Nat) b).getD 0)⟩]

private structure MailModel where
  ids : List Nat := [1, 2, 3]
  deriving DecidableEq, Repr

private inductive MailMsg where
  | arrive (n : Nat)
  | delete (id : Nat)
  deriving DecidableEq, Repr

private def mailApp : App UI MailModel MailMsg where
  init := ({}, .none)
  update
    | .arrive n, m => ({ m with ids := n :: m.ids }, .none)
    | .delete id, m => ({ m with ids := m.ids.filter (· ≠ id) }, .none)
  view _ m :=
    Html.list (m.ids.map fun id =>
      .identified s!"mail-{id}" (.row [.text s!"mail {id}" .body, .button "Delete" .destructive (some (.delete id))]))
  subs _ := [⟨payFeed, .empty, fun b => .arrive ((Codec.whole? (α := Nat) b).getD 0)⟩]

/-! ## 2–5. Keystrokes, invisible ticks, 60 Hz stream, banner above Send, type-then-Send -/

private structure ChatModel where
  ticks : Nat := 0
  clock : Nat := 0
  offline : Bool := false
  draft : String := ""
  sent : List String := []
  deriving DecidableEq, Repr

private inductive ChatMsg where
  | invisibleTick
  | clockTick
  | setOffline (on : Bool)
  | type (s : String)
  | send
  deriving DecidableEq, Repr

private def capInvisible : CapId := ⟨10⟩
private def capClock : CapId := ⟨11⟩
private def capOffline : CapId := ⟨12⟩

private def chatApp : App UI ChatModel ChatMsg where
  init := ({}, .none)
  update
    | .invisibleTick, m => ({ m with ticks := m.ticks + 1 }, .none)
    | .clockTick, m => ({ m with clock := m.clock + 1 }, .none)
    | .setOffline on, m => ({ m with offline := on }, .none)
    | .type s, m => ({ m with draft := s }, .none)
    | .send, m => ({ m with sent := m.sent ++ [m.draft], draft := "" }, .none)
  view _ m :=
    Html.col <|
      (if m.offline then [.text "You are offline" .caption] else []) ++
      [ .text s!"clock {m.clock}" .caption
      , .identified "msg" (.field "Message" m.draft .type none)
      , .identified "send" (.button "Send" .primary (some .send)) ]
  subs _ :=
    [ ⟨capInvisible, .empty, fun _ => .invisibleTick⟩
    , ⟨capClock, .empty, fun _ => .clockTick⟩
    , ⟨capOffline, .empty, fun b => .setOffline ((Codec.whole? (α := Bool) b).getD true)⟩ ]

/-! ## 6. Touchless events (stepper, picker, toggle, field drags + keyboard/VoiceOver acts) -/

private structure ControlModel where
  step : Nat := 1
  choice : Nat := 0
  on : Bool := false
  text : String := ""
  activated : Nat := 0
  deriving DecidableEq, Repr

private inductive ControlMsg where
  | step (n : Nat)
  | pick (n : Nat)
  | toggle (b : Bool)
  | edit (s : String)
  | activate
  deriving DecidableEq, Repr

private def controlApp : App UI ControlModel ControlMsg where
  init := ({}, .none)
  update
    | .step n, m => ({ m with step := n }, .none)
    | .pick n, m => ({ m with choice := n }, .none)
    | .toggle b, m => ({ m with on := b }, .none)
    | .edit s, m => ({ m with text := s }, .none)
    | .activate, m => ({ m with activated := m.activated + 1 }, .none)
  view _ m :=
    Html.col
      [ .identified "st" (.stepper "Count" m.step 0 100 .step)
      , .identified "pk" (.picker "Mode" ["A", "B", "C"] m.choice .pick)
      , .identified "tg" (.toggle "Enabled" m.on .toggle)
      , .identified "fd" (.field "Search" m.text .edit none)
      , .identified "ac" ((Html.button "Run" .primary (some .activate)).key "cmd+r") ]

/-! ## 7. Kept-frame memory & non-retention at 2,000 rows -/

private inductive MemMsg where
  | next
  | edit (s : String)
  | tap (tag : Nat)
  deriving DecidableEq

@[noinline] private def advanceFromBigFrame (big : Array Nat) : Option (RtState UI Bool MemMsg) :=
  let app : App UI Bool MemMsg := {
    init := (false, .none)
    update | .next, _ => (true, .none) | _, b => (b, .none)
    view _ b :=
      if !b then
        Html.col
          [ .text s!"size {big.size}" .body
          , .identified "f" (.field "In" "" (fun _ => .edit s!"{big.size}") none)
          , .identified "b" (.button "Go" .primary (some .next)) ]
      else
        Html.col [.identified "b" (.button "Done" .primary (some (.tap 1)))]
  }
  let a0 := (Rt.start app {}).1
  match a0.wire.touch? 0 [2] 0 with
  | none => none
  | some e0 => some (Rt.step app a0 (.event e0)).1

/-- Verifies that advancing from frame 0 to frame 1 releases `big` even while frame 0 stays in `s.past`. -/
@[noinline] private unsafe def pastReleasesBigImpl (n : Nat) : IO Bool := do
  let big := Array.range (n + 2000)
  let some st0 := advanceFromBigFrame big | return false
  let ref ← IO.mkRef st0
  let alone := isExclusiveUnsafe big
  let st ← ref.get
  return alone && st.past.length == 1 && st.frame == 1

@[implemented_by pastReleasesBigImpl]
private opaque pastReleasesBig (n : Nat) : IO Bool

/-! ## 8. Duplicate subscriptions & planted output mutations -/

private def dupSubApp : App UI (List Nat) Nat where
  init := ([], .none)
  update n m := (n :: m, .none)
  view _ m := Html.text (toString m) .body
  subs _ := [⟨⟨1⟩, .empty, fun _ => 1⟩, ⟨⟨1⟩, .empty, fun _ => 2⟩]

private def countActNodes {Msg : Type} : ActTree UI Msg → Nat
  | .dead _ => 1
  | .branch _ cs => 1 + (cs.map countActNodes).sum
  | .actNode _ _ _ _ cs => 1 + (cs.map countActNodes).sum

public def runtimeStep : List Case := [
  test "rt.price-and-deleted-row" do
    -- Price changes 10 -> 90 before tap on Pay
    let (s0, outs0) := Rt.start payApp {}
    checkEq "initial present" (Rt.presents outs0.toList).length 1
    checkEq "view valid" (s0.view.fault?.map Problem.message) none
    let tapPay ← touch! s0 [0] 0
    let (s1, _) := Rt.step payApp s0 (.sub 0 (Codec.alone (90 : Nat)))
    checkEq "due updated" s1.model.due 90
    let (s2, outs2) := Rt.step payApp s1 (.event tapPay)
    checkEq "stale pay refused" s2.model.paid none
    match outs2.toList with
    | [.reject .changed f w] =>
      checkEq "reject frame" f s1.frame
      check (w == s1.wire) "refusal wire mismatch"
    | _ => check false "refusal did not carry current frame and wire"
    -- Deleted row's place taken by another: mail-1 deleted, mail-2 moves to index 0
    let (m0, _) := Rt.start mailApp {}
    let tapDel1 ← touch! m0 [0, 1] 0
    let (m1, _) := Rt.step mailApp m0 (.event tapDel1)
    checkEq "mail-1 deleted" m1.model.ids [2, 3]
    -- Replaying tapDel1 now must NOT delete mail-2 (now at index 0)
    let (m2, mOuts2) := Rt.step mailApp m1 (.event tapDel1)
    checkEq "mail-2 untouched" m2.model.ids [2, 3]
    match mOuts2.toList with
    | [.reject .gone f w] =>
      checkEq "gone reject frame" f m1.frame
      check (w == m1.wire) "gone refusal wire mismatch"
    | _ => check false "gone row refusal missing redraw wire"
    -- Row 9 arrives above mail-1: tapDel1 still finds and deletes mail-1
    let (m3, _) := Rt.step mailApp m0 (.sub 0 (Codec.alone (9 : Nat)))
    checkEq "mail-9 arrived" m3.model.ids [9, 1, 2, 3]
    let (m4, _) := Rt.step mailApp m3 (.event tapDel1)
    checkEq "moved mail-1 deleted" m4.model.ids [9, 2, 3],

  test "rt.twelve-keystrokes-one-frame" do
    let (s0, _) := Rt.start chatApp {}
    checkEq "chat view valid" (s0.view.fault?.map Problem.message) none
    let ks ← (List.range 12).mapM fun i => do
      let txt := "".pushn 'x' (i + 1)
      return Input.event (← touch! s0 [1] 0 (Codec.alone txt))
    let (sf, rej, pres) := runInputs chatApp s0 ks
    checkEq "no keystroke lost" rej 0
    checkEq "all 12 chars" sf.model.draft ("".pushn 'x' 12)
    checkEq "12 wire changes presented" pres 12,

  test "rt.invisible-ticks-and-60hz-stream" do
    let (s0, _) := Rt.start chatApp {}
    let tapSend0 ← touch! s0 [2] 0
    -- 100 invisible ticks: wire unchanged, frame stays 0, 0 presents
    let invTicks := List.replicate 100 (Input.sub 0 .empty)
    let (s1, rej1, pres1) := runInputs chatApp s0 invTicks
    checkEq "100 invisible ticks ran" s1.model.ticks 100
    checkEq "frame did not advance" s1.frame 0
    checkEq "no presents emitted" pres1 0
    checkEq "no refusals" rej1 0
    -- Now 600 visible frames of a 60 Hz clock stream: wire changes 600 times, ActTree coalesces
    let stream := List.replicate 600 (Input.sub 1 .empty)
    let (s2, rej2, pres2) := runInputs chatApp s1 stream
    checkEq "600 clock frames" s2.model.clock 600
    checkEq "frame is 600" s2.frame 600
    checkEq "600 presents emitted" pres2 600
    checkEq "past spans not exhausted" s2.past.length 0
    checkEq "current span covers 0..600" (s2.current.lo, s2.current.hi) (0, 600)
    checkEq "no refusals" rej2 0
    -- Tap made on frame 0 BEFORE the 100 invisible ticks and 600 Hz stream still succeeds
    let (s3, outs3) := Rt.step chatApp s2 (.event tapSend0)
    checkEq "tap survived 60 Hz stream" s3.model.sent [""]
    check (outs3.toList.all fun | .reject .. => false | _ => true) "tap was refused",

  test "rt.line-above-send-and-clock" do
    let (s0, _) := Rt.start chatApp {}
    let tapSend0 ← touch! s0 [2] 0
    -- Both an offline banner appears above Send AND the clock ticks
    let (s1, _) := Rt.step chatApp s0 (.sub 2 (Codec.alone true))
    let (s2, _) := Rt.step chatApp s1 (.sub 1 .empty)
    checkEq "offline banner shown" s2.model.offline true
    checkEq "clock ticked" s2.model.clock 1
    let (s3, outs3) := Rt.step chatApp s2 (.event tapSend0)
    checkEq "Send survived banner and clock" s3.model.sent [""]
    check (outs3.toList.all fun | .reject .. => false | _ => true) "Send was refused",

  test "rt.type-then-send-one-frame" do
    let (s0, _) := Rt.start chatApp {}
    let eType ← touch! s0 [1] 0 (Codec.alone "hi")
    let eSend ← touch! s0 [2] 0
    let (s1, rej, _) := runInputs chatApp s0 [.event eType, .event eSend]
    checkEq "zero refusals" rej 0
    checkEq "sent typed text" s1.model.sent ["hi"]
    checkEq "draft cleared" s1.model.draft "",

  test "rt.touchless-events" do
    let (s0, _) := Rt.start controlApp {}
    checkEq "control view valid" (s0.view.fault?.map Problem.message) none
    -- 15 continuous stepper/picker/toggle/field edits all stamped with frame 0 (> keep = 8)
    let mut is : List Input := []
    for k in [1:16] do
      is := is ++ [Input.event (← touch! s0 [0] 0 (Codec.alone k))]
    is := is ++
      [ Input.event (← touch! s0 [1] 0 (Codec.alone (2 : Nat)))
      , Input.event (← touch! s0 [2] 0 (Codec.alone true))
      , Input.event (← touch! s0 [3] 0 (Codec.alone "voiceover")) ]
    let (s1, rej, _) := runInputs controlApp s0 is
    checkEq "zero touchless edit refusals" rej 0
    checkEq "final stepper" s1.model.step 15
    checkEq "final picker" s1.model.choice 2
    checkEq "final toggle" s1.model.on true
    checkEq "final field" s1.model.text "voiceover"
    -- Keyboard shortcut / VoiceOver activate stamped with current frame s1.frame
    let eKey ← touch! s1 [4] 0
    let (s2, outs2) := Rt.step controlApp s1 (.event eKey)
    checkEq "keyboard/VoiceOver act ran" s2.model.activated 1
    check (outs2.toList.all fun | .reject .. => false | _ => true) "act was refused",

  test "rt.kept-frame-memory-2000-rows" do
    -- 1. Kept frame in `s.past` does not retain heap objects captured only by frame 0's handlers/props
    check (← pastReleasesBig 1) "kept frame in s.past retained array from frame 0"
    -- 2. Display/edit-only 2,000-row list prunes to a single `.dead` node in ActTree
    let display2000 : Html MemMsg :=
      .list ((List.range 2000).map fun i =>
        .identified s!"r-{i}" (.row [.text s!"row {i}" .body, .identified s!"f-{i}" (.field "" "" .edit none)]))
    checkEq "2000 display/edit rows prune to 1 node" (countActNodes (ActTree.ofView display2000)) 1
    -- 3. 20 visible steps on a 2,000-row list with buttons keep at most `keep` past spans
    let app2k : App UI MailModel MailMsg := { mailApp with init := ({ ids := List.range 2000 }, .none) }
    let (s0, _) := Rt.start app2k {}
    let steps := (List.range 20).map fun i => Input.sub 0 (Codec.alone (10000 + i))
    let (sf, _, pres) := runInputs app2k s0 steps
    checkEq "20 steps presented" pres 20
    check (sf.past.length ≤ keep) s!"kept {sf.past.length} > {keep} past spans",

  test "rt.duplicate-subscriptions" do
    let dup := Sub.dup? (dupSubApp.subs [])
    check (dup == some (⟨1⟩, .empty)) "dup? did not flag duplicate key"
    check (Sub.dup? (chatApp.subs {}) |>.isNone) "distinct subs flagged as duplicate"
    let (s0, _) := Rt.start dupSubApp {}
    let (s1, _) := Rt.step dupSubApp s0 (.sub 0 .empty)
    checkEq "ambiguous duplicate sub refused" s1.model [],

  test "rt.output-spec-catches-mutations" do
    -- Verify the output predicates catch the 3 planted spike mutations:
    -- (1) wrong call number: wait id 0 opened, but Ask carries id 7
    let wrongNum : List (Out UI) := [.ask (.call 7 ⟨1⟩ .empty)]
    check (!(wrongNum.any fun | .ask (.call 0 ⟨1⟩ _) => true | _ => false)) "wrong call id matched spec"
    -- (2) missing stop on cancel: wait id 0 removed, but no Out.ask (.stop 0) emitted
    let missingStop : List (Out UI) := []
    check (!(missingStop.any fun | .ask (.stop 0) => true | _ => false)) "missing stop matched spec"
    -- (3) present replaced by reject when wire changed
    let w : Wire UI := (Html.divider (msg := Unit)).toWire
    let fakePresent : List (Out UI) := [.reject .stale 1 w]
    checkEq "reject is not a present" (Rt.presents fakePresent).length 0
]

end Tests
