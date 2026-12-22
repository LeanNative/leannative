module

public import LN.Core.Rt
public import LN.Core.Worker

/-!
`MemHost`: a pure, deterministic in-memory host that runs any `App` with capability fakes,
a virtual millisecond clock, and an optional `Worker.Env`.

Every input processed by `MemHost` is recorded in `trace` so failures can be inspected and replayed
identically.
-/

public section

namespace LN

/-- A timer queued on `MemHost`'s virtual clock. -/
structure MemTimer where
  id : Nat
  fireAt : Nat
  deriving @[expose] DecidableEq, Repr

/-- An active subscription tracked by `MemHost`. -/
structure MemSub where
  id : Nat
  cap : CapId
  req : ByteArray
  deriving @[expose] DecidableEq

/-- In-memory host state driving any `App σ Model Msg`. -/
structure MemHost (σ : Schema) (Model Msg : Type) where
  rt : RtState σ Model Msg
  /-- Virtual clock in milliseconds. -/
  nowMs : Nat := 0
  /-- Outstanding `.call` and `.withSecret` requests emitted by `Rt`. -/
  pendingCalls : List Ask := []
  /-- Outstanding timers waiting on `nowMs`. -/
  timers : List MemTimer := []
  /-- Active subscriptions emitted by `Rt`. -/
  subs : List MemSub := []
  /-- All `(frame, wire)` outputs presented by `Rt`, oldest first. -/
  presents : List (Nat × Wire σ) := []
  /-- All refusals emitted by `Rt`, oldest first. -/
  rejects : List (Reject × Nat × Wire σ) := []
  /-- Refusals emitted by the immediately preceding step (cleared on next step). -/
  lastReject : Option Reject := none
  /-- Fire-and-forget `.send` outputs emitted by `Rt`, oldest first. -/
  sent : List (CapId × ByteArray) := []
  /-- Exact sequence of `Input`s fed to `Rt.step` after `start`, oldest first. -/
  trace : List Input := []
  /-- Registered capability fakes used when answering `.call` asks. -/
  fakes : List CapFake := []
  /-- Handler for `.withSecret` asks. -/
  secretFake : SecretRef → SecretOpId → ByteArray → Result := fun _ _ _ => .error CapError.missing
  /-- Pure worker environment for off-main-loop file and stream tasks. -/
  workerEnv : Worker.Env := {}

namespace MemHost

variable {σ : Schema} [Schema.Data σ] {Model Msg : Type}

def askId? : Ask → Option Nat
  | .call id _ _ | .withSecret id _ _ _ | .timer id _ | .listen id _ _ => some id
  | _ => none

/-- Fold `Out` emissions from `Rt.start` / `Rt.step` into host queues and logs. -/
@[expose] def absorb (h : MemHost σ Model Msg) (outs : Array (Out σ)) : MemHost σ Model Msg :=
  outs.foldl (init := { h with lastReject := none }) fun st o =>
    match o with
    | .ask a =>
      match a with
      | .call .. | .withSecret .. => { st with pendingCalls := st.pendingCalls ++ [a] }
      | .send cap req => { st with sent := st.sent ++ [(cap, req)] }
      | .timer id ms => { st with timers := st.timers ++ [⟨id, st.nowMs + ms.toNat⟩] }
      | .listen id cap req => { st with subs := st.subs ++ [⟨id, cap, req⟩] }
      | .stop id =>
        { st with
          pendingCalls := st.pendingCalls.filter fun p => askId? p != some id
          timers := st.timers.filter (·.id != id)
          subs := st.subs.filter (·.id != id) }
    | .present f w => { st with presents := st.presents ++ [(f, w)] }
    | .reject why f w =>
      { st with
        rejects := st.rejects ++ [(why, f, w)]
        lastReject := some why }

/-- Boot an `App` on a fresh `MemHost` with optional capability fakes and worker state. -/
@[expose] def start (app : App σ Model Msg) (env : Env := {})
    (fakes : List CapFake := []) (workerEnv : Worker.Env := {}) : MemHost σ Model Msg :=
  let (s0, outs0) := Rt.start app env
  let h0 : MemHost σ Model Msg := {
    rt := s0
    fakes
    workerEnv
  }
  h0.absorb outs0

