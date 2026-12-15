import Lean.Data.Json
import Std.Async
import LeanNative.Journey.Protocol
import LeanNative.Journey.Slot
import LeanNative.Journey.Trace

/-! # Journeys v2: Structural, Visible-Label UI Tests over the 10-op Driver Protocol

A journey is a Lean program that drives an app through a `DriverBackend` — either
`tcpBackend` talking JSON-lines to `framework/native/testkit/LNDriver.m` (iOS Simulator)
or an injectable backend (host framebuffer or unit tests).

Every element is addressed by visible `(role, label, scope)` (`Target`) — there is no
general accessibility-ID selector, no `English.lean` prose DSL, no `Regex.lean`, and no
Vision OCR policing. Dynamic list rows with colliding text may opt into an explicitly
audited `Scope.rowKey domain key`, which is refused on static controls and printed in
`trace.md`.

Every passing journey is validated by `RunTrace.validate` (per-phase non-vacuity);
`journeys.json`, `trace.json`, and `trace.md` are written only when all journeys pass
and validate cleanly. -/

namespace LeanNative.Journey
open Lean Std.Async

/-- Timing aggregate for one wire op: `(op, count, totalMs, longestMs, snapshots)`. -/
abbrev TimingEntry := String × Nat × Nat × Nat × Nat

/-- A line of the journey's output, flushed so CI logs stream live. -/
def say (line : String) : IO Unit := do
  let out ← IO.getStdout
  out.putStrLn line
  out.flush

/-- Fail the running journey with `message`. -/
def failure (message : String) : IO α := throw (IO.userError message)

/-- A socket operation of Std's TCP (its `native` call), waited for on this thread; past `deadline`
(`IO.monoMsNow`), the journey fails with `late`. Not Std's `Async.block`: that finishes each operation with a
task in Lean's shared pool, and in Lean 4.35 a pool with one idle worker never runs a task queued just behind one
that never ends. native-demo's ticker was such a task, and a journey's `send` hung behind it. -/
def awaitSocket (op : IO (IO.Promise (Except IO.Error α))) (deadline : Option Nat := none)
    (late : String := "") : IO α := do
  let done := (← op).result?
  if let some d := deadline then
    let mut pause := 1
    while !(← IO.hasFinished done) do
      if (← IO.monoMsNow) ≥ d then failure late
      IO.sleep pause
      pause := min (pause * 2) 50
  match ← IO.wait done with
  | some r => IO.ofExcept r
  | none => failure "a socket operation was dropped"

/-- TCP connection to the driver. -/
structure Link where
  socket : TCP.Socket.Client
  pending : IO.Ref ByteArray

private def newline? (b : ByteArray) : Option Nat := Id.run do
  for i in [0:b.size] do
    if b.get! i == 10 then return some i
  return none

/-- Extra wait beyond a command's own timeout before treating the driver as stalled. -/
def answerMarginSecs : Nat := 300

private partial def readLine (l : Link) (deadline : Nat) : IO String := do
  let buf ← l.pending.get
  match newline? buf with
  | some i =>
    l.pending.set (buf.extract (i + 1) buf.size)
    match String.fromUTF8? (buf.extract 0 i) with
    | some s => return s
    | none => failure "the driver answered with bytes that are not UTF-8"
  | none =>
    let more ← awaitSocket (l.socket.native.recv? 65536) deadline
      "the driver stopped answering (the app or the UI test is stuck: see journey.log, xcodebuild.log)"
    match more with
    | some more => l.pending.set (buf ++ more); readLine l deadline
    | none => failure "the driver closed the connection (the UI test ended, or the app: see xcodebuild.log, journey.log)"

private def accept (server : TCP.Socket.Server) (waitMs : Nat) (who : String) : IO TCP.Socket.Client := do
  let deadline := (← IO.monoMsNow) + waitMs
  repeat
    if let some c ← server.tryAccept then return c
    if (← IO.monoMsNow) ≥ deadline then failure s!"{who} did not connect within {waitMs / 1000} s"
    IO.sleep 50
  failure "unreachable"

private def recordTiming (timing : IO.Ref (Array TimingEntry)) (op : String) (ms looks : Nat) : IO Unit :=
  timing.modify fun rows =>
    match rows.findIdx? (·.1 == op) with
    | some i =>
      let (o, n, total, longest, l) := rows[i]!
      rows.set! i (o, n + 1, total + ms, max longest ms, l + looks)
    | none => rows.push (op, 1, ms, ms, looks)

