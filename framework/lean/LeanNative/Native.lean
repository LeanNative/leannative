import Lean.Data.Json
import Std.Sync.Mutex
import Std.Data.HashMap
import LeanNative.CmdCli
import LeanNative.HostRuntime

/-! # TRUSTED SHELL: native mode (the app compiled to C, inside the iOS app)

In native mode an app is ordinary Lean, compiled by Lean's compiler to C and linked into the iOS app
with Lean's runtime. The generic LeanNative shell (an Objective-C/UIKit renderer of the `Wire` tree,
printed by `lake exe leannative-shell`; a C shim, framework/native/c; and a capability host for what only iOS can
do) drives it through five C entry points
exported here, all speaking JSON:

| C function (framework/native/c) | Lean | does |
|---|---|---|
| `leannative_start()` | `start` | the initial view; runs the app's `boot` commands |
| `leannative_event(json)` | `event` | one user event `{"seq","path","event"}`, answered exactly like `Session.step` |
| `leannative_drain()` | `drain` | applies every host answer queued since the last call (`update (app.host h)` each) |
| `leannative_cap_result(json)` | `capResult` | the shell's answer `{"id","result"}` to a capability request |
| `leannative_wait()` | `wait` | blocks a shell thread until something is queued (then the shell drains on its main thread) |

Every reply is `{"seq","view","caps":[{"id","name","args"}]}` (or an error reply of PROTOCOL.md). The
app's commands are run by its own Lean `perform`, which may start tasks (network, timers, files) and
answer later with `post` from any thread, or ask the shell for a capability with `cap`; the answer
returns through the continuation given to `cap`, as a host message. So user events and host answers
reach `update` exactly as in `Session.step`, and the theorems about `CmdApp` apply unchanged. -/

namespace LeanNative.Native
open Lean

/-- What a command's runner may do. -/
structure Effects (Host : Type) where
  /-- Queue a host answer (any thread); the shell applies it on its next `drain`. -/
  post : Host → IO Unit
  /-- Ask the shell for an iOS capability (`name`, `args`); its result comes back as `k result`. -/
  cap : (name : String) → (args : Json) → (k : Json → Host) → IO Unit
  /-- Ask the shell for a capability and get its result as a task (for Lean code that needs the answer
  itself, e.g. a path before opening a file). Do not wait on it from the shell's main thread. -/
  ask : (name : String) → (args : Json) → IO (Task Json)

/-- Project a threaded `Effects` handle to the runtime-agnostic `HostEffects` interface. -/
def Effects.toHostEffects (e : Effects Host) : HostEffects Host :=
  { post := e.post
    cap := e.cap }

/-- An app in native mode: a `CmdApp` plus the Lean code that runs its commands. -/
structure App (Model Msg Cmd Host : Type) extends CmdApp Model Msg Cmd Host where
  /-- Run one command. Called on the shell's main thread: start a task for anything slow. A task that runs
  for the app's life (a timer, a sync loop) takes `IO.asTask (prio := .dedicated)`, a thread of its own: at
  the default priority it holds a worker of Lean's shared task pool for good, and in Lean 4.35 a task queued
  just after it can then wait for ever (native-demo's ticker did that to a journey's socket).

  An exception it throws is that command's alone: the runtime writes it to stderr (the error, never the
  command, which may hold a secret) and goes on, so the commands after it still run and the host answers
  queued behind it are still applied. The model has already taken the message; an app that must hear of a
  failure catches it in `perform` and posts a host answer. -/
  perform : Cmd → Effects Host → IO Unit
  /-- Commands run once, at start. -/
  boot : List Cmd := []
  /-- What the shell's system events mean to the app (`{"scene":"active"|"inactive"|"background"}`,
  `{"captured":bool}` while the screen is recorded or mirrored, `{"bgtask":{"id","kind","tag"}}` when iOS
  launches a background task and `{"bgtaskExpired":{"id","kind","tag"}}` when it expires one): a host message,
  or nothing. -/
  system : Json → Option Host := fun _ => none

/-- Bridge a `Native.App` to the portable `HostApp` interface.
`Effects.ask` requires a threaded promise runtime; under a cooperative host it resolves immediately
to `askUnsupported name` instead of spawning threads or blocking. -/
def App.toHostApp (app : App Model Msg Cmd Host)
    (askUnsupported : String → Json := fun _ => Json.mkObj [("error", Json.str "unsupported-cooperative")]) :
    HostApp Model Msg Cmd Host :=
  { toCmdApp := app.toCmdApp
    perform := fun c e =>
      app.perform c
        { post := e.post
          cap := e.cap
          ask := fun name _ => pure (Task.pure (askUnsupported name)) }
    boot := app.boot
    system := app.system }

abbrev CapRequest := LeanNative.CapRequest

structure Shared (Host : Type) where
  inbox : Array Host := #[]
  caps : Array CapRequest := #[]
  /-- What to do with each pending capability's result (run on the shell's thread, outside the lock). -/
  waiting : Std.HashMap Nat (Json → IO Unit) := {}
  nextCap : Nat := 0

instance : Nonempty (Shared Host) := ⟨{}⟩

/-- The type-erased running app the exported functions call. -/
structure Runtime where
  start : IO String
  event : String → IO String
  system : String → IO String
  drain : IO String
  capResult : String → IO Unit
  wait : IO Unit

instance : Nonempty Runtime := ⟨⟨pure "", fun _ => pure "", fun _ => pure "", pure "", fun _ => pure (), pure ()⟩⟩

