module

public import Init.System.IO
public import Examples.Simple
public import LN.Render.Diff
public import LN.Render.Wire

/-!
Thin C-callable ABI bridging `Rt.step` + `LN.Render.diff` + `LN.Render.Wire` to native hosts
(Apple UIKit / Mac Catalyst, etc.).

Kept in its own module outside `LN.Render.{Patch,Diff,Proofs,Wire}` so the pure reconciler and
wire codec stay 100% `IO`-free and pass `check-imports.lean` and `check-axioms.lean`.

### Binary response formats (all prefixed with version byte `1`)

- **StepResult** (`ln_simple_take_patches`, `ln_simple_step_event`, `ln_simple_reply_cap`, `ln_simple_set_env`):
  - `[version:u8=1, status:u8=0 (present/noop), frame:varint, patches:List (Patch UI)]`
  - `[version:u8=1, status:u8=1 (reject), reason:u8 (0=stale,1=gone,2=changed,3=badEvent), frame:varint, patches:List (Patch UI)]`
  - `[version:u8=1, status:u8=2 (error)]`
- **AskList** (`ln_simple_drain_asks`):
  - `[version:u8=1, count:varint, ask_0, ...]`
  - `Ask` encoding:
    - `0`: `call (id:varint) (cap:varint) (req:bytes)`
    - `1`: `send (cap:varint) (req:bytes)`
    - `2`: `withSecret (id:varint) (ref:varint) (op:varint) (args:bytes)`
    - `3`: `timer (id:varint) (ms:varint)`
    - `4`: `listen (id:varint) (cap:varint) (req:bytes)`
    - `5`: `stop (id:varint)`
-/

public section

namespace LN.Render.CAbi

open LN LN.Render

/-- Canonical `Ask` wire serialization for native hosts. -/
def putAsk : Ask → ByteArray → ByteArray
  | .call id cap req, b =>
    Codec.bytes.put req (Codec.nat.put cap.val.toNat (Codec.nat.put id (Codec.byte.put 0 b)))
  | .send cap req, b =>
    Codec.bytes.put req (Codec.nat.put cap.val.toNat (Codec.byte.put 1 b))
  | .withSecret id ref op args, b =>
    Codec.bytes.put args (Codec.nat.put op.val.toNat (Codec.nat.put ref.handle.toNat
      (Codec.nat.put id (Codec.byte.put 2 b))))
  | .timer id ms, b =>
    Codec.nat.put ms.toNat (Codec.nat.put id (Codec.byte.put 3 b))
  | .listen id cap req, b =>
    Codec.bytes.put req (Codec.nat.put cap.val.toNat (Codec.nat.put id (Codec.byte.put 4 b)))
  | .stop id, b =>
    Codec.nat.put id (Codec.byte.put 5 b)

/-- Encode a list of `Ask`s with leading version byte `1`. -/
def encodeAsks (asks : List Ask) : ByteArray :=
  let b := Codec.nat.put asks.length (Codec.byte.put patchWireVersion .empty)
  asks.foldl (fun acc a => putAsk a acc) b

def rejectCode : Reject → UInt8
  | .stale => 0
  | .gone => 1
  | .changed => 2
  | .badEvent => 3

/-- Encode a successful (or no-op) step result carrying `frame` and `patches`. -/
def encodePresent (frame : Nat) (patches : List (Patch UI)) : ByteArray :=
  Codec.list.put patches (Codec.nat.put frame (Codec.byte.put 0 (Codec.byte.put patchWireVersion .empty)))

/-- Encode a rejected step result carrying `why`, `frame`, and redraw `patches`. -/
def encodeReject (why : Reject) (frame : Nat) (patches : List (Patch UI)) : ByteArray :=
  Codec.list.put patches (Codec.nat.put frame
    (Codec.byte.put (rejectCode why) (Codec.byte.put 1 (Codec.byte.put patchWireVersion .empty))))

/-- Encode a bad-handle or decode-error response. -/
def encodeError : ByteArray :=
  Codec.byte.put 2 (Codec.byte.put patchWireVersion .empty)

/-- Generic live session wrapping any `App UI Model Msg`. -/
structure Session (Model Msg : Type) where
  rt : RtState UI Model Msg
  presented : Wire UI
  initialPending : Bool
  asks : List Ask

namespace Session

variable {Model Msg : Type}

def init (app : App UI Model Msg) (env : Env) : Session Model Msg :=
  let (s0, outs0) := Rt.start app env
  let asks := outs0.toList.filterMap fun | .ask a => some a | _ => none
  { rt := s0, presented := s0.wire, initialPending := true, asks }