/-- Human-readable timing summary, longest total first. -/
def timingSummary (rows : Array TimingEntry) : String :=
  let sorted := rows.qsort fun a b => a.2.2.1 > b.2.2.1
  let secs (ms : Nat) : String := s!"{ms / 1000}.{(ms % 1000) / 100}"
  ", ".intercalate (sorted.toList.map fun (op, n, total, longest, looks) =>
    s!"{op} {n}× {secs total} s (longest {secs longest}{if looks > 0 then s!", {looks} looks" else ""})")

/-- Injectable driver interface implementing the 10-op Journey v2 protocol (plus `end`). -/
structure DriverBackend where
  launch      : List (String × String) → IO Unit
  snapshot    : Bool → IO Snapshot
  act         : Option Nat → Option Target → ActKind → Nat → IO ActResult
  waitIdle    : Nat → IO (Nat × String)
  pixels      : Option Rect → Option String → Option String → IO PixelStats
  auditVisual : AuditRules → IO (Nat × List VisualIssue)
  configure   : ConfigureOpts → IO (Option String)
  lifecycle   : LifecycleAction → IO Unit
  log         : String → IO Unit
  fail        : String → IO Unit
  endSession  : IO Unit

private def sendWire (link : Link) (timing : IO.Ref (Array TimingEntry))
    (req : WireRequest) (timeoutMs : Nat := 0) : IO Json := do
  let op := req.opName
  let start ← IO.monoMsNow
  let line := (toJson req).compress ++ "\n"
  awaitSocket (link.socket.native.send #[line.toUTF8])
  let waitSecs := (timeoutMs + 999) / 1000 + answerMarginSecs
  let answer ← readLine link ((← IO.monoMsNow) + waitSecs * 1000)
  let .ok j := Json.parse answer | failure s!"the driver's answer is not JSON: {answer}"
  let elapsed := (← IO.monoMsNow) - start
  let looks := (j.getObjValAs? Nat "snapshots").toOption.getD 0
  recordTiming timing op elapsed looks
  if j.getObjValAs? Bool "ok" matches .ok true then
    return j
  failure ((j.getObjValAs? String "error").toOption.getD s!"{op} refused: {answer}")

private def decodeReply [FromJson α] (op : String) (j : Json) : IO α :=
  match fromJson? j with
  | .ok v => pure v
  | .error e => failure s!"invalid {op} response JSON: {e} ({j.compress})"

/-- TCP JSON-lines `DriverBackend` speaking the 10-op Journey v2 protocol using `awaitSocket`. -/
def tcpBackend (link : Link) (timing : IO.Ref (Array TimingEntry)) : DriverBackend where
  launch env := discard <| sendWire link timing (.launch env)
  snapshot includeHidden := do
    let j ← sendWire link timing (.snapshot includeHidden)
    decodeReply "snapshot" j
  act frameId target action timeoutMs := do
    let j ← sendWire link timing (.act frameId target action timeoutMs) timeoutMs
    decodeReply "act" j
  waitIdle timeoutMs := do
    let j ← sendWire link timing (.waitIdle timeoutMs) timeoutMs
    let fid ← IO.ofExcept (j.getObjValAs? Nat "frameId")
    let hash := (j.getObjValAs? String "frameHash").toOption.getD ""
    return (fid, hash)
  pixels region saveTo prevHash := do
    let j ← sendWire link timing (.pixels region saveTo prevHash)
    decodeReply "pixels" j
  auditVisual rules := do
    let j ← sendWire link timing (.auditVisual rules)
    let fid ← IO.ofExcept (j.getObjValAs? Nat "frameId")
    let issues ← match j.getObjVal? "issues" with
      | .ok v => IO.ofExcept (fromJson? (α := List VisualIssue) v)
      | .error _ => pure []
    return (fid, issues)
  configure opts := do
    let j ← sendWire link timing (.configure opts)
    IO.ofExcept (getOptField? (α := String) j "note")
  lifecycle action := discard <| sendWire link timing (.lifecycle action)
  log message := discard <| sendWire link timing (.log message)
  fail message := discard <| sendWire link timing (.fail message)
  endSession := discard <| sendWire link timing .endSession

/-- Mutable state for an in-flight `phase` block. -/
structure ActivePhase where
  tag : String
  allowEmpty : Bool
  startMs : Nat
  events : Array TraceEvent := #[]
  deriving Inhabited

/-- Runtime session passed implicitly through `Flow`. -/
structure Session where
  backend      : DriverBackend
  screenshots  : Option String := none
  locale       : IO.Ref String
  lastFrameId  : IO.Ref (Option Nat)
  lastHash     : IO.Ref (Option String)
  taken        : IO.Ref (Array String)
  timing       : IO.Ref (Array TimingEntry)
  journeyStart : IO.Ref Nat
  phases       : IO.Ref (Array PhaseRecord)
  events       : IO.Ref (Array TraceEvent)
  rowKeysUsed  : IO.Ref (Array RowKeyAudit)
  activePhase  : IO.Ref (Option ActivePhase)
  currentSlug  : IO.Ref String

/-- Construct a fresh `Session` over any `DriverBackend`. -/
def Session.mkForBackend (backend : DriverBackend) (screenshots : Option String := none)
    (locale : String := "en") (timing : Option (IO.Ref (Array TimingEntry)) := none) : IO Session := do
  let timingRef ← match timing with
    | some r => pure r
    | none => IO.mkRef #[]
  return {
    backend
    screenshots
    locale := ← IO.mkRef locale
    lastFrameId := ← IO.mkRef none
    lastHash := ← IO.mkRef none
    taken := ← IO.mkRef #[]
    timing := timingRef
    journeyStart := ← IO.mkRef 0
    phases := ← IO.mkRef #[]
    events := ← IO.mkRef #[]
    rowKeysUsed := ← IO.mkRef #[]
    activePhase := ← IO.mkRef none
    currentSlug := ← IO.mkRef ""
  }

/-- Reset per-journey state on `s` before executing the next journey. -/
def Session.reset (s : Session) (slug : String) : IO Unit := do
  s.currentSlug.set slug
  s.lastFrameId.set none
  s.lastHash.set none
  s.taken.set #[]
  s.timing.set #[]
  s.phases.set #[]
  s.events.set #[]
  s.rowKeysUsed.set #[]
  s.activePhase.set none
  s.journeyStart.set (← IO.monoMsNow)

/-- What a journey runs in: `IO` with the active `Session`. -/
abbrev Flow := ReaderT Session IO

private def currentPhaseTag : Flow String := do
  match ← (← read).activePhase.get with
  | some p => return p.tag
  | none => return ""

private def emitEvent (ev : TraceEvent) : Flow Unit := do
  let s ← read
  s.events.modify (·.push ev)
  if let some p ← s.activePhase.get then
    s.activePhase.set (some { p with events := p.events.push ev })

private def recordRowKeys (t : Target) : Flow Unit := do
  let rks := t.scope.rowKeys
  if rks.isEmpty then return
  let s ← read
  let tag ← currentPhaseTag
  s.rowKeysUsed.modify fun arr =>
    rks.foldl (fun acc (d, k) =>
      let entry : RowKeyAudit := { phase := tag, domain := d, key := k }
      if acc.contains entry then acc else acc.push entry) arr

private def nowOffsetMs : Flow Nat := do
  let start ← (← read).journeyStart.get
  return (← IO.monoMsNow) - start

/-- Execute a named phase. Unless `allowEmpty := true`, `RunTrace.validate` requires at least
one verification/audit/oracle check or mutating action (`afterHash != beforeHash`) inside it. -/
def phase (tag : String) (body : Flow α) (allowEmpty : Bool := false) : Flow α := do
  let s ← read
  let prev ← s.activePhase.get
  let startMs ← nowOffsetMs
  s.activePhase.set (some { tag, allowEmpty, startMs })
  s.events.modify (·.push (.phaseStart tag allowEmpty startMs))
  let res ← (body.run s).toBaseIO
  let finishedPhase ← s.activePhase.get
  let endMs ← nowOffsetMs
  let phaseEvents := match finishedPhase with
    | some p => p.events
    | none => #[]
  s.activePhase.set prev
  match res with
  | .ok v =>
    s.events.modify (·.push (.phaseEnd tag allowEmpty endMs true none))
    s.phases.modify (·.push {
      tag, allowEmpty, startMs, endMs, passed := true, events := phaseEvents
    })
    return v
  | .error e =>
    let msg := toString e
    s.events.modify (·.push (.phaseEnd tag allowEmpty endMs false (some msg)))
    s.phases.modify (·.push {
      tag, allowEmpty, startMs, endMs, passed := false, failure := some msg, events := phaseEvents
    })
    throw e

/-- Launch the app with `env` passed verbatim (no implicit `LEAN_COV_*` forwarding). -/
def launch (env : List (String × String) := []) : Flow Unit := do
  let s ← read
  s.backend.launch env
  s.lastFrameId.set none
  s.lastHash.set none

/-- Capture an atomic accessibility/layout snapshot from the driver. -/
def snapshot (includeHidden : Bool := false) : Flow Snapshot := do
  let s ← read
  let snap ← s.backend.snapshot includeHidden
  s.lastFrameId.set (some snap.frameId)
  s.lastHash.set (some snap.frameHash)
  return snap

/-- Wait for the driver/app to settle into an idle frame. -/
def waitIdle (timeoutMs : Nat := 10000) : Flow (Nat × String) := do
  let s ← read
  let (fid, hash) ← s.backend.waitIdle timeoutMs
  s.lastFrameId.set (some fid)
  s.lastHash.set (some hash)
  return (fid, hash)

/-- Execute a low-level `ActKind` over the driver protocol and emit a `TraceEvent.acted`. -/
def act (target : Option Target) (kind : ActKind) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow ActResult := do
  let s ← read
  if let some t := target then
    recordRowKeys t
  let fid ← match frameId? with
    | some f => pure (some f)
    | none => s.lastFrameId.get
  let res ← s.backend.act fid target kind timeoutMs
  s.lastFrameId.set (some res.frameId)
  s.lastHash.set (some res.afterHash)
  let tag ← currentPhaseTag
  let atMs ← nowOffsetMs
  emitEvent (.acted tag kind.name target res.hitPoint res.beforeHash res.afterHash atMs)
  return res

def tap (target : Target) (times : Nat := 1) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) (.tap times) timeoutMs frameId?

