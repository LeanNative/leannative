module

public import Init.System.IO
public import LN.Host.Mem

/-!
Deterministic line-protocol host wrapping `MemHost`.

Each command and response is a single ASCII line with hex-encoded binary payloads so scripts and
external drivers (Swift, tests, replay tools) interact deterministically with any `App`.
-/

public section

namespace LN.Host.Line

open LN

def formatReject : Reject → String
  | .stale => "stale"
  | .gone => "gone"
  | .changed => "changed"
  | .badEvent => "badEvent"

/-- Format one `Out` value emitted by `Rt` as a deterministic protocol line. -/
@[expose] def formatOut {σ : Schema} [Schema.Data σ] : Out σ → String
  | .ask (.call id cap req) => s!"CALL {id} {cap.val.toNat} {hexEncode req}"
  | .ask (.send cap req) => s!"SEND {cap.val.toNat} {hexEncode req}"
  | .ask (.withSecret id ref op args) =>
    s!"WITH_SECRET {id} {ref.handle.toNat} {op.val.toNat} {hexEncode args}"
  | .ask (.timer id ms) => s!"TIMER {id} {ms.toNat}"
  | .ask (.listen id cap req) => s!"LISTEN {id} {cap.val.toNat} {hexEncode req}"
  | .ask (.stop id) => s!"STOP {id}"
  | .present f w => s!"PRESENT {f} {hexEncode w.encode}"
  | .reject why f w => s!"REJECT {formatReject why} {f} {hexEncode w.encode}"

/-- State of a line-protocol session. -/
structure Session (σ : Schema) (Model Msg : Type) where
  host : MemHost σ Model Msg
  halted : Bool := false

/-- Start a line-protocol session, returning the initial `Out` lines (`PRESENT 0 ...` and asks). -/
@[expose] def start {σ : Schema} [Schema.Data σ] {Model Msg : Type}
    (app : App σ Model Msg) (env : Env := {}) (fakes : List CapFake := []) :
    Session σ Model Msg × List String :=
  let (s0, outs0) := Rt.start app env
  let h0 := ({ rt := s0, fakes, workerEnv := { fakes } } : MemHost σ Model Msg).absorb outs0
  ({ host := h0 }, outs0.toList.map formatOut)

def parsePlaces (s : String) : Option (List Nat) :=
  if s == "-" then some []
  else (s.splitOn ".").mapM (·.toNat?)

def parseBody (s : String) : Option ByteArray :=
  if s == "-" then some .empty else hexDecode s

