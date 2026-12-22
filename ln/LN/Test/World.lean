module

public import LN.Host.Mem
public import LN.Test.Gen
public import LN.UI

/-!
`World` and `explore`: deterministic state-space exploration over any `App` on `MemHost`.

- `advertisedEvents` enumerates every event advertised by a `Wire` (`Tree.advertises e = true`).
- `exploreAll` walks every event a view advertises across reachable states (bounded BFS).
- `explore` runs a deterministic `SplitMix`-seeded walk mixing advertised events, stale replays,
  capability replies, virtual clock advances, subscriptions, and environment changes.

Because everything here is pure and driven by `SplitMix`, a failing seed replays identically
every time.
-/

public section

namespace LN.Test

open LN

/-- Generates candidate wire-encoded payloads for every slot of a schema. -/
abbrev BodyGen (σ : Schema) := (k : σ.Kind) → (p : σ.Props k) → (s : σ.Slot k) → List ByteArray

/-- Candidate payloads for every slot in `LN.UI`, parameterized by sample strings and numbers. -/
@[expose] def uiBodiesWith (strings : List String) (nats : List Nat) : BodyGen UI
  | .button, _, .onClick => [Codec.alone ()]
  | .field, _, .onInput => strings.map Codec.alone
  | .field, _, .onSubmit => [Codec.alone ()]
  | .toggle, _, .onToggle => [Codec.alone false, Codec.alone true]
  | .input, _, .onInput => strings.map Codec.alone
  | .input, _, .onSubmit => [Codec.alone ()]
  | .screen, _, .onBack => [Codec.alone ()]
  | .screen, _, .onRefresh => [Codec.alone ()]
  | .tabs, _, .onSelect => nats.map Codec.alone
  | .sheet, _, .onDismiss => [Codec.alone ()]
  | .picker, _, .onSelect => nats.map Codec.alone
  | .document, _, .onLink => strings.map Codec.alone
  | .disclosure, _, .onToggle => [Codec.alone false, Codec.alone true]
  | .stepper, _, .onChange => nats.map Codec.alone

/-- Default `UI` payload samples used by `explore`. -/
@[expose] def uiBodies : BodyGen UI :=
  uiBodiesWith ["", "a", "Buy milk"] [0, 1, 2]

mutual
def advertisedEventsGo {σ : Schema} [Schema.Data σ] (bg : BodyGen σ)
    (root : Wire σ) (frame : Nat) : Wire σ → List Nat → List Event
  | .node k _ _ p _ cs, revPlaces =>
    let places := revPlaces.reverse
    let own := ((σ.slots k).zipIdx).flatMap fun (s, slotIdx) =>
      (bg k p s).filterMap fun body =>
        match root.touch? frame places slotIdx body with
        | some e => if root.advertises e then some e else none
        | none => none
    own ++ advertisedEventsKids bg root frame cs 0 revPlaces

def advertisedEventsKids {σ : Schema} [Schema.Data σ] (bg : BodyGen σ)
    (root : Wire σ) (frame : Nat) : List (Wire σ) → Nat → List Nat → List Event
  | [], _, _ => []
  | c :: cs, idx, revPlaces =>
    advertisedEventsGo bg root frame c (idx :: revPlaces) ++
      advertisedEventsKids bg root frame cs (idx + 1) revPlaces
end

/-- Collect every event advertised by `w` (`w.advertises e = true`), walking the entire tree. -/
@[expose] def advertisedEvents {σ : Schema} [Schema.Data σ] (bg : BodyGen σ)
    (w : Wire σ) (frame : Nat) : List Event :=
  advertisedEventsGo bg w frame w []

/-- Configuration for exploring an `App` inside a `World`. -/
structure ExploreConfig (σ : Schema) where
  env : Env := {}
  fakes : List CapFake := []
  bodies : BodyGen σ
  /-- Number of steps per seeded `explore` run. -/
  steps : Nat := 80
  /-- Maximum states visited by `exploreAll`. -/
  maxStates : Nat := 40
  /-- Virtual clock step sizes offered during seeded exploration. -/
  clockTicks : List Nat := [100, 1000]
  /-- Optional subscription payloads keyed by `CapId` offered during exploration. -/
  subPayloads : List (CapId × ByteArray) := []
  /-- Environment variants offered during exploration. -/
  envs : List Env := [{ width := 390, dark := false }, { width := 1024, dark := true }]
  /-- Replay remembered earlier events to exercise `Rt.admit`'s stale gate. -/
  includeStale : Bool := true