def press (target : Target) (seconds : Float) (offset : Option Point := none)
    (timeoutMs : Nat := 20000) (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) (.press seconds offset) timeoutMs frameId?

def drag (target : Target) (dx dy : Int) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) (.drag dx dy) timeoutMs frameId?

def enter (target : Target) (text : String) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) (.type text) timeoutMs frameId?

def setToggle (target : Target) (on : Bool) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) (.toggle on) timeoutMs frameId?

def choose (target : Target) (option : String) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) (.choose option) timeoutMs frameId?

def scrollTo (target : Target) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) .scroll timeoutMs frameId?

def swipeLeading (target : Target) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) .swipeLeading timeoutMs frameId?

def swipeTrailing (target : Target) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) .swipeTrailing timeoutMs frameId?

def contextMenu (target : Target) (item : String) (timeoutMs : Nat := 20000)
    (frameId? : Option Nat := none) : Flow Unit :=
  discard <| act (some target) (.contextMenu item) timeoutMs frameId?

/-- Press a hardware keyboard key validated by `parseKey`. -/
def pressKey (spec : String) (timeoutMs : Nat := 10000) : Flow Unit := do
  let (name, mods) ← match parseKey spec with
    | .ok k => pure k
    | .error e => failure s!"pressKey {e}"
  discard <| act none (.key name mods) timeoutMs none