initialize registry : IO.Ref (Option Runtime) ← IO.mkRef none

variable {Model Msg Cmd Host : Type}

def capJson (c : CapRequest) : Json :=
  LeanNative.capJson c

/-- Build the running app. `session` is serialized on the shell's main thread; `shared` by everyone. -/
def runtime [ToJson Cmd] (app : App Model Msg Cmd Host) : IO Runtime := do
  let _ : Nonempty (Session Model Msg × Bool) := ⟨(Session.start app.toApp, false)⟩
  let session ← Std.Mutex.new (Session.start app.toApp, false)
  let shared ← Std.Mutex.new ({} : Shared Host)
  let cv ← Std.Condvar.new
  let post (h : Host) : IO Unit := do
    shared.atomically (modify fun s => { s with inbox := s.inbox.push h })
    cv.notifyAll
  let request (name : String) (args : Json) (k : Json → IO Unit) : IO Unit := do
    let id ← shared.atomically (modifyGet fun s =>
      let id := s.nextCap
      (id, { s with waiting := s.waiting.insert id k, nextCap := id + 1 }))
    shared.atomically (modify fun s => { s with caps := s.caps.push ⟨id, name, args⟩ })
    cv.notifyAll
  let effects : Effects Host :=
    { post
      cap := fun name args k => request name args (fun j => post (k j))
      ask := fun name args => do
        let p ← IO.Promise.new
        request name args (fun j => p.resolve j)
        pure (p.result?.map (·.getD (Json.mkObj [("error", Json.str "cancelled")]))) }
  -- a command's failure is its own: it is reported, the step's other commands run, the reply is still the view,
  -- and the answers queued behind it are still applied (an exception here used to end the whole drain)
  let runCmds (cs : List Cmd) : IO Unit := cs.forM fun c => do
    try app.perform c effects
    catch e => try IO.eprintln s!"LeanNative: a command's perform threw: {e}" catch _ => pure ()
  -- the shell receives the capability requests queued so far with every reply
  let takeCaps : IO (Array CapRequest) :=
    shared.atomically (modifyGet fun s => (s.caps, { s with caps := #[] }))
  let reply (r : Reply) : IO String := do
    let caps ← takeCaps
    let base := match r with
      | .view seq w => Json.mkObj [("seq", toJson seq), ("view", w.toJson)]
      | other => other.toJson
    pure (base.setObjVal! "caps" (Json.arr (caps.map capJson))).compress
  let step (i : Input Host) : IO Reply := do
    let (r, cs) ← session.atomically (modifyGet fun (s, started) =>
      let (s', r, cs) := s.step app.toCmdApp i
      ((r, cs), (s', started)))
    runCmds cs
    pure r
  pure
    { start := do
        let (firstBoot, _s) ← session.atomically (modifyGet fun (s, started) =>
          if started then ((false, s), (s, true)) else ((true, s), (s, true)))
        if firstBoot then runCmds app.boot
        let s ← session.atomically (return (← get).1)
        reply (.view s.seq s.lastView.toWire)
      event := fun line => do
        match Json.parse line >>= Request.ofJson? with
        | .error e =>
          let s ← session.atomically (return (← get).1)
          reply (.error s.seq (.badJson e) none)
        | .ok req => reply (← step (.event req))
      system := fun line => do
        match (Json.parse line).toOption.bind app.system with
        | some h => reply (← step (.host h))
        | none =>
          let s ← session.atomically (return (← get).1)
          reply (.view s.seq s.lastView.toWire)
      drain := do
        let hs ← shared.atomically (modifyGet fun s => (s.inbox, { s with inbox := #[] }))
        for h in hs do discard <| step (.host h)
        let s ← session.atomically (return (← get).1)
        reply (.view s.seq s.lastView.toWire)
      capResult := fun line => do
        let .ok j := Json.parse line | return
        let .ok id := j.getObjValAs? Nat "id" | return
        let result := (j.getObjVal? "result").toOption.getD Json.null
        let k? ← shared.atomically (modifyGet fun s => (s.waiting[id]?, { s with waiting := s.waiting.erase id }))
        if let some k := k? then k result
      wait := shared.atomicallyOnce cv (do let s ← get; pure (!s.inbox.isEmpty || !s.caps.isEmpty)) (pure ()) }

/-- Register the app this binary runs. Call it from an `initialize` block in the app's root module. -/
def register [ToJson Cmd] (app : App Model Msg Cmd Host) : IO Unit := do
  registry.set (some (← runtime app))

def withRuntime (k : Runtime → IO String) : IO String := do
  match ← registry.get with
  | some r => k r
  | none => pure "{\"error\":\"no-app\",\"detail\":\"no LeanNative native app was registered\"}"

@[export leannative_lean_start] def exportStart (_ : Unit) : IO String := withRuntime (·.start)
@[export leannative_lean_event] def exportEvent (line : String) : IO String := withRuntime (·.event line)
@[export leannative_lean_system] def exportSystem (line : String) : IO String := withRuntime (·.system line)
@[export leannative_lean_drain] def exportDrain (_ : Unit) : IO String := withRuntime (·.drain)
@[export leannative_lean_cap_result] def exportCapResult (line : String) : IO Unit := do
  if let some r ← registry.get then r.capResult line
@[export leannative_lean_wait] def exportWait (_ : Unit) : IO Unit := do
  if let some r ← registry.get then r.wait

end LeanNative.Native