/-- Description of a failing exploration run, sufficient to replay identically. -/
structure ExploreFailure where
  seed : UInt64
  step : Nat
  action : String
  reason : String
  trace : List String
  deriving @[expose] DecidableEq, Repr

/-- Summary of one `explore` or `exploreAll` run. -/
structure ExploreResult where
  seed : UInt64
  statesVisited : Nat
  stepsRun : Nat
  eventsWalked : Nat
  callsAnswered : Nat
  timersFired : Nat
  failure : Option ExploreFailure
  deriving @[expose] DecidableEq, Repr

/-- Core validity checks enforced on every explored state: view rules, wire roundtrip, and `inv`. -/
@[expose] def checkWorldState {σ : Schema} [Schema.Data σ] {Model Msg : Type}
    (inv : MemHost σ Model Msg → Except String Unit) (h : MemHost σ Model Msg) :
    Except String Unit :=
  match h.view.fault? with
  | some p => .error s!"view invalid: {p.message}"
  | none =>
    if Tree.decode h.wire.encode != some h.wire then
      .error "wire failed canonical encode/decode roundtrip"
    else
      inv h

/-- One step option inside a `World`. -/
private inductive WorldAction where
  | event (label : String) (e : Event)
  | call (id : Nat)
  | advance (ms : Nat)
  | sub (cap : CapId) (payload : ByteArray)
  | env (e : Env)

private def formatAction : WorldAction → String
  | .event lbl e => s!"{lbl}@{e.frame}:{e.kind}.{e.slot}"
  | .call id => s!"call({id})"
  | .advance ms => s!"advance({ms}ms)"
  | .sub cap b => s!"sub({cap.val.toNat},{b.size}B)"
  | .env e => s!"env({e.width.toNat},{e.dark})"

private def askCallId? : Ask → Option Nat
  | .call id _ _ | .withSecret id _ _ _ => some id
  | _ => none