def pause (secs : Float) : Flow Unit := IO.sleep (secs * 1000).toUInt32

/-- Poll `check` until it returns `true` or `within` seconds elapse. -/
def waitUntil (within : Float) (what : String) (check : Flow Bool) (every : Float := 0.25) : Flow Unit := do
  let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
  repeat
    if ← check then return
    if (← IO.monoMsNow) ≥ deadline then
      if ← check then return
      failure s!"{what}: not within {within} s"
    pause every

private def isRowKeyPolicyError (err : String) : Bool :=
  (err.splitOn "Scope.rowKey").length > 1

/-- Wait until `target` resolves strictly (`count == 1`), failing immediately on `Scope.rowKey` misuse. -/
private def resolveWithin (target : Target) (within : Float) : Flow NodeView := do
  recordRowKeys target
  let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
  repeat
    let snap ← snapshot
    match snap.resolve target with
    | .ok node => return node
    | .error err =>
      if isRowKeyPolicyError err then failure err
      if (← IO.monoMsNow) ≥ deadline then failure err
      pause 0.25
  failure "unreachable"

/-- Read the display value of `target` (strict `count == 1`). -/
def readValue (target : Target) (within : Float := 20) : Flow String := do
  let node ← resolveWithin target within
  return stripZeroWidth node.displayValue

