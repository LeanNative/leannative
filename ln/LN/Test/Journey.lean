module

public import LN.Host.Mem
public import LN.Test.Case
public import LN.UI

/-!
Journeys as pure Lean values executed on `MemHost`.

A `Journey` holds initial `Env`, capability fakes, optional worker state, and a list of `JStep`s.
`Journey.toCase` turns any journey into a `LN.Test.Case` so `lake exe lntest` runs it and records
its elapsed time with `--stamp`.
-/

public section

namespace LN.Test

open LN

/-- One step in a pure headless journey running on `MemHost`. -/
inductive JStep (σ : Schema) (Model Msg : Type) where
  /-- Documentary label / checkpoint. -/
  | note (label : String)
  /-- Touch the node whose id is `id` on the current wire. -/
  | tapId (id : String) (slot : Nat := 0) (body : ByteArray := .empty)
  /-- Touch the node at explicit child indices. -/
  | touch (places : List Nat) (slot : Nat := 0) (body : ByteArray := .empty)
  /-- Feed a raw `Event` directly (e.g. replaying an earlier frame's event). -/
  | rawEvent (e : Event)
  /-- Answer all pending capability calls via registered fakes. -/
  | drainCalls (fuel : Nat := 64)
  /-- Answer a specific pending call with an explicit `Result`. -/
  | replyCall (callId : Nat) (res : Result)
  /-- Advance the virtual clock by `ms` milliseconds, firing due timers. -/
  | advance (ms : Nat)
  /-- Deliver `payload` to matching live subscriptions for `cap`. -/
  | emitSub (cap : CapId) (payload : ByteArray)
  /-- Update viewport width / dark mode. -/
  | setEnv (env : Env)
  /-- Assert current view passes `fault? = none` and canonical wire roundtrip. -/
  | expectValid
  /-- Assert the immediately preceding step emitted a rejection. -/
  | expectRejected (why : Option Reject := none)
  /-- Run a custom assertion over the full `MemHost` state. -/
  | check (what : String) (pred : MemHost σ Model Msg → Except String Unit)

/-- A complete journey as a reusable Lean value. -/
structure Journey (σ : Schema) (Model Msg : Type) where
  name : String
  description : String := ""
  env : Env := {}
  fakes : List CapFake := []
  workerEnv : Worker.Env := {}
  steps : List (JStep σ Model Msg)

/-- Summary produced when a journey finishes on `MemHost`. -/
structure JourneyReport where
  name : String
  stepsRun : Nat
  finalFrame : Nat
  finalClockMs : Nat
  rejectCount : Nat
  passed : Bool
  failure : Option String
  deriving @[expose] DecidableEq, Repr

/-! ## Wire lookup helpers for `LN.Core.Tree` and `LN.UI` -/

mutual
def findIdPlacesGo {σ : Schema} (target : String) : Wire σ → List Nat → Option (List Nat)
  | .node _ i _ _ _ cs, rev =>
    if i == some target then some rev.reverse
    else findIdPlacesKids target cs 0 rev

def findIdPlacesKids {σ : Schema} (target : String) : List (Wire σ) → Nat → List Nat → Option (List Nat)
  | [], _, _ => none
  | c :: cs, idx, rev =>
    match findIdPlacesGo target c (idx :: rev) with
    | some p => some p
    | none => findIdPlacesKids target cs (idx + 1) rev
end

def findIdPlaces? {σ : Schema} (w : Wire σ) (target : String) : Option (List Nat) :=
  findIdPlacesGo target w []

mutual
def findUIGo (pred : Wire UI → Bool) : Wire UI → List Nat → Option (List Nat × Wire UI)
  | n@(.node _ _ _ _ _ cs), rev =>
    if pred n then some (rev.reverse, n)
    else findUIKids pred cs 0 rev

def findUIKids (pred : Wire UI → Bool) : List (Wire UI) → Nat → List Nat → Option (List Nat × Wire UI)
  | [], _, _ => none
  | c :: cs, idx, rev =>
    match findUIGo pred c (idx :: rev) with
    | some r => some r
    | none => findUIKids pred cs (idx + 1) rev
end

def findUI? (w : Wire UI) (pred : Wire UI → Bool) : Option (List Nat × Wire UI) :=
  findUIGo pred w []

mutual
def wireContainsText (needle : String) : Wire UI → Bool
  | w@(.node _ _ _ _ _ cs) =>
    let here := match w with
      | .node .text (props := p) .. => p.s == needle
      | .node .labeled (props := p) .. => p.label == needle || p.value == needle
      | .node .button (props := p) .. => p.label == needle
      | .node .section (props := p) .. => p.header == needle || p.footer == needle
      | .node .screen (props := p) .. => p.title == needle
      | .node .sheet (props := p) .. => p.title == needle
      | .node .alert (props := p) .. => p.title == needle || p.message == needle
      | .node .empty (props := p) .. => p.title == needle || p.message == needle
      | _ => false
    here || wireContainsTextKids needle cs

def wireContainsTextKids (needle : String) : List (Wire UI) → Bool
  | [] => false
  | c :: cs => wireContainsText needle c || wireContainsTextKids needle cs
end

mutual
def hasLabeled (label value : String) : Wire UI → Bool
  | w@(.node _ _ _ _ _ cs) =>
    let here := match w with
      | .node .labeled (props := p) .. => p.label == label && p.value == value
      | _ => false
    here || hasLabeledKids label value cs

def hasLabeledKids (label value : String) : List (Wire UI) → Bool
  | [] => false
  | c :: cs => hasLabeled label value c || hasLabeledKids label value cs
end

private def isButtonNamed (label : String) : Wire UI → Bool
  | .node .button (props := p) .. => p.label == label
  | _ => false

private def isInputNamed (target : String) : Wire UI → Bool
  | .node .input (id := i) (props := p) .. => i == some target || p.label == target || p.placeholder == target
  | .node .field (id := i) (props := p) .. => i == some target || p.placeholder == target
  | _ => false

private def isToggleNamed (target : String) : Wire UI → Bool
  | .node .toggle (id := i) (props := p) .. => i == some target || p.label == target
  | _ => false

/-! ## `LN.UI` label-based `JStep` helpers -/

namespace JStep

variable {Model Msg : Type}

/-- Tap a button by its visible label (matching `examples/simple`'s English journeys). -/
def click (label : String) : JStep UI Model Msg :=
  .check s!"click {repr label}" fun h =>
    match findUI? h.wire (isButtonNamed label) with
    | none => .error s!"no button labeled {repr label}"
    | some (places, node) =>
      match node with
      | .node .button (on := on) .. =>
        if !on .onClick then .error s!"button {repr label} is disabled"
        else match h.wire.touch? h.frame places 0 (Codec.alone ()) with
          | some _ => .ok ()
          | none => .error s!"could not touch button {repr label}"
      | _ => .error s!"unexpected node for {repr label}"

/-- Tap a button by its visible label and update `MemHost` state. -/
private def touchButton (app : App UI Model Msg) [DecidableEq Msg]
    (h : MemHost UI Model Msg) (label : String) : Except String (MemHost UI Model Msg) :=
  match findUI? h.wire (isButtonNamed label) with
  | none => .error s!"no button labeled {repr label}"
  | some (places, .node .button (on := on) ..) =>
    if !on .onClick then .error s!"button {repr label} is disabled"
    else h.touch app places 0 (Codec.alone ())
  | some _ => .error s!"unexpected node for {repr label}"

end JStep

/-- UI-aware step extensions that mutate `MemHost` by visible label (in addition to `JStep`). -/
inductive UIStep (Model Msg : Type) where
  | base (s : JStep UI Model Msg)
  | click (label : String)
  | enter (text : String) (target : String)
  | toggle (target : String) (on : Bool)
  | see (text : String)
  | seeNo (text : String)
  | seeLabeled (label value : String)
  | isDisabled (label : String)

/-- A `UI` journey using visible labels and/or structural `JStep`s. -/
structure UIJourney (Model Msg : Type) where
  name : String
  description : String := ""
  env : Env := {}
  fakes : List CapFake := []
  workerEnv : Worker.Env := {}
  steps : List (UIStep Model Msg)

/-! ## Execution -/

private def runJStep {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (h : MemHost σ Model Msg) :
    JStep σ Model Msg → Except String (MemHost σ Model Msg)
  | .note _ => .ok h
  | .tapId target slot body =>
    match findIdPlaces? h.wire target with
    | none => .error s!"no node with id {repr target}"
    | some places => h.touch app places slot body
  | .touch places slot body => h.touch app places slot body
  | .rawEvent e => .ok (h.sendEvent app e)
  | .drainCalls fuel => .ok (h.drainCalls app fuel)
  | .replyCall id res => .ok (h.replyCall app id res)
  | .advance ms => .ok (h.advance app ms)
  | .emitSub cap payload => .ok (h.emitSub app cap payload)
  | .setEnv env => .ok (h.setEnv app env)
  | .expectValid =>
    match h.view.fault? with
    | some p => .error s!"view invalid: {p.message}"
    | none =>
      if Tree.decode h.wire.encode == some h.wire then .ok h
      else .error "wire failed canonical encode/decode roundtrip"
  | .expectRejected why =>
    match h.lastReject, why with
    | some _, none => .ok h
    | some got, some exp =>
      if got == exp then .ok h else .error s!"expected reject {repr exp}, got {repr got}"
    | none, _ => .error "expected rejection, but last step was accepted"
  | .check what pred =>
    match pred h with
    | .ok () => .ok h
    | .error e => .error s!"{what}: {e}"

/-- Execute a generic `Journey` purely on `MemHost`. -/
def Journey.run {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (j : Journey σ Model Msg) :
    JourneyReport × MemHost σ Model Msg :=
  let h0 := MemHost.start app j.env j.fakes j.workerEnv
  let rec go (h : MemHost σ Model Msg) (count : Nat) : List (JStep σ Model Msg) → JourneyReport × MemHost σ Model Msg
    | [] =>
      ({ name := j.name, stepsRun := count, finalFrame := h.frame,
         finalClockMs := h.nowMs, rejectCount := h.rejects.length,
         passed := true, failure := none }, h)
    | s :: rest =>
      match runJStep app h s with
      | .ok h' => go h' (count + 1) rest
      | .error err =>
        ({ name := j.name, stepsRun := count + 1, finalFrame := h.frame,
           finalClockMs := h.nowMs, rejectCount := h.rejects.length,
           passed := false, failure := some s!"step {count + 1}: {err}" }, h)
  go h0 0 j.steps

private def runUIStep {Model Msg : Type} [DecidableEq Msg]
    (app : App UI Model Msg) (h : MemHost UI Model Msg) :
    UIStep Model Msg → Except String (MemHost UI Model Msg)
  | .base s => runJStep app h s
  | .click label => JStep.touchButton app h label
  | .enter text target =>
    match findUI? h.wire (isInputNamed target) with
    | none => .error s!"no input or field named {repr target}"
    | some (places, .node .input ..) => h.touch app places 0 (Codec.alone text)
    | some (places, .node .field ..) => h.touch app places 0 (Codec.alone text)
    | some _ => .error s!"target {repr target} is not editable"
  | .toggle target on =>
    match findUI? h.wire (isToggleNamed target) with
    | none => .error s!"no toggle named {repr target}"
    | some (places, .node .toggle ..) => h.touch app places 0 (Codec.alone on)
    | some _ => .error s!"target {repr target} is not a toggle"
  | .see needle =>
    if wireContainsText needle h.wire then .ok h
    else .error s!"did not see {repr needle}"
  | .seeNo needle =>
    if !wireContainsText needle h.wire then .ok h
    else .error s!"unexpectedly saw {repr needle}"
  | .seeLabeled label value =>
    if hasLabeled label value h.wire then .ok h
    else .error s!"expected {repr label} to be {repr value}"
  | .isDisabled label =>
    match findUI? h.wire (isButtonNamed label) with
    | none => .error s!"no button labeled {repr label}"
    | some (_, .node .button (on := on) ..) =>
      if !on .onClick then .ok h
      else .error s!"expected button {repr label} to be disabled"
    | some _ => .error s!"unexpected node for {repr label}"

/-- Execute a label-driven `UIJourney` purely on `MemHost`. -/
def UIJourney.run {Model Msg : Type} [DecidableEq Msg]
    (app : App UI Model Msg) (j : UIJourney Model Msg) :
    JourneyReport × MemHost UI Model Msg :=
  let h0 := MemHost.start app j.env j.fakes j.workerEnv
  let rec go (h : MemHost UI Model Msg) (count : Nat) : List (UIStep Model Msg) → JourneyReport × MemHost UI Model Msg
    | [] =>
      ({ name := j.name, stepsRun := count, finalFrame := h.frame,
         finalClockMs := h.nowMs, rejectCount := h.rejects.length,
         passed := true, failure := none }, h)
    | s :: rest =>
      match runUIStep app h s with
      | .ok h' => go h' (count + 1) rest
      | .error err =>
        ({ name := j.name, stepsRun := count + 1, finalFrame := h.frame,
           finalClockMs := h.nowMs, rejectCount := h.rejects.length,
           passed := false, failure := some s!"step {count + 1}: {err}" }, h)
  go h0 0 j.steps

/-- Turn a generic `Journey` into an `LN.Test.Case` for `lake exe lntest`. -/
def Journey.toCase {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (id : String) (app : App σ Model Msg) (j : Journey σ Model Msg) : Case where
  id
  kind := .test
  run _ := do
    let (rep, _) := j.run app
    if rep.passed then
      return { status := .passed, message := s!"{rep.stepsRun} steps, frame {rep.finalFrame}, {rep.finalClockMs}ms virtual" }
    else
      return { status := .failed, message := rep.failure.getD "journey failed" }

/-- Turn a `UIJourney` into an `LN.Test.Case` for `lake exe lntest`. -/
def UIJourney.toCase {Model Msg : Type} [DecidableEq Msg]
    (id : String) (app : App UI Model Msg) (j : UIJourney Model Msg) : Case where
  id
  kind := .test
  run _ := do
    let (rep, _) := j.run app
    if rep.passed then
      return { status := .passed, message := s!"{rep.stepsRun} steps, frame {rep.finalFrame}, {rep.finalClockMs}ms virtual" }
    else
      return { status := .failed, message := rep.failure.getD "journey failed" }

end LN.Test