private def stepWorldAction {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (h : MemHost σ Model Msg) (a : WorldAction) :
    MemHost σ Model Msg × Nat × Nat × Nat :=
  match a with
  | .event _ e => (h.sendEvent app e, 1, 0, 0)
  | .call id => (h.dispatchFake app id, 0, 1, 0)
  | .advance ms =>
    let before := h.timers.length
    let h' := h.advance app ms
    let fired := if h'.timers.length < before then before - h'.timers.length else 0
    (h', 0, 0, fired)
  | .sub cap payload => (h.emitSub app cap payload, 0, 0, 0)
  | .env e => (h.setEnv app e, 0, 0, 0)

/-- Systematically walk every event advertised by every reached view (BFS up to `cfg.maxStates`). -/
def exploreAll {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (cfg : ExploreConfig σ)
    (inv : MemHost σ Model Msg → Except String Unit := fun _ => .ok ()) :
    ExploreResult := Id.run do
  let h0 := MemHost.start app cfg.env cfg.fakes
  let keyOf (h : MemHost σ Model Msg) : ByteArray := h.wire.encode
  if let .error why := checkWorldState inv h0 then
    return { seed := 0, statesVisited := 1, stepsRun := 0, eventsWalked := 0,
             callsAnswered := 0, timersFired := 0,
             failure := some { seed := 0, step := 0, action := "start", reason := why, trace := [] } }
  let mut queue : List (MemHost σ Model Msg × List String) := [(h0, [])]
  let mut seen : List ByteArray := [keyOf h0]
  let mut states : Nat := 1
  let mut steps : Nat := 0
  let mut events : Nat := 0
  let mut calls : Nat := 0
  let mut timers : Nat := 0
  for _ in [0:cfg.maxStates] do
    match queue with
    | [] => break
    | (h, tr) :: rest =>
      queue := rest
      let evs := (advertisedEvents cfg.bodies h.wire h.frame).map fun e => WorldAction.event "ev" e
      let cs := h.pendingCalls.filterMap fun a => (askCallId? a).map WorldAction.call
      for a in evs ++ cs do
        let (h', de, dc, dt) := stepWorldAction app h a
        let lbl := formatAction a
        let tr' := tr ++ [lbl]
        steps := steps + 1
        events := events + de
        calls := calls + dc
        timers := timers + dt
        if let .error why := checkWorldState inv h' then
          return { seed := 0, statesVisited := states, stepsRun := steps,
                   eventsWalked := events, callsAnswered := calls, timersFired := timers,
                   failure := some { seed := 0, step := steps, action := lbl, reason := why, trace := tr' } }
        let k := keyOf h'
        if !seen.contains k && states < cfg.maxStates then
          seen := k :: seen
          states := states + 1
          queue := queue ++ [(h', tr')]
  return { seed := 0, statesVisited := states, stepsRun := steps,
           eventsWalked := events, callsAnswered := calls, timersFired := timers, failure := none }

/-- Deterministic `SplitMix`-seeded exploration over advertised events, stale replays, calls,
timers, subscriptions, and environments. Re-running with the same `seed` replays identically. -/
def explore {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (cfg : ExploreConfig σ) (seed : UInt64)
    (inv : MemHost σ Model Msg → Except String Unit := fun _ => .ok ()) :
    ExploreResult :=
  let h0 := MemHost.start app cfg.env cfg.fakes
  match checkWorldState inv h0 with
  | .error why =>
    { seed, statesVisited := 1, stepsRun := 0, eventsWalked := 0,
      callsAnswered := 0, timersFired := 0,
      failure := some { seed, step := 0, action := "start", reason := why, trace := [] } }
  | .ok () =>
    let rec loop (h : MemHost σ Model Msg) (rng : SplitMix) (remembered : List Event)
        (tr : List String) (step ev ca tm : Nat) (left : Nat) : ExploreResult :=
      match left with
      | 0 =>
        { seed, statesVisited := step + 1, stepsRun := step,
          eventsWalked := ev, callsAnswered := ca, timersFired := tm, failure := none }
      | left' + 1 =>
        let adv := advertisedEvents cfg.bodies h.wire h.frame
        let evActs := adv.map fun e => WorldAction.event "ev" e
        let staleActs := if cfg.includeStale then remembered.map fun e => WorldAction.event "stale" e else []
        let callActs := h.pendingCalls.filterMap fun a => (askCallId? a).map WorldAction.call
        let timerActs := if h.timers.isEmpty then [] else cfg.clockTicks.map WorldAction.advance
        let subActs := cfg.subPayloads.filterMap fun (cap, bytes) =>
          if h.subs.any (·.cap == cap) then some (WorldAction.sub cap bytes) else none
        let envActs := cfg.envs.map WorldAction.env
        let pool := evActs ++ staleActs ++ callActs ++ timerActs ++ subActs ++ envActs
        match pool with
        | [] =>
          { seed, statesVisited := step + 1, stepsRun := step,
            eventsWalked := ev, callsAnswered := ca, timersFired := tm, failure := none }
        | first :: rest =>
          let (idxU64, rng') := rng.next
          let choice := (first :: rest).getD (idxU64.toNat % (rest.length + 1)) first
          let (h', de, dc, dt) := stepWorldAction app h choice
          let lbl := formatAction choice
          let tr' := tr ++ [lbl]
          let rem' := match adv with
            | [] => remembered
            | _ => (adv.take 4 ++ remembered).take 16
          match checkWorldState inv h' with
          | .error why =>
            { seed, statesVisited := step + 2, stepsRun := step + 1,
              eventsWalked := ev + de, callsAnswered := ca + dc, timersFired := tm + dt,
              failure := some { seed, step := step + 1, action := lbl, reason := why, trace := tr' } }
          | .ok () =>
            loop h' rng' rem' tr' (step + 1) (ev + de) (ca + dc) (tm + dt) left'
    loop h0 ⟨seed⟩ [] [] 0 0 0 0 cfg.steps

/-- Run `explore` across `count` seeds derived deterministically from `baseSeed`. -/
def exploreMany {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (cfg : ExploreConfig σ) (baseSeed : UInt64) (count : Nat)
    (inv : MemHost σ Model Msg → Except String Unit := fun _ => .ok ()) :
    Option ExploreFailure :=
  let rec go (rng : SplitMix) : Nat → Option ExploreFailure
    | 0 => none
    | n + 1 =>
      let (s, rng') := rng.next
      match (explore app cfg s inv).failure with
      | some f => some f
      | none => go rng' n
  go ⟨baseSeed⟩ count

end LN.Test