/-- Verify that `target` is visibly present and unique (`count == 1`). -/
def expect (target : Target) (within : Float := 20) : Flow Unit := do
  let node ← resolveWithin target within
  let tag ← currentPhaseTag
  let atMs ← nowOffsetMs
  emitEvent (.verified tag target (stripZeroWidth node.displayValue) "" atMs)

/-- Verify that `target`'s display value equals `expected`. -/
def expectValue (target : Target) (expected : String) (within : Float := 20) : Flow Unit := do
  recordRowKeys target
  let want := stripZeroWidth expected
  let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
  let mut lastErr := s!"target not found: {target.describe}"
  repeat
    let snap ← snapshot
    match snap.resolve target with
    | .ok node =>
      let got := stripZeroWidth node.displayValue
      if got == want then
        let tag ← currentPhaseTag
        let atMs ← nowOffsetMs
        emitEvent (.verified tag target got want atMs)
        return
      lastErr := s!"{target.describe}: got \"{got}\", expected \"{want}\""
    | .error err =>
      if isRowKeyPolicyError err then failure err
      lastErr := err
    if (← IO.monoMsNow) ≥ deadline then failure lastErr
    pause 0.25

/-- Verify that `target`'s display value contains `substr`. -/
def expectValueContains (target : Target) (substr : String) (within : Float := 20) : Flow Unit := do
  recordRowKeys target
  let want := stripZeroWidth substr
  let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
  let mut lastErr := s!"target not found: {target.describe}"
  repeat
    let snap ← snapshot
    match snap.resolve target with
    | .ok node =>
      let got := stripZeroWidth node.displayValue
      if got.contains want then
        let tag ← currentPhaseTag
        let atMs ← nowOffsetMs
        emitEvent (.verified tag target got s!"contains:{want}" atMs)
        return
      lastErr := s!"{target.describe}: \"{got}\" does not contain \"{want}\""
    | .error err =>
      if isRowKeyPolicyError err then failure err
      lastErr := err
    if (← IO.monoMsNow) ≥ deadline then failure lastErr
    pause 0.25

/-- Verify that `target`'s display value starts with `pfx`. -/
def expectValuePrefix (target : Target) (pfx : String) (within : Float := 20) : Flow Unit := do
  recordRowKeys target
  let want := stripZeroWidth pfx
  let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
  let mut lastErr := s!"target not found: {target.describe}"
  repeat
    let snap ← snapshot
    match snap.resolve target with
    | .ok node =>
      let got := stripZeroWidth node.displayValue
      if got.startsWith want then
        let tag ← currentPhaseTag
        let atMs ← nowOffsetMs
        emitEvent (.verified tag target got s!"prefix:{want}" atMs)
        return
      lastErr := s!"{target.describe}: \"{got}\" does not start with \"{want}\""
    | .error err =>
      if isRowKeyPolicyError err then failure err
      lastErr := err
    if (← IO.monoMsNow) ≥ deadline then failure lastErr
    pause 0.25

/-- Verify an opt-in typed `ValueSlot` matches its formatted `expected` value. -/
def expectSlot {α : Type} (slot : ValueSlot α) (expected : α) (within : Float := 20) : Flow Unit :=
  expectValue slot.target (slot.format expected) within

/-- Verify an opt-in localized `StringKey` is visible under the active (or specified) locale. -/
def expectKey (key : StringKey) (role : Role := .text) (scope : Scope := .any)
    (locale? : Option String := none) (within : Float := 20) : Flow Unit := do
  let loc ← match locale? with
    | some l => pure l
    | none => (← read).locale.get
  expect (key.target role scope loc) within

/-- Verify that `target` is absent from the visible tree. -/
def expectAbsent (target : Target) (within : Float := 1) : Flow Unit := do
  recordRowKeys target
  let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
  repeat
    let snap ← snapshot
    match snap.findAll target with
    | .ok [] =>
      let tag ← currentPhaseTag
      let atMs ← nowOffsetMs
      emitEvent (.verifiedAbsent tag target atMs)
      return
    | .ok found =>
      if (← IO.monoMsNow) ≥ deadline then
        failure s!"expected absent, still found {found.length} match(es): {target.describe}"
      pause 0.25
    | .error err =>
      if isRowKeyPolicyError err then failure err
      if (← IO.monoMsNow) ≥ deadline then failure err
      pause 0.25

