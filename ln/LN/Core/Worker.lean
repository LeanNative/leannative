module
prelude

public import LN.Core.Cap
meta import Init

/-!
Pure structured worker monad for Lean-side capability work (files, chunked streaming, delays,
and capability calls) meant to run off the main UI loop.

`LN.Core.Worker` stays free of `IO`, `Task`, `Float`, and `Lean.Json`. A native host interprets
`WorkerOp` on a background thread, while `MemHost` interprets it deterministically via `Worker.run`.
-/

public section

namespace LN

/-- Operations a Lean-side capability worker can request off the main UI loop. -/
inductive WorkerOp where
  | readFile (path : String)
  | writeFile (path : String) (bytes : ByteArray)
  | openStream (topic : String)
  | closeStream (handle : Nat)
  | readChunk (handle : Nat) (maxBytes : Nat)
  | emit (chunk : ByteArray)
  | callCap (cap : CapId) (req : ByteArray)
  | sleep (ms : UInt32)
  deriving @[expose] DecidableEq

/-- Response type returned to a worker for each `WorkerOp`. -/
@[expose] def WorkerOp.Ans : WorkerOp → Type
  | .readFile _ => Result
  | .writeFile _ _ => Except CapError Unit
  | .openStream _ => Except CapError Nat
  | .closeStream _ => Except CapError Unit
  | .readChunk _ _ => Except CapError (Option ByteArray)
  | .emit _ => Unit
  | .callCap _ _ => Result
  | .sleep _ => Unit

/-- Free-monad description of off-main-loop capability work with typed failure (`CapError`). -/
inductive Worker (α : Type) where
  | pure (a : α)
  | fail (e : CapError)
  | step (op : WorkerOp) (k : op.Ans → Worker α)

namespace Worker

@[expose] def map {α β : Type} (f : α → β) : Worker α → Worker β
  | .pure a => .pure (f a)
  | .fail e => .fail e
  | .step op k => .step op fun ans => map f (k ans)

@[expose] def bind {α β : Type} : Worker α → (α → Worker β) → Worker β
  | .pure a, f => f a
  | .fail e, _ => .fail e
  | .step op k, f => .step op fun ans => bind (k ans) f

instance : Monad Worker where
  pure := Worker.pure
  map := Worker.map
  bind := Worker.bind

theorem pure_bind {α β : Type} (a : α) (f : α → Worker β) : bind (.pure a) f = f a := rfl

theorem bind_pure {α : Type} : ∀ (m : Worker α), bind m .pure = m
  | .pure _ => rfl
  | .fail _ => rfl
  | .step op k => by simp only [bind]; congr 1; funext ans; exact bind_pure (k ans)

theorem bind_assoc {α β γ : Type} : ∀ (m : Worker α) (f : α → Worker β) (g : β → Worker γ),
    bind (bind m f) g = bind m (fun a => bind (f a) g)
  | .pure _, _, _ => rfl
  | .fail _, _, _ => rfl
  | .step op k, f, g => by simp only [bind]; congr 1; funext ans; exact bind_assoc (k ans) f g

/-- Run `cleanup` after `body` whether `body` finishes with `.pure` or `.fail`. -/
@[expose] def ensure {α : Type} (body : Worker α) (cleanup : Worker Unit) : Worker α :=
  match body with
  | .pure a => bind cleanup fun _ => .pure a
  | .fail e => bind cleanup fun _ => .fail e
  | .step op k => .step op fun ans => ensure (k ans) cleanup

/-- Lift an `Except CapError α` into `Worker α`. -/
@[expose] def ofExcept {α : Type} : Except CapError α → Worker α
  | .ok a => .pure a
  | .error e => .fail e

/-! ### Primitive worker actions -/

@[expose] def readFile (path : String) : Worker ByteArray :=
  .step (.readFile path) ofExcept

@[expose] def writeFile (path : String) (bytes : ByteArray) : Worker Unit :=
  .step (.writeFile path bytes) ofExcept

@[expose] def openStream (topic : String) : Worker Nat :=
  .step (.openStream topic) ofExcept

@[expose] def closeStream (handle : Nat) : Worker Unit :=
  .step (.closeStream handle) ofExcept

