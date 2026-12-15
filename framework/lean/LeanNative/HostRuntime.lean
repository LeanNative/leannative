import Lean.Data.Json
import Std.Data.HashMap
import LeanNative.CmdCli

/-! # LeanNative.HostRuntime: runtime-agnostic HostApp and single-threaded CooperativeRuntime

Defines the portable effect boundary between a LeanNative `CmdApp` (Layer 1) and any host
shell (Layer 3): threaded UIKit/macOS (`LeanNative.Native`), bare-metal Silo EL1 Unikernel
poll loops, or deterministic host test harnesses.

`CooperativeRuntime` uses ONLY `IO.Ref` — zero `Std.Mutex`, zero `Std.Condvar`, and zero
`IO.asTask` — so it runs identically without OS threads while preserving `Native.runtime`'s
JSON wire contract and `perform` exception isolation. -/

namespace LeanNative
open Lean

/-- A capability request emitted by an app to its host shell. -/
structure CapRequest where
  id : Nat
  name : String
  args : Json
  deriving Inhabited

def capJson (c : CapRequest) : Json :=
  Json.mkObj [("id", toJson c.id), ("name", Json.str c.name), ("args", c.args)]

/-- Target-agnostic effect handle passed to `HostApp.perform`. -/
structure HostEffects (Host : Type) where
  /-- Queue a host answer; applied by the runtime's next `drain` or `stepOnce`. -/
  post : Host → IO Unit
  /-- Request a host capability (`name`, `args`); its answer returns via `k result`. -/
  cap : (name : String) → (args : Json) → (k : Json → Host) → IO Unit
  /-- Drain capability requests queued since the last poll (for cooperative poll loops). -/
  pollCaps : IO (Array CapRequest) := pure #[]

/-- A portable LeanNative application wired to a `HostEffects` command runner. -/
structure HostApp (Model Msg Cmd Host : Type) extends CmdApp Model Msg Cmd Host where
  /-- Run one command. Exceptions thrown here are isolated to that command: sibling commands
  and queued host answers continue running. -/
  perform : Cmd → HostEffects Host → IO Unit
  /-- Commands executed once, on the first `start`. -/
  boot : List Cmd := []
  /-- Interpret a host system event JSON into an optional `Host` message. -/
  system : Json → Option Host := fun _ => none

private structure CooperativeState (Host : Type) where
  inbox : Array Host := #[]
  /-- Outgoing capability requests not yet delivered by `reply` or `pollCaps`. -/
  caps : Array CapRequest := #[]
  /-- In-flight capability requests awaiting `capResult`, in request order. -/
  inFlight : Array CapRequest := #[]
  /-- Continuations keyed by capability request `id`. -/
  waiting : Std.HashMap Nat (Json → IO Unit) := {}
  nextCap : Nat := 0

/-- Single-threaded, `IO.Ref`-only runtime usable on bare-metal EL1 poll loops and deterministic tests. -/
structure CooperativeRuntime where
  start : IO String
  event : String → IO String
  system : String → IO String
  drain : IO String
  capResult : String → IO Unit
  /-- In-flight capability requests that have not yet received a `capResult`. -/
  pendingCaps : IO (Array CapRequest)
  /-- Pop and apply at most one queued host answer; returns `true` if a step ran. -/
  stepOnce : IO Bool

instance : Nonempty CooperativeRuntime :=
  ⟨⟨pure "", fun _ => pure "", fun _ => pure "", pure "", fun _ => pure (), pure #[], pure false⟩⟩

variable {Model Msg Cmd Host : Type}

/-- Build a single-threaded `CooperativeRuntime` backed purely by `IO.Ref`. -/
def cooperativeRuntime (app : HostApp Model Msg Cmd Host) : IO CooperativeRuntime := do
  let sessionRef ← IO.mkRef (Session.start app.toApp, false)
  let stateRef ← IO.mkRef ({} : CooperativeState Host)
  let post (h : Host) : IO Unit :=
    stateRef.modify fun s => { s with inbox := s.inbox.push h }
  let request (name : String) (args : Json) (k : Json → IO Unit) : IO Unit := do
    stateRef.modify fun s =>
      let id := s.nextCap
      let req : CapRequest := ⟨id, name, args⟩
      { s with
        caps := s.caps.push req
        inFlight := s.inFlight.push req
        waiting := s.waiting.insert id k
        nextCap := id + 1 }
  let pollCaps : IO (Array CapRequest) :=
    stateRef.modifyGet fun s => (s.caps, { s with caps := #[] })
  let effects : HostEffects Host :=
    { post
      cap := fun name args k => request name args (fun j => post (k j))
      pollCaps }
  -- A command's failure is isolated: stderr gets the error (never the command), siblings still run.
  let runCmds (cs : List Cmd) : IO Unit := cs.forM fun c => do
    try app.perform c effects
    catch e => try IO.eprintln s!"LeanNative: a command's perform threw: {e}" catch _ => pure ()
  let reply (r : Reply) : IO String := do
    let caps ← pollCaps
    let base := match r with
      | .view seq w => Json.mkObj [("seq", toJson seq), ("view", w.toJson)]
      | other => other.toJson
    pure (base.setObjVal! "caps" (Json.arr (caps.map capJson))).compress
  let step (i : Input Host) : IO Reply := do
    let (r, cs) ← sessionRef.modifyGet fun (s, started) =>
      let (s', r, cs) := s.step app.toCmdApp i
      ((r, cs), (s', started))
    runCmds cs
    pure r
  let stepOnce : IO Bool := do
    let next? ← stateRef.modifyGet fun s =>
      if h : 0 < s.inbox.size then
        (some s.inbox[0], { s with inbox := s.inbox.extract 1 s.inbox.size })
      else
        (none, s)
    match next? with
    | none => pure false
    | some h =>
      discard <| step (.host h)
      pure true
  pure
    { start := do
        let firstBoot ← sessionRef.modifyGet fun (s, started) =>
          if started then (false, (s, true)) else (true, (s, true))
        if firstBoot then runCmds app.boot
        let (s, _) ← sessionRef.get
        reply (.view s.seq s.lastView.toWire)
      event := fun line => do
        match Json.parse line >>= Request.ofJson? with
        | .error e =>
          let (s, _) ← sessionRef.get
          reply (.error s.seq (.badJson e) none)
        | .ok req => reply (← step (.event req))
      system := fun line => do
        match (Json.parse line).toOption.bind app.system with
        | some h => reply (← step (.host h))
        | none =>
          let (s, _) ← sessionRef.get
          reply (.view s.seq s.lastView.toWire)
      drain := do
        let hs ← stateRef.modifyGet fun s => (s.inbox, { s with inbox := #[] })
        for h in hs do discard <| step (.host h)
        let (s, _) ← sessionRef.get
        reply (.view s.seq s.lastView.toWire)
      capResult := fun line => do
        let .ok j := Json.parse line | return
        let .ok id := j.getObjValAs? Nat "id" | return
        let result := (j.getObjVal? "result").toOption.getD Json.null
        let k? ← stateRef.modifyGet fun s =>
          (s.waiting[id]?,
           { s with
             waiting := s.waiting.erase id
             inFlight := s.inFlight.filter (·.id != id) })
        if let some k := k? then k result
      pendingCaps := do
        return (← stateRef.get).inFlight
      stepOnce }

end LeanNative