/-- Verify that `target`'s `enabled` state equals `expected`. -/
def expectEnabled (target : Target) (expected : Bool := true) (within : Float := 20) : Flow Unit := do
  recordRowKeys target
  let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
  let mut lastErr := s!"target not found: {target.describe}"
  repeat
    let snap ← snapshot
    match snap.resolve target with
    | .ok node =>
      if node.state.enabled == expected then
        let tag ← currentPhaseTag
        let atMs ← nowOffsetMs
        emitEvent (.verifiedEnabled tag target expected node.state.enabled atMs)
        return
      lastErr := s!"{target.describe}: enabled={node.state.enabled}, expected {expected}"
    | .error err =>
      if isRowKeyPolicyError err then failure err
      lastErr := err
    if (← IO.monoMsNow) ≥ deadline then failure lastErr
    pause 0.25

/-- Return `target`'s current frame without waiting (`none` if absent). -/
def frame (target : Target) : Flow (Option Rect) := do
  let snap ← snapshot
  match snap.findAll target with
  | .ok [node] => return some node.frame
  | .ok [] => return none
  | .ok many => failure s!"ambiguous target ({many.length} matches): {target.describe}"
  | .error err => failure err

/-- Return whether `target` currently has focus without waiting (`false` if absent). -/
def focused (target : Target) : Flow Bool := do
  let snap ← snapshot
  match snap.findAll target with
  | .ok [node] => return node.state.focused
  | .ok [] => return false
  | .ok many => failure s!"ambiguous target ({many.length} matches): {target.describe}"
  | .error err => failure err

/-- Run the driver's structural visual audit (`LNDebugInspector` on UIKit, `ownerId`/glyph-ring on Unikernel).
Records `TraceEvent.audited` and fails if any `VisualIssue` is reported. -/
def auditVisual (rules : AuditRules := {}) : Flow Unit := do
  let s ← read
  let (fid, issues) ← s.backend.auditVisual rules
  s.lastFrameId.set (some fid)
  let tag ← currentPhaseTag
  let atMs ← nowOffsetMs
  emitEvent (.audited tag rules issues.length issues atMs)
  unless issues.isEmpty do
    let details := "; ".intercalate (issues.map ToString.toString)
    failure s!"auditVisual failed ({issues.length} issue(s)): {details}"

/-- Testable helper for `configure`: when `udid?` is non-empty and `opts.appearance` is set,
runs `/usr/bin/xcrun simctl ui <udid> appearance <mode>` on the host; otherwise sends `configure`
over the wire backend. -/
def configureWith (opts : ConfigureOpts) (udid? : Option String)
    (runCmd : String → Array String → IO IO.Process.Output := fun cmd args =>
      IO.Process.output { cmd, args }) : Flow Unit := do
  let s ← read
  if let some loc := opts.locale then
    s.locale.set loc
  match opts.appearance, udid? with
  | some mode, some udid =>
    if !udid.isEmpty then
      unless mode == "light" || mode == "dark" do
        failure s!"configure appearance must be \"light\" or \"dark\", got \"{mode}\""
      let out ← runCmd "/usr/bin/xcrun" #["simctl", "ui", udid, "appearance", mode]
      unless out.exitCode == 0 do
        failure s!"xcrun simctl ui {udid} appearance {mode} failed (exit {out.exitCode}): {out.stderr}{out.stdout}"
      if opts.textScale.isSome || opts.locale.isSome then
        discard <| s.backend.configure { opts with appearance := none }
      return
    discard <| s.backend.configure opts
  | _, _ =>
    discard <| s.backend.configure opts

/-- Configure appearance, text scale, or locale. For Simulator appearance, runs
`/usr/bin/xcrun simctl ui <udid> appearance <mode>` when `LEANNATIVE_SIMULATOR_UDID` is set;
otherwise forwards the `configure` wire op to the backend. -/
def configure (opts : ConfigureOpts) : Flow Unit := do
  let udid? ← IO.getEnv "LEANNATIVE_SIMULATOR_UDID"
  configureWith opts udid?

/-- Trigger an app/device lifecycle transition (`background`, `foreground`, `lock`, `powerBtn`, `terminate`). -/
def lifecycle (action : LifecycleAction) : Flow Unit := do
  let s ← read
  s.backend.lifecycle action