@[expose] def readChunk (handle : Nat) (maxBytes : Nat) : Worker (Option ByteArray) :=
  .step (.readChunk handle maxBytes) ofExcept

@[expose] def emit (chunk : ByteArray) : Worker Unit :=
  .step (.emit chunk) fun _ => .pure ()

@[expose] def callCapRaw (cap : CapId) (req : ByteArray) : Worker ByteArray :=
  .step (.callCap cap req) ofExcept

@[expose] def callCap {Req Resp : Type} (c : Cap Req Resp) (req : Req) : Worker Resp :=
  bind (callCapRaw c.id (c.encodeReq req)) fun bytes =>
    match c.decodeResp bytes with
    | some resp => .pure resp
    | none => .fail CapError.decode

@[expose] def sleep (ms : UInt32) : Worker Unit :=
  .step (.sleep ms) fun _ => .pure ()

/-- Structured stream scope: always closes `handle` on both success and failure. -/
@[expose] def withStream {α : Type} (topic : String) (body : Nat → Worker α) : Worker α :=
  bind (openStream topic) fun h =>
    ensure (body h) (closeStream h)

/-- Read up to `maxChunks` chunks from `handle`, emitting each chunk, and return how many were emitted. -/
@[expose] def streamAll (handle : Nat) (maxBytes : Nat) : Nat → Worker Nat
  | 0 => .pure 0
  | maxChunks + 1 =>
    bind (readChunk handle maxBytes) fun
      | none => .pure 0
      | some chunk =>
        bind (emit chunk) fun _ =>
          map (· + 1) (streamAll handle maxBytes maxChunks)

def sliceChunks (bytes : ByteArray) (chunkSize : Nat) : List ByteArray :=
  let step := if chunkSize == 0 then 1 else chunkSize
  let rec go (idx fuel : Nat) (acc : List ByteArray) : List ByteArray :=
    match fuel with
    | 0 => acc.reverse
    | fuel' + 1 =>
      if idx ≥ bytes.size then acc.reverse
      else
        let stop := min bytes.size (idx + step)
        go stop fuel' (bytes.extract idx stop :: acc)
  go 0 (bytes.size + 1) []

/-- Read a file and emit it in fixed-size chunks. -/
@[expose] def streamFile (path : String) (chunkSize : Nat) : Worker Nat :=
  bind (readFile path) fun bytes =>
    let chunks := sliceChunks bytes chunkSize
    let rec emitList : List ByteArray → Worker Nat
      | [] => .pure 0
      | c :: cs => bind (emit c) fun _ => map (· + 1) (emitList cs)
    emitList chunks

/-! ### Pure deterministic interpreter (used by `MemHost` and tests) -/

/-- State of the pure worker environment (in-memory files, streams, fakes, virtual clock). -/
structure Env where
  files : List (String × ByteArray) := []
  /-- Topics available to `openStream`, mapping topic name to queued chunks. -/
  topics : List (String × List ByteArray) := []
  /-- Currently open streams by handle id. -/
  openStreams : List (Nat × List ByteArray) := []
  nextHandle : Nat := 0
  /-- Handles closed via `closeStream`, oldest first. -/
  closedHandles : List Nat := []
  /-- Chunks emitted via `emit`, oldest first. -/
  emitted : List ByteArray := []
  /-- Virtual clock timestamp in milliseconds. -/
  clockMs : Nat := 0
  /-- Registered capability fakes. -/
  fakes : List CapFake := []

def Env.setFile (e : Env) (path : String) (bytes : ByteArray) : Env :=
  { e with files := (path, bytes) :: e.files.filter (·.1 != path) }

def Env.setStream (e : Env) (handle : Nat) (chunks : List ByteArray) : Env :=
  { e with openStreams := (handle, chunks) :: e.openStreams.filter (·.1 != handle) }