def applyInput {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (sess : Session σ Model Msg) (i : Input) :
    Session σ Model Msg × List String :=
  let (rt', outs) := Rt.step app sess.host.rt i
  let h' := ({ sess.host with rt := rt', trace := sess.host.trace ++ [i] }).absorb outs
  ({ sess with host := h' }, outs.toList.map formatOut)

/-- Handle one input line deterministically and return updated session + emitted output lines. -/
@[expose] def stepLine {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (sess : Session σ Model Msg) (rawLine : String) :
    Session σ Model Msg × List String :=
  let line := rawLine.trimAscii.toString
  if line.isEmpty || line.startsWith "#" then (sess, [])
  else if sess.halted then (sess, ["ERROR halted"])
  else
    match line.splitOn " " with
    | ["START"] =>
      (sess, [s!"PRESENT {sess.host.frame} {hexEncode sess.host.wire.encode}"])
    | ["STATE"] =>
      (sess, [s!"STATE frame={sess.host.frame} now={sess.host.nowMs} pending={sess.host.pendingCalls.length} timers={sess.host.timers.length} subs={sess.host.subs.length}"])
    | ["QUIT"] =>
      ({ sess with halted := true }, ["BYE"])
    | ["EVENT", eventHex] =>
      match hexDecode eventHex >>= Event.decode with
      | some e => applyInput app sess (.event e)
      | none => (sess, ["ERROR bad-event"])
    | ["TOUCH", frameStr, placesStr, slotStr, bodyStr] =>
      match frameStr.toNat?, parsePlaces placesStr, slotStr.toNat?, parseBody bodyStr with
      | some f, some places, some slot, some body =>
        match sess.host.wire.touch? f places slot body with
        | some e => applyInput app sess (.event e)
        | none => (sess, ["ERROR bad-touch"])
      | _, _, _, _ => (sess, ["ERROR bad-args"])
    | ["REPLY", idStr, "ok", bytesHex] =>
      match idStr.toNat?, hexDecode bytesHex with
      | some id, some bytes =>
        let h1 := { sess.host with pendingCalls := sess.host.pendingCalls.filter fun
          | .call cid _ _ | .withSecret cid _ _ _ => cid != id
          | _ => true }
        applyInput app { sess with host := h1 } (.signal id (.reply (.ok bytes)))
      | _, _ => (sess, ["ERROR bad-args"])
    | ["REPLY", idStr, "err", codeStr] =>
      match idStr.toNat?, codeStr.toNat? with
      | some id, some code =>
        let h1 := { sess.host with pendingCalls := sess.host.pendingCalls.filter fun
          | .call cid _ _ | .withSecret cid _ _ _ => cid != id
          | _ => true }
        applyInput app { sess with host := h1 } (.signal id (.reply (.error ⟨code.toUInt32⟩)))
      | _, _ => (sess, ["ERROR bad-args"])
    | ["SUB", idStr, bytesHex] =>
      match idStr.toNat?, hexDecode bytesHex with
      | some id, some bytes => applyInput app sess (.sub id bytes)
      | _, _ => (sess, ["ERROR bad-args"])
    | ["TICK", msStr] =>
      match msStr.toNat? with
      | some ms =>
        let prev := sess.host.trace.length
        let h' := sess.host.advance app ms
        let newInputs := h'.trace.drop prev
        let replayOut := newInputs.foldl (init := (sess.host.rt, ([] : List String))) fun (rt, acc) inp =>
          let (rt', outs) := Rt.step app rt inp
          (rt', acc ++ outs.toList.map formatOut)
        ({ sess with host := h' }, replayOut.2)
      | none => (sess, ["ERROR bad-args"])
    | ["DRAIN"] =>
      let prev := sess.host.trace.length
      let h' := sess.host.drainCalls app
      let newInputs := h'.trace.drop prev
      let replayOut := newInputs.foldl (init := (sess.host.rt, ([] : List String))) fun (rt, acc) inp =>
        let (rt', outs) := Rt.step app rt inp
        (rt', acc ++ outs.toList.map formatOut)
      ({ sess with host := h' }, replayOut.2)
    | ["ENV", wStr, darkStr] =>
      match wStr.toNat? with
      | some w =>
        if darkStr == "0" || darkStr == "1" then
          applyInput app sess (.env { width := w.toUInt32, dark := darkStr == "1" })
        else (sess, ["ERROR bad-args"])
      | none => (sess, ["ERROR bad-args"])
    | _ => (sess, [s!"ERROR unknown-command {line}"])

/-- Run a full line-protocol script purely and deterministically. -/
@[expose] def runScript {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (lines : List String) (env : Env := {}) (fakes : List CapFake := []) :
    List String :=
  let (s0, initOut) := start app env fakes
  let (_, out) := lines.foldl (init := (s0, initOut)) fun (sess, acc) line =>
    let (sess', emitted) := stepLine app sess line
    (sess', acc ++ emitted)
  out

/-- Serve the line protocol over standard input and output. -/
def serveStdio {σ : Schema} [Schema.Data σ] {Model Msg : Type} [DecidableEq Msg]
    (app : App σ Model Msg) (env : Env := {}) (fakes : List CapFake := []) : IO Unit := do
  let stdin ← IO.getStdin
  let stdout ← IO.getStdout
  let (s0, initOut) := start app env fakes
  let mut sess := s0
  for l in initOut do
    stdout.putStrLn l
  stdout.flush
  while !sess.halted do
    let line ← stdin.getLine
    if line.isEmpty then break
    let (sess', out) := stepLine app sess line
    sess := sess'
    for l in out do
      stdout.putStrLn l
    stdout.flush

end LN.Host.Line