def takePatches (sess : Session Model Msg) : Session Model Msg × ByteArray :=
  if sess.initialPending then
    ({ sess with initialPending := false }, encodePresent sess.rt.frame [.replaceRoot sess.presented])
  else
    (sess, encodePresent sess.rt.frame [])

def stepInput [DecidableEq Msg] (app : App UI Model Msg) (sess : Session Model Msg) (inp : Input) :
    Session Model Msg × ByteArray :=
  let (rt', outs) := Rt.step app sess.rt inp
  let newAsks := outs.toList.filterMap fun | .ask a => some a | _ => none
  let rej? := outs.toList.findSome? fun | .reject why f w => some (why, f, w) | _ => none
  let pres? := outs.toList.findSome? fun | .present f w => some (f, w) | _ => none
  match rej? with
  | some (why, f, w) =>
    -- Always emit a full root replacement on reject so any optimistically changed native control snaps back.
    ({ sess with rt := rt', presented := w, initialPending := false, asks := sess.asks ++ newAsks },
     encodeReject why f [.replaceRoot w])
  | none =>
    match pres? with
    | some (f, w) =>
      let patches := if sess.initialPending then [.replaceRoot w] else LN.Render.diff sess.presented w
      ({ sess with rt := rt', presented := w, initialPending := false, asks := sess.asks ++ newAsks },
       encodePresent f patches)
    | none =>
      ({ sess with rt := rt', asks := sess.asks ++ newAsks }, encodePresent rt'.frame [])

def drainAsks (sess : Session Model Msg) : Session Model Msg × ByteArray :=
  ({ sess with asks := [] }, encodeAsks sess.asks)

end Session

/-! ## `Examples.Simple` C ABI exports -/

abbrev SimpleSession := Session Examples.Simple.Model Examples.Simple.Msg

initialize simpleSessions : IO.Ref (Array (Option SimpleSession)) ← IO.mkRef #[]

private def allocSimple (sess : SimpleSession) : IO UInt64 := do
  let arr ← simpleSessions.get
  for i in [0:arr.size] do
    if arr[i]!.isNone then
      simpleSessions.set (arr.set! i (some sess))
      return (i + 1).toUInt64
  simpleSessions.set (arr.push (some sess))
  return (arr.size + 1).toUInt64

private def withSimple (handle : UInt64) (f : SimpleSession → SimpleSession × ByteArray) : IO ByteArray := do
  if handle == 0 then return encodeError
  let idx := (handle - 1).toNat
  let arr ← simpleSessions.get
  if h : idx < arr.size then
    match arr[idx] with
    | some sess =>
      let (sess', out) := f sess
      simpleSessions.set (arr.set! idx (some sess'))
      return out
    | none => return encodeError
  else return encodeError

@[export ln_simple_init]
def lnSimpleInit (width : UInt32) (dark : UInt8) : IO UInt64 := do
  let sess := Session.init Examples.Simple.app { width, dark := dark != 0 }
  allocSimple sess

@[export ln_simple_take_patches]
def lnSimpleTakePatches (handle : UInt64) : IO ByteArray :=
  withSimple handle Session.takePatches

@[export ln_simple_step_event]
def lnSimpleStepEvent (handle : UInt64) (eventBytes : ByteArray) : IO ByteArray :=
  match Event.decode eventBytes with
  | none => pure encodeError
  | some ev => withSimple handle (Session.stepInput Examples.Simple.app · (.event ev))

@[export ln_simple_reply_cap]
def lnSimpleReplyCap (handle : UInt64) (callId : UInt64) (isOk : UInt8) (errCode : UInt32)
    (payload : ByteArray) : IO ByteArray :=
  let res : Result := if isOk != 0 then .ok payload else .error ⟨errCode⟩
  withSimple handle (Session.stepInput Examples.Simple.app · (.signal callId.toNat (.reply res)))

@[export ln_simple_set_env]
def lnSimpleSetEnv (handle : UInt64) (width : UInt32) (dark : UInt8) : IO ByteArray :=
  withSimple handle (Session.stepInput Examples.Simple.app · (.env { width, dark := dark != 0 }))

@[export ln_simple_drain_asks]
def lnSimpleDrainAsks (handle : UInt64) : IO ByteArray :=
  withSimple handle Session.drainAsks

@[export ln_simple_free]
def lnSimpleFree (handle : UInt64) : IO Unit := do
  if handle == 0 then return
  let idx := (handle - 1).toNat
  let arr ← simpleSessions.get
  if idx < arr.size then
    simpleSessions.set (arr.set! idx none)

end LN.Render.CAbi
