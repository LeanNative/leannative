import LeanNative.HostRuntime

/-! # LeanNative.HostRuntime: single-threaded IO.Ref-only CooperativeRuntime tests

Verifies `CooperativeRuntime` boot isolation, `stepOnce` FIFO ordering, `drain`, `event`,
`system`, malformed JSON handling, `cap`/`pendingCaps`/`capResult` continuation dispatch,
and `HostEffects.pollCaps`. -/

namespace LeanNativeTest.HostRuntime
open LeanNative Lean

structure Model where
  applied : List Nat := []
  taps : Nat := 0

inductive Host where
  | answer (n : Nat)

inductive Msg where
  | host (h : Host)
  | tap

inductive Cmd where
  | keep
  | boom (why : String)
  | note (n : Nat)
  | reqCap (name : String)

def update : Msg → Model → Model
  | .host (.answer n), m => { m with applied := m.applied ++ [n] }
  | .tap, m => { m with taps := m.taps + 1 }

def cmds : Msg → Model → List Cmd
  | .host (.answer n), _ => if n % 2 == 1 then [.boom s!"answer {n}", .note n] else [.note n]
  | .tap, _ => [.boom "tap", .note 100]

def view (m : Model) : Html Msg :=
  .col [.text s!"applied {m.applied} taps {m.taps}" .body, .button "Tap" .plain (some .tap)]

initialize failures : IO.Ref Nat ← IO.mkRef 0

def check (name : String) (ok : Bool) (why : String := "") : IO Unit := do
  if ok then IO.println s!"ok   {name}"
  else IO.println s!"FAIL {name}{if why.isEmpty then "" else s!": {why}"}"; failures.modify (· + 1)

def has (haystack needle : String) : Bool := (haystack.splitOn needle).length > 1

def seqOf (reply : String) : Option Nat :=
  (Json.parse reply).toOption.bind fun j => (j.getObjValAs? Nat "seq").toOption

def answered (act : IO String) : IO String := do
  try act catch e => pure s!"threw: {e}"

def run : IO Unit := do
  let fx ← IO.mkRef (none : Option (HostEffects Host))
  let noted ← IO.mkRef (#[] : Array Nat)
  let app : HostApp Model Msg Cmd Host :=
    { init := {}, update, view, cmds, host := Msg.host
      perform := fun c e => match c with
        | .keep => fx.set (some e)
        | .boom why => throw (IO.userError why)
        | .note n => noted.modify (·.push n)
        | .reqCap name => e.cap name Json.null (fun j => .answer (if j.isNull then 99 else 42))
      boot := [.boom "boot", .keep]
      system := fun _ => some (.answer 7) }
  let rt ← cooperativeRuntime app
  let started ← answered rt.start
  check "coop: start answers view despite boot throw" (has started "applied [] taps 0")
  let some e ← fx.get | check "coop: sibling boot cmd after throw ran" false
  check "coop: sibling boot cmd after throw ran" true
  -- Repeated start does not re-run boot
  let boots ← IO.mkRef 0
  let bootRt ← cooperativeRuntime
    { init := {}, update, view, cmds, host := Msg.host
      perform := fun _ _ => boots.modify (· + 1)
      boot := [.keep] }
  discard <| bootRt.start
  discard <| bootRt.start
  check "coop: repeated start does not re-run boot" ((← boots.get) == 1)
  -- stepOnce processes FIFO one host answer at a time
  e.post (.answer 1)
  e.post (.answer 2)
  let stepped1 ← rt.stepOnce
  check "coop: stepOnce returns true when inbox non-empty" stepped1
  check "coop: stepOnce applied only first queued answer" ((← noted.get) == #[1])
  let drained ← answered rt.drain
  check "coop: drain applies remaining queued answer" (has drained "applied [1, 2] taps 0" && seqOf drained == some 2)
  let steppedEmpty ← rt.stepOnce
  check "coop: stepOnce returns false when inbox empty" (!steppedEmpty)
  -- Event and system event isolate perform exceptions
  let tapped ← answered (rt.event "{\"seq\":2,\"path\":[1],\"event\":{\"k\":\"click\"}}")
  check "coop: event isolates perform exception" (has tapped "applied [1, 2] taps 1")
  let badEv ← answered (rt.event "not-json")
  check "coop: malformed event JSON returns bad-json error" (has badEv "\"error\"")
  let sys ← answered (rt.system "{}")
  check "coop: system isolates perform exception" (has sys "applied [1, 2, 7] taps 1")
  check "coop: sibling commands ran after event & system throws" ((← noted.get) == #[1, 2, 100, 7])
  -- Queued answer behind a failing answer still runs
  e.post (.answer 6)
  e.post (.answer 9)
  e.post (.answer 8)
  let drained2 ← answered rt.drain
  check "coop: drain applies answers behind failure" (has drained2 "applied [1, 2, 7, 6, 9, 8] taps 1")
  -- Cap request -> pendingCaps -> malformed ignored -> valid capResult -> drain
  let capRt ← cooperativeRuntime
    { init := {}, update, view, cmds, host := Msg.host
      perform := fun _ eff => eff.cap "device" Json.null (fun j => .answer (if j.isNull then 99 else 42))
      boot := [.reqCap "device"] }
  let capStart ← capRt.start
  let pending1 ← capRt.pendingCaps
  check "coop: start reply carries cap request and pendingCaps tracks it"
    (has capStart "\"name\":\"device\"" && pending1.size == 1 && pending1[0]!.id == 0)
  capRt.capResult "not-json"
  capRt.capResult "{\"result\":\"oops\"}"
  let stillPending ← capRt.pendingCaps
  let afterBad ← capRt.drain
  check "coop: malformed capResult does not corrupt cap #0"
    (stillPending.size == 1 && !has afterBad "99")
  capRt.capResult "{\"id\":0,\"result\":{\"ok\":true}}"
  let pendingAfter ← capRt.pendingCaps
  let afterGood ← capRt.drain
  check "coop: valid capResult clears pendingCaps and wakes continuation"
    (pendingAfter.isEmpty && has afterGood "42")
  -- HostEffects.pollCaps drains outgoing queue
  let pollRtFx ← IO.mkRef (none : Option (HostEffects Host))
  let pollRt ← cooperativeRuntime
    { init := {}, update, view, cmds, host := Msg.host
      perform := fun _ eff => do
        pollRtFx.set (some eff)
        eff.cap "timezone" Json.null (fun _ => .answer 5)
      boot := [.keep] }
  let _ ← pollRt.start
  if let some pe ← pollRtFx.get then
    pe.cap "device" Json.null (fun _ => .answer 6)
    let polled ← pe.pollCaps
    check "coop: HostEffects.pollCaps drains queued cap requests"
      (polled.size == 1 && polled[0]!.name == "device")
  else
    check "coop: HostEffects.pollCaps drains queued cap requests" false

end LeanNativeTest.HostRuntime

def main : IO UInt32 := do
  LeanNativeTest.HostRuntime.run
  let n ← LeanNativeTest.HostRuntime.failures.get
  IO.println (if n == 0 then "host-runtime: all passed" else s!"host-runtime: {n} failed")
  return if n == 0 then 0 else 1