/-- Capture a screenshot via `pixels` (saving `<screenshots>/<name>.png` when configured)
and record its hash, dimensions, and blank status. -/
def capture (name : String) (region : Option Rect := none) (failOnBlank : Bool := true) : Flow PixelStats := do
  let s ← read
  let saveTo := s.screenshots.map fun dir => s!"{dir}/{name}.png"
  let prevHash ← s.lastHash.get
  let stats ← s.backend.pixels region saveTo prevHash
  s.lastFrameId.set (some stats.frameId)
  s.lastHash.set (some stats.sha256)
  s.taken.modify (·.push name)
  let tag ← currentPhaseTag
  let atMs ← nowOffsetMs
  emitEvent (.captured tag name stats atMs)
  if failOnBlank && stats.blank then
    failure s!"captured blank frame: {name}"
  return stats

/-- Run a host-side oracle computation (e.g. querying `bitcoind` or evaluating a Lean model). -/
def oracle (action : IO α) : Flow α := liftM action

/-- Record and assert an oracle comparison (`actual == expected`). -/
def oracleCheck [BEq α] [ToString α] (tag : String) (actual expected : α) : Flow Unit := do
  let ok := actual == expected
  let phaseTag ← currentPhaseTag
  let atMs ← nowOffsetMs
  emitEvent (.oracleChecked phaseTag tag (toString expected) (toString actual) ok atMs)
  unless ok do
    failure s!"oracleCheck {tag}: got {actual}, expected {expected}"

/-- Log a diagnostic message to stdout and the driver. -/
def log (message : String) : Flow Unit := do
  say s!"  {message}"
  (← read).backend.log message

/-- Assert a boolean condition inside a `Flow`. -/
def expectBool (ok : Bool) (message : String) : Flow Unit :=
  unless ok do failure message

/-- Assert equality inside a `Flow`. -/
def expectEq [BEq α] [ToString α] (what : String) (actual expected : α) : Flow Unit :=
  unless actual == expected do failure s!"{what}: {actual}, expected {expected}"

/-- Extract all decimal digits of `s` as a `Nat` (`"1,000,000 sats"` → `some 1000000`). -/
def digits (s : String) : Option Nat :=
  let ds := s.toList.filter Char.isDigit
  if ds.isEmpty then none else some (ds.foldl (fun n c => n * 10 + (c.toNat - '0'.toNat)) 0)

end LeanNative.Journey

/-- A Journey v2 program identified by `slug`. -/
structure LeanNative.Journey where
  slug : String
  run : LeanNative.Journey.Flow Unit

instance : Inhabited LeanNative.Journey := ⟨{ slug := "", run := pure () }⟩

namespace LeanNative.Journey
open Lean Std.Async

/-- Execute a single journey against `backend` and validate its `RunTrace` for per-phase non-vacuity.
Turns hollow phases (unless `allowEmpty := true`) into journey failures. -/
def runJourney (j : LeanNative.Journey) (backend : DriverBackend)
    (screenshots : Option String := none) (locale : String := "en")
    (timing : Option (IO.Ref (Array TimingEntry)) := none) : IO (RunTrace × Array String × Array TimingEntry) := do
  let s ← Session.mkForBackend backend screenshots locale timing
  s.reset j.slug
  let startMs ← s.journeyStart.get
  let outcome ← (j.run.run s).toBaseIO
  let endMs := (← IO.monoMsNow) - startMs
  let phases ← s.phases.get
  let events ← s.events.get
  let rks ← s.rowKeysUsed.get
  let taken ← s.taken.get
  let timingRows ← s.timing.get
  let baseTrace : RunTrace := {
    slug := j.slug
    passed := outcome.isOk
    startMs := 0
    endMs
    failure := match outcome with | .ok () => none | .error e => some (toString e)
    phases
    events
    rowKeysUsed := rks
  }
  let finalTrace := match outcome with
    | .error _ => baseTrace
    | .ok () =>
      match baseTrace.validate with
      | .ok () => baseTrace
      | .error verr => { baseTrace with passed := false, failure := some verr }
  return (finalTrace, taken, timingRows)