def execOp (e : Env) (op : WorkerOp) : op.Ans × Env :=
  match op with
  | .readFile path =>
    match e.files.lookup path with
    | some b => (.ok b, e)
    | none => (.error CapError.notFound, e)
  | .writeFile path bytes =>
    (.ok (), e.setFile path bytes)
  | .openStream topic =>
    let chunks := (e.topics.lookup topic).getD []
    let h := e.nextHandle
    (.ok h, { e with nextHandle := h + 1, openStreams := (h, chunks) :: e.openStreams })
  | .closeStream handle =>
    if (e.openStreams.lookup handle).isSome then
      (.ok (), { e with
        openStreams := e.openStreams.filter (·.1 != handle)
        closedHandles := e.closedHandles ++ [handle] })
    else
      (.error CapError.notFound, e)
  | .readChunk handle maxBytes =>
    match e.openStreams.lookup handle with
    | none => (.error CapError.notFound, e)
    | some [] => (.ok none, e)
    | some (c :: rest) =>
      let cap := if maxBytes == 0 then c.size else maxBytes
      if c.size ≤ cap then
        (.ok (some c), e.setStream handle rest)
      else
        (.ok (some (c.extract 0 cap)), e.setStream handle (c.extract cap c.size :: rest))
  | .emit chunk =>
    ((), { e with emitted := e.emitted ++ [chunk] })
  | .callCap cap req =>
    match e.fakes.lookup cap with
    | some f => (f req, e)
    | none => (.error CapError.missing, e)
  | .sleep ms =>
    ((), { e with clockMs := e.clockMs + ms.toNat })

/-- Execute a `Worker` deterministically against `Env`, bounded by `fuel` steps. -/
@[expose] def run {α : Type} (env : Env) : Nat → Worker α → Except CapError α × Env
  | _, .pure a => (.ok a, env)
  | _, .fail e => (.error e, env)
  | 0, .step _ _ => (.error CapError.exhausted, env)
  | fuel + 1, .step op k =>
    let (ans, env') := execOp env op
    run env' fuel (k ans)

theorem run_pure {α : Type} (env : Env) (fuel : Nat) (a : α) :
    run env fuel (.pure a) = (.ok a, env) := by cases fuel <;> rfl

theorem run_fail {α : Type} (env : Env) (fuel : Nat) (e : CapError) :
    run env fuel (.fail (α := α) e) = (.error e, env) := by cases fuel <;> rfl

theorem run_emit (env : Env) (fuel : Nat) (chunk : ByteArray) :
    run env (fuel + 1) (emit chunk) = (.ok (), { env with emitted := env.emitted ++ [chunk] }) := by
  cases fuel <;> rfl

theorem run_sleep (env : Env) (fuel : Nat) (ms : UInt32) :
    run env (fuel + 1) (sleep ms) = (.ok (), { env with clockMs := env.clockMs + ms.toNat }) := by
  cases fuel <;> rfl

/-- `ensure` always runs `cleanup` after `body`, even when `body` fails. -/
theorem run_ensure_fail {α : Type} (env : Env) (fuel : Nat) (e : CapError) (cleanup : Worker Unit) :
    run env fuel (ensure (.fail (α := α) e) cleanup) =
    run env fuel (bind cleanup fun _ => .fail e) := rfl

theorem run_withStream_closes_on_fail {α : Type} (env : Env) (fuel : Nat) (topic : String) (e : CapError)
    (hfresh : ∀ x ∈ env.openStreams, x.1 ≠ env.nextHandle) :
    let (res, env') := run env (fuel + 2) (withStream (α := α) topic fun _ => .fail e)
    res = .error e ∧ env'.closedHandles = env.closedHandles ++ [env.nextHandle] ∧ env'.openStreams = env.openStreams := by
  simp only [withStream, openStream, bind, ofExcept, execOp, ensure, closeStream, run]
  have hfound : (List.lookup env.nextHandle ((env.nextHandle, (env.topics.lookup topic).getD []) :: env.openStreams)).isSome = true := by
    simp [List.lookup]
  simp only [hfound, ite_true]
  change (run _ fuel (.fail e)).1 = .error e ∧
    (run _ fuel (.fail e)).2.closedHandles = _ ∧
    (run _ fuel (.fail e)).2.openStreams = _
  simp only [run_fail, true_and, List.filter_cons, bne_self_eq_false, Bool.false_eq_true, ite_false]
  exact List.filter_eq_self.2 fun x hx => bne_iff_ne.2 (hfresh x hx)

end Worker

end LN