/-- Feed one `Input` into `Rt.step`, record it in `trace`, and absorb outputs. -/
@[expose] def feed [DecidableEq Msg] (app : App σ Model Msg) (h : MemHost σ Model Msg) (i : Input) :
    MemHost σ Model Msg :=
  let (rt', outs) := Rt.step app h.rt i
  ({ h with rt := rt', trace := h.trace ++ [i] }).absorb outs

/-- Return the current `Wire` shown by the host. -/
@[expose] def wire (h : MemHost σ Model Msg) : Wire σ := h.rt.wire

/-- Return the current frame number. -/
@[expose] def frame (h : MemHost σ Model Msg) : Nat := h.rt.frame

/-- Return the current app `Model`. -/
@[expose] def model (h : MemHost σ Model Msg) : Model := h.rt.model

/-- Return the current app `View`. -/
@[expose] def view (h : MemHost σ Model Msg) : View σ Msg := h.rt.view

/-- Feed a raw `Event` directly to the runtime. -/
@[expose] def sendEvent [DecidableEq Msg] (app : App σ Model Msg) (h : MemHost σ Model Msg) (e : Event) :
    MemHost σ Model Msg :=
  h.feed app (.event e)

/-- Touch the current wire at `places` and feed the resulting event. -/
@[expose] def touch [DecidableEq Msg] (app : App σ Model Msg) (h : MemHost σ Model Msg)
    (places : List Nat) (slot : Nat := 0) (body : ByteArray := .empty) :
    Except String (MemHost σ Model Msg) :=
  match h.rt.wire.touch? h.rt.frame places slot body with
  | some e => .ok (h.sendEvent app e)
  | none => .error s!"touch failed at places {places}"

/-- Reply to a pending call or `withSecret` request with an explicit `Result`. -/
@[expose] def replyCall [DecidableEq Msg] (app : App σ Model Msg) (h : MemHost σ Model Msg)
    (callId : Nat) (res : Result) : MemHost σ Model Msg :=
  let h' := { h with pendingCalls := h.pendingCalls.filter fun p => askId? p != some callId }
  h'.feed app (.signal callId (.reply res))

/-- Resolve one pending call (by id) using the host's registered fakes. -/
@[expose] def dispatchFake [DecidableEq Msg] (app : App σ Model Msg) (h : MemHost σ Model Msg)
    (callId : Nat) : MemHost σ Model Msg :=
  match h.pendingCalls.find? fun p => askId? p == some callId with
  | none => h
  | some (.call _ cap req) =>
    let res := match h.fakes.lookup cap with
      | some f => f req
      | none => .error CapError.missing
    h.replyCall app callId res
  | some (.withSecret _ ref op args) =>
    h.replyCall app callId (h.secretFake ref op args)
  | some _ => h

/-- Drain all pending calls using registered fakes, bounded by `fuel`. -/
@[expose] def drainCalls [DecidableEq Msg] (app : App σ Model Msg) (h : MemHost σ Model Msg)
    (fuel : Nat := 64) : MemHost σ Model Msg :=
  match fuel with
  | 0 => h
  | fuel' + 1 =>
    match h.pendingCalls with
    | [] => h
    | a :: _ =>
      match askId? a with
      | some id => drainCalls app (h.dispatchFake app id) fuel'
      | none => drainCalls app { h with pendingCalls := h.pendingCalls.tail } fuel'

/-- Find the earliest due timer (`fireAt ≤ target`), breaking ties by lowest timer id. -/
def earliestDue? (timers : List MemTimer) (target : Nat) : Option MemTimer :=
  timers.foldl (init := none) fun best t =>
    if t.fireAt ≤ target then
      match best with
      | none => some t
      | some b =>
        if t.fireAt < b.fireAt || (t.fireAt == b.fireAt && t.id < b.id) then some t else some b
    else best

/-- Advance the virtual clock by `ms` milliseconds, firing due timers in chronological order. -/
@[expose] def advance [DecidableEq Msg] (app : App σ Model Msg) (h : MemHost σ Model Msg)
    (ms : Nat) (fuel : Nat := 256) : MemHost σ Model Msg :=
  let target := h.nowMs + ms
  let rec loop (st : MemHost σ Model Msg) : Nat → MemHost σ Model Msg
    | 0 => { st with nowMs := target }
    | fuel' + 1 =>
      match earliestDue? st.timers target with
      | none => { st with nowMs := target }
      | some t =>
        let st1 := { st with nowMs := t.fireAt, timers := st.timers.filter (·.id != t.id) }
        loop (st1.feed app (.signal t.id .tick)) fuel'
  loop h fuel

/-- Deliver `payload` to every active subscription matching `cap`. -/
@[expose] def emitSub [DecidableEq Msg] (app : App σ Model Msg) (h : MemHost σ Model Msg)
    (cap : CapId) (payload : ByteArray) : MemHost σ Model Msg :=
  let matching := h.subs.filter (·.cap == cap)
  matching.foldl (init := h) fun st s => st.feed app (.sub s.id payload)

/-- Change the host `Env` (viewport width, dark mode). -/
@[expose] def setEnv [DecidableEq Msg] (app : App σ Model Msg) (h : MemHost σ Model Msg) (env : Env) :
    MemHost σ Model Msg :=
  h.feed app (.env env)

/-- Run a pure Lean-side `Worker` against `h.workerEnv`, syncing virtual clock time. -/
@[expose] def runWorker {α : Type} (h : MemHost σ Model Msg) (w : Worker α) (fuel : Nat := 1024) :
    Except CapError α × MemHost σ Model Msg :=
  let we0 := { h.workerEnv with clockMs := h.nowMs, fakes := h.workerEnv.fakes ++ h.fakes }
  let (res, we1) := Worker.run we0 fuel w
  (res, { h with nowMs := we1.clockMs, workerEnv := { we1 with fakes := h.workerEnv.fakes } })

/-- Replay a recorded input trace on a fresh host with the same initial `Env` and fakes. -/
@[expose] def replay [DecidableEq Msg] (app : App σ Model Msg) (env : Env)
    (fakes : List CapFake) (inputs : List Input) : MemHost σ Model Msg :=
  inputs.foldl (init := start app env fakes) fun h i => h.feed app i

end MemHost

end LN