/-- CLI entry point for a Journey v2 executable:
`<exe> [journey slugs...] <evidence dir>`
Listens on `127.0.0.1:0`, writes `<dir>/driver-port`, waits for the driver, runs the
selected journeys, validates every passing journey with `RunTrace.validate`, and writes
`journeys.json`, `trace.json`, and `trace.md` ONLY when all journeys pass and validate cleanly. -/
def main (journeys : List LeanNative.Journey) (args : List String) : IO UInt32 := do
  if let some bad := args.find? (·.startsWith "--") then
    IO.eprintln s!"unknown option {bad} (usage: <journeys> [journey names...] <evidence directory>)"
    return 2
  let some dirStr := args.getLast?
    | IO.eprintln "usage: <journeys> [journey names...] <evidence directory>"; return 2
  let names := args.dropLast
  let chosen := if names.isEmpty then journeys else journeys.filter fun j => names.contains j.slug
  if let some unknown := names.find? (fun n => !journeys.any (·.slug == n)) then
    IO.eprintln s!"no journey named {unknown}: {journeys.map (·.slug)}"; return 2
  let dir : System.FilePath := dirStr
  IO.FS.createDirAll dir
  let shots := dir / "screenshots"
  IO.FS.createDirAll shots
  let server ← TCP.Socket.Server.mk
  server.bind (.v4 { addr := Std.Net.IPv4Addr.ofParts 127 0 0 1, port := 0 })
  server.listen 1
  let port := (← server.getSockName).port
  IO.FS.writeFile (dir / "driver-port.tmp") s!"{port}\n"
  IO.FS.rename (dir / "driver-port.tmp") (dir / "driver-port")
  say s!"journeys: listening on 127.0.0.1:{port}"
  let waitSecs := ((← IO.getEnv "LEANNATIVE_DRIVER_WAIT").bind String.toNat?).getD 3600
  let .ok socket ← (accept server (waitSecs * 1000) "the driver (did xcodebuild run LNDriver/testDrive?)").toBaseIO
    | say s!"journeys: the driver did not connect within {waitSecs} s"; return 1
  let link : Link := { socket, pending := ← IO.mkRef .empty }
  let timingRef ← IO.mkRef (#[] : Array TimingEntry)
  let backend := tcpBackend link timingRef
  let mut results : Array Json := #[]
  let mut traces : Array RunTrace := #[]
  let mut failed := 0
  for j in chosen do
    say s!"journey {j.slug}"
    let (trace, taken, timingRows) ← runJourney j backend (some shots.toString) "en" (some timingRef)
    traces := traces.push trace
    let secs := (Float.ofNat trace.endMs) / 1000
    let timingJson := Json.mkObj (timingRows.toList.map fun (op, n, total, longest, looks) =>
      (op, Json.mkObj [
        ("count", toJson n),
        ("ms", toJson total),
        ("longestMs", toJson longest),
        ("looks", toJson looks)
      ]))
    if trace.passed then
      say s!"journey {j.slug}: passed ({secs} s)"
      say s!"  driver: {timingSummary timingRows}"
      results := results.push (Json.mkObj [
        ("name", Json.str j.slug),
        ("passed", Json.bool true),
        ("seconds", toJson secs),
        ("screenshots", toJson taken),
        ("driver", timingJson)
      ])
    else
      failed := failed + 1
      let err := trace.failure.getD "unknown failure"
      say s!"journey {j.slug}: FAILED ({secs} s): {err}"
      say s!"  driver: {timingSummary timingRows}"
      results := results.push (Json.mkObj [
        ("name", Json.str j.slug),
        ("passed", Json.bool false),
        ("seconds", toJson secs),
        ("failure", Json.str err),
        ("screenshots", toJson taken),
        ("driver", timingJson)
      ])
      try
        backend.fail s!"journey {j.slug}: {err}"
        backend.lifecycle .terminate
      catch _ => pure ()
  try backend.endSession catch _ => pure ()
  if failed == 0 then
    IO.FS.writeFile (dir / "journeys.json") ((Json.arr results).pretty ++ "\n")
    IO.FS.writeFile (dir / "trace.json") ((tracesToJson traces).pretty ++ "\n")
    IO.FS.writeFile (dir / "trace.md") (renderMarkdown traces)
    say s!"journeys: wrote journeys.json, trace.json, trace.md to {dir}"
  else
    say s!"journeys: skipped writing journeys.json/trace.json/trace.md because {failed} journey(s) failed"
  say s!"journeys: {chosen.length - failed} passed, {failed} failed"
  return if failed == 0 then 0 else 1

end LeanNative.Journey
