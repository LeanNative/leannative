import Lean.Data.Json
import Std.Async
import LeanNative.Record

/-! # Journeys: an app's UI tests as Lean programs on the host

A journey is a Lean program that runs on the Mac, beside the simulator. It drives the app through the test
kit's driver (framework/native/testkit/LNDriver.m, one XCUITest that is the same for every app), and checks
what it sees against anything on the host: the app's own Lean code, a node, a file. Each UI step is one
command to the driver and one answer, so a step that cannot be done (an element that never appears, a
control that stays disabled) fails the journey with the driver's reason.

    def counts : Journey := ⟨"counts", do
      launch
      tap "inc"; tap "inc"
      waitUntil 5 "the count reaches 2" do return (← text "count") == "Count: 2"⟩

    def main := Journey.main [counts]

framework/native/ci/ui-tests runs an app's journeys when it is given `UI_JOURNEY`, the executable: it starts it
with the evidence directory, the executable listens on 127.0.0.1 and writes its port to `<dir>/driver-port`,
and `xcodebuild test` runs the driver alone, which connects to it. Each journey's result goes to
`<dir>/journeys.json` and the log; a failed journey is also an XCTest failure in the result bundle, with the
journey's message. Screenshots go to `<dir>/screenshots/<name>.png` and into the result bundle.

With `LEANNATIVE_DRIVER=wire` there is no simulator at all: the journeys executable runs the app itself, compiled
into it, as a child process answering from its view tree (LeanNative.Journey.Wire; the executable's `main` passes
the app as `wire`). A step costs a tree walk; what that does not test is the renderer and the shell.

Headless, each run of the app keeps a record of what it did (`Native.Recorder`, `LeanNative.Record`): the messages
`update` took and the commands `perform` was given, by tag when the app passed has `tagging` (`Native.Tagging`,
derived with `LeanNative.TagDeriving` in the journeys executable), the capabilities it asked for and the answers
that failed, and the element identifiers its views showed. `<dir>/coverage.json` adds them up, for each journey and
for all, with the messages and commands that never came; the log says how many came of how many. And there the
shell is the journey's, so a journey can have it fail (`failNext`): the next answers to a capability are the
system's failure, where the app must show it and go on.

Not under Mac Catalyst: its test runner is sandboxed, and whether it may connect to the host is untested. -/

namespace LeanNative.Journey
open Lean Std.Async

/-- An element on screen, as the driver finds it. A string is an accessibility identifier (`Html.identified`). -/
inductive Find where
  /-- the element with this identifier, of any type -/
  | id (identifier : String)
  /-- a tab bar button with this title (the sidebar's item under Mac Catalyst) -/
  | tab (title : String)
  /-- the shown alert's button with this label -/
  | alert (button : String)
  /-- a button with this label -/
  | button (label : String)
  /-- a text input with this visible label (falling back to placeholder or identifier) -/
  | field (label : String)
  /-- a toggle switch with this visible label (falling back to identifier) -/
  | toggle (label : String)
  /-- a picker with this visible label (falling back to identifier) -/
  | picker (label : String)
  /-- a `.labeled label value` row, reading its `value` (falling back to identifier) -/
  | labeled (label : String)
  /-- a navigation bar with this title -/
  | nav (title : String)
  /-- the navigation bar's first button: back -/
  | back
  /-- an element whose label (zero-width spaces removed) matches this regular expression (NSRegularExpression) -/
  | text (pattern : String)
  /-- `child` inside the element with this identifier: a stepper's `.button "Decrement"` or a duplicate row's control -/
  | inside (parent : String) (child : Find)
  deriving Repr, BEq, Inhabited

instance : Coe String Find := ⟨.id⟩

def Find.toJson : Find → Json
  | .id i => Json.mkObj [("id", Json.str i)]
  | .tab t => Json.mkObj [("tab", Json.str t)]
  | .alert b => Json.mkObj [("alert", Json.str b)]
  | .button l => Json.mkObj [("button", Json.str l)]
  | .field l => Json.mkObj [("field", Json.str l)]
  | .toggle l => Json.mkObj [("toggle", Json.str l)]
  | .picker l => Json.mkObj [("picker", Json.str l)]
  | .labeled l => Json.mkObj [("labeled", Json.str l)]
  | .nav t => Json.mkObj [("nav", Json.str t)]
  | .back => Json.mkObj [("back", Json.bool true)]
  | .text p => Json.mkObj [("text", Json.str p)]
  | .inside parent child => (child.toJson.setObjVal! "in" (Json.str parent))

/-- How a failure names the element. -/
def Find.describe : Find → String
  | .id i => i
  | .tab t => s!"the {t} tab"
  | .alert b => s!"the alert's {b}"
  | .button l => s!"the button {l}"
  | .field l => s!"the {l} field"
  | .toggle l => s!"the {l} toggle"
  | .picker l => s!"the {l} picker"
  | .labeled l => l
  | .nav t => s!"the {t} navigation bar"
  | .back => "the back button"
  | .text p => s!"a text matching {p}"
  | .inside parent child => s!"{child.describe} in {parent}"

/-- Who carries out the steps: XCTest's LNDriver, or the app itself, headless (LeanNative.Journey.Wire). -/
inductive Mode where
  | xctest
  | wire
  deriving BEq, Repr

/-- The app itself, for `Mode.wire`: `LeanNative.Journey.Wire.app myApp`. -/
structure WireApp where
  /-- Runs the app headless as the driver, connected to the host on this port, until the journey ends it. -/
  serve : UInt16 → IO Unit

/-- A connection to a driver. -/
structure Link where
  socket : TCP.Socket.Client
  /-- bytes received past the last answer read -/
  pending : IO.Ref ByteArray

/-- A visual QA checkpoint captured during a journey (`checkpoint name claim`). -/
structure CheckpointRecord where
  name : String
  claim : String
  atMs : Nat
  step : String := ""
  wireSnapshot : Option String := none
  visibleTexts : Array String := #[]
  deriving Repr, BEq, Inhabited

def CheckpointRecord.toJson (c : CheckpointRecord) : Json :=
  Json.mkObj ([
    ("name", Json.str c.name),
    ("claim", Json.str c.claim),
    ("atMs", Lean.toJson c.atMs)
  ] ++ (if c.step.isEmpty then [] else [("step", Json.str c.step)])
    ++ (match c.wireSnapshot with | some p => [("wireSnapshot", Json.str p)] | none => [])
    ++ (if c.visibleTexts.isEmpty then [] else [("visibleTexts", Lean.toJson c.visibleTexts)]))

/-- One structured English step inside a journey (`step "claim" do ...`). -/
structure StepRecord where
  title : String
  startMs : Nat
  endMs : Nat
  passed : Bool
  actions : Array String := #[]
  checkpoints : Array CheckpointRecord := #[]
  failure : Option String := none
  deriving Repr, BEq, Inhabited

def StepRecord.toJson (s : StepRecord) : Json :=
  Json.mkObj ([
    ("title", Json.str s.title),
    ("startMs", Lean.toJson s.startMs),
    ("endMs", Lean.toJson s.endMs),
    ("passed", Json.bool s.passed),
    ("actions", Lean.toJson s.actions),
    ("checkpoints", Json.arr (s.checkpoints.map CheckpointRecord.toJson))
  ] ++ (match s.failure with | some err => [("failure", Json.str err)] | none => []))

/-- An in-flight English `step` while its body runs. -/
structure ActiveStep where
  title : String
  startMs : Nat
  actions : Array String := #[]
  checkpoints : Array CheckpointRecord := #[]
  deriving Inhabited

/-- The connection to the driver. -/
structure Driver where
  mode : Mode
  /-- XCTest's driver, connected once; the headless app, connected again by each launch (none while it is not
  running) -/
  link : IO.Ref (Option Link)
  server : TCP.Socket.Server
  /-- `Mode.wire`: the running app's process, and where its files go -/
  child : IO.Ref (Option (IO.Process.Child {}))
  wireDir : Option String
  /-- where `shot` writes its PNGs (the driver also attaches them to the test) -/
  screenshots : Option String
  /-- the screenshots the running journey has taken, for journeys.json -/
  taken : IO.Ref (Array String)
  /-- each command's count, total and longest time (ms) and the driver's looks (snapshots) for it in the running
  journey: where a journey's time goes -/
  timing : IO.Ref (Array (String × Nat × Nat × Nat × Nat))
  /-- `Mode.wire`: the file the running app keeps its record in (`LEANNATIVE_COVERAGE`, `Native.Recorder`) -/
  recordFile : Option System.FilePath := none
  /-- what has been read of the running app's record, and what the running journey and all of them did -/
  readSoFar : IO.Ref Tally
  journeyTally : IO.Ref Tally
  totalTally : IO.Ref Tally
  /-- monotonic timestamp (`IO.monoMsNow`) when the current journey began -/
  journeyStartMs : IO.Ref Nat
  /-- structured English steps completed (or failed) in the current journey -/
  steps : IO.Ref (Array StepRecord)
  /-- visual QA checkpoints recorded in the current journey -/
  checkpoints : IO.Ref (Array CheckpointRecord)
  /-- the currently executing `step`, if any -/
  activeStep : IO.Ref (Option ActiveStep)
  /-- DSL actions executed outside any `step` -/
  topActions : IO.Ref (Array String)
  /-- when true (`--spec-stdout`), progress lines go to stderr so stdout carries pure Markdown -/
  logToStderr : Bool := false

/-- What a journey runs in: IO, with the driver. -/
abbrev UI := ReaderT Driver IO

/-- A line of the journey's output, flushed: ui-tests shows it in the CI log as it happens. -/
def say (line : String) : IO Unit := do
  let out ← IO.getStdout
  out.putStrLn line
  out.flush

def sayProgress (toStderr : Bool) (line : String) : IO Unit := do
  if toStderr then
    let err ← IO.getStderr
    err.putStrLn line
    err.flush
  else
    say line

/-- Records one executed DSL action in the current `step` (or at top level when outside a `step`). -/
def recordAction (action : String) : UI Unit := do
  let d ← read
  match ← d.activeStep.get with
  | some st => d.activeStep.set (some { st with actions := st.actions.push action })
  | none => d.topActions.modify (·.push action)

/-- Fails the journey with this message. -/
def failure (message : String) : IO α := throw (IO.userError message)

/-- A socket operation of Std's TCP (its `native` call), waited for on this thread; past `deadline`
(`IO.monoMsNow`), the journey fails with `late`. Not Std's `Async.block`: that finishes each operation with a
task in Lean's shared pool, and in Lean 4.35 a pool with one idle worker never runs a task queued just behind one
that never ends. native-demo's ticker was such a task, and the headless journeys hung in `send`. -/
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

private def newline? (b : ByteArray) : Option Nat := Id.run do
  for i in [0:b.size] do
    if b.get! i == 10 then return some i
  return none

/-- How long the host waits for an answer beyond the command's own timeout: a driver or app that stops answering
fails the journey in minutes, not at the CI job's limit. A cold launch on a busy simulator is the slowest answer
that is not a stall. -/
def answerMarginSecs : Nat := 300

/-- The driver's next line, by `deadline` (`IO.monoMsNow`). -/
private partial def readLine (d : Link) (deadline : Nat) : IO String := do
  let buf ← d.pending.get
  match newline? buf with
  | some i =>
    d.pending.set (buf.extract (i + 1) buf.size)
    match String.fromUTF8? (buf.extract 0 i) with
    | some s => return s
    | none => failure "the driver answered with bytes that are not UTF-8"
  | none =>
    let more ← awaitSocket (d.socket.native.recv? 65536) deadline
      "the driver stopped answering (the app or the UI test is stuck: see journey.log, xcodebuild.log)"
    match more with
    | some more => d.pending.set (buf ++ more); readLine d deadline
    | none => failure "the driver closed the connection (the UI test ended, or the app: see xcodebuild.log, journey.log)"

private def accept (server : TCP.Socket.Server) (waitMs : Nat) (who : String) : IO TCP.Socket.Client := do
  let deadline := (← IO.monoMsNow) + waitMs
  repeat
    if let some c ← server.tryAccept then return c
    if (← IO.monoMsNow) ≥ deadline then failure s!"{who} did not connect within {waitMs / 1000} s"
    IO.sleep 50
  failure "unreachable"

private def okJson : Json := Json.mkObj [("ok", true)]

/-- What the running app has recorded since it was last read, added to the journey's and the run's. -/
def takeRecord (d : Driver) : IO Unit := do
  let some file := d.recordFile | return
  unless ← file.pathExists do return
  let some j := (Json.parse (← IO.FS.readFile file)).toOption | return
  let now := Tally.ofJson j
  let fresh := now.sub (← d.readSoFar.get)
  d.readSoFar.set now
  d.journeyTally.modify (·.add fresh)
  d.totalTally.modify (·.add fresh)

/-- What the host does itself when the app runs headless (`Mode.wire`): launch (the journeys executable again, as
`--wire-app <port>`, with the environment asked for), terminate, end; none for what the app answers (`shot` and
`activate` among them). -/
private def wireAnswer (d : Driver) (dir : String) (op : String) (fields : List (String × Json)) : IO (Option Json) := do
  let field (k : String) := (fields.lookup k).getD Json.null
  let stop : IO Unit := do
    if let some c ← d.child.get then
      d.child.set none
      try c.kill catch _ => pure ()
      discard <| c.wait
      -- what it did, before the next launch starts a record of its own
      takeRecord d
      d.readSoFar.set {}
      if let some file := d.recordFile then
        try IO.FS.removeFile file catch _ => pure ()
    d.link.set none
  match op with
  | "launch" =>
    stop
    let env : Array (String × Option String) := match (field "env").getObj? with
      | .ok kvs => kvs.foldl (init := #[]) fun acc (k : String) (v : Json) =>
          match v.getStr? with | .ok s => acc.push (k, some s) | .error _ => acc
      | .error _ => #[]
    let port := (← d.server.getSockName).port
    IO.FS.createDirAll dir
    let env := match d.recordFile with
      | some file => env.push ("LEANNATIVE_COVERAGE", some file.toString)
      | none => env
    let child ← IO.Process.spawn { cmd := (← IO.appPath).toString, args := #["--wire-app", s!"{port}"],
                                   env := env.push ("LEANNATIVE_WIRE_DIR", some dir) }
    d.child.set (some child)
    let socket ← accept d.server 60000 "the app (LeanNative.Journey.Wire.serve)"
    d.link.set (some { socket, pending := ← IO.mkRef .empty })
    return some okJson
  | "terminate" => stop; return some okJson
  | "end" => if (← d.link.get).isNone then return some okJson else return none
  | _ => return none

/-- `ms` more spent on `op`, and `looks` more snapshots, in the running journey's timing. -/
private def timed (d : Driver) (op : String) (ms looks : Nat) : IO Unit :=
  d.timing.modify fun rows =>
    match rows.findIdx? (·.1 == op) with
    | some i => let (o, n, total, longest, l) := rows[i]!; rows.set! i (o, n + 1, total + ms, max longest ms, l + looks)
    | none => rows.push (op, 1, ms, ms, looks)

/-- The journey's timing, longest total first: `tap 12× 34.1 s (longest 6.2, 31 looks)`. -/
def timingSummary (rows : Array (String × Nat × Nat × Nat × Nat)) : String :=
  let sorted := rows.qsort fun a b => a.2.2.1 > b.2.2.1
  let secs (ms : Nat) : String := s!"{ms / 1000}.{(ms % 1000) / 100}"
  ", ".intercalate (sorted.toList.map fun (op, n, total, longest, looks) =>
    s!"{op} {n}× {secs total} s (longest {secs longest}{if looks > 0 then s!", {looks} looks" else ""})")

/-- One command to the driver and its answer; a refusal (`ok: false`) fails the journey with the driver's reason. -/
def request (op : String) (fields : List (String × Json) := []) : UI Json := do
  let d ← read
  let start ← IO.monoMsNow
  let answer ← go d
  timed d op ((← IO.monoMsNow) - start) ((answer.getObjValAs? Nat "snapshots").toOption.getD 0)
  return answer
where
  go (d : Driver) : IO Json := do
    if let some dir := d.wireDir then
      if let some j ← wireAnswer d dir op fields then return j
    let some l ← d.link.get | failure s!"{op}: the app is not running (launch it first)"
    let line := (Json.mkObj (("op", Json.str op) :: fields)).compress ++ "\n"
    awaitSocket (l.socket.native.send #[line.toUTF8])
    let within := match fields.lookup "timeout" with
      | some j => ((fromJson? j : Except String Float).toOption.getD 0).ceil.toUInt64.toNat
      | none => 0
    let answer ← readLine l ((← IO.monoMsNow) + (within + answerMarginSecs) * 1000)
    let .ok j := Json.parse answer | failure s!"the driver's answer is not JSON: {answer}"
    if j.getObjValAs? Bool "ok" matches .ok true then return j
    failure ((j.getObjValAs? String "error").toOption.getD s!"{op} refused: {answer}")

private def seconds (s : Float) : Json := toJson s

/-- A boolean of the driver's answer; any other value fails the journey (never read as false). -/
private def bool (j : Json) (key : String) : IO Bool :=
  match j.getObjValAs? Bool key with
  | .ok b => pure b
  | .error _ => failure s!"the driver's answer has no boolean {key}: {j.compress}"

/-- Host environment variables automatically forwarded to the launched app when present and not
overridden by the caller's `env`. `LEAN_COV_DEFER_INIT` is intentionally excluded because iOS apps
have no Lean `main` calling `leancov_arm()`. -/
def forwardedEnvKeys : List String := ["LEAN_COV_FILE", "LEAN_COV_SITES"]

/-- Merges `forwarded` host environment entries into `callerEnv` without overriding keys the caller
already supplied or inserting empty values. -/
def mergeForwardedEnv (callerEnv : List (String × String)) (forwarded : List (String × String)) :
    List (String × String) :=
  let extras := forwarded.filter fun (k, v) =>
    !v.isEmpty && !callerEnv.any (·.1 == k)
  callerEnv ++ extras

/-- Effective launch environment: the caller's `env` plus any non-empty `forwardedEnvKeys` from the
host process environment not already present in `env`. Relative `LEAN_COV_FILE` paths are resolved
against the host working directory so an iOS Simulator app writes to the expected host path. -/
def effectiveLaunchEnv (callerEnv : List (String × String)) : IO (List (String × String)) := do
  let mut forwarded : List (String × String) := []
  for k in forwardedEnvKeys do
    if let some v ← IO.getEnv k then
      if !v.isEmpty then
        let v ←
          if k == "LEAN_COV_FILE" then
            let p : System.FilePath := v
            if p.isAbsolute then pure v
            else pure ((← IO.currentDir) / p).toString
          else
            pure v
        forwarded := forwarded ++ [(k, v)]
  return mergeForwardedEnv callerEnv forwarded

/-- The app, launched again (any running instance terminated first) with this environment. Non-empty
`LEAN_COV_FILE` and `LEAN_COV_SITES` from the host environment are forwarded automatically unless
already present in `env`. -/
def launch (env : List (String × String) := []) : UI Unit := do
  recordAction (if env.isEmpty then "launch" else s!"launch ({env.length} env)")
  let fullEnv ← effectiveLaunchEnv env
  discard <| request "launch" [("env", Json.mkObj (fullEnv.map fun (k, v) => (k, Json.str v)))]

/-- Whether the element appears within `within` seconds (0: whether it is there now). -/
def exists? (f : Find) (within : Float := 0) : UI Bool := do
  bool (← request "exists" [("find", f.toJson), ("timeout", seconds within)]) "exists"

/-- Waits for the element; the journey fails if it does not appear within `within` seconds. -/
def waitFor (f : Find) (within : Float := 20) : UI Unit := do
  unless ← exists? f within do failure s!"{f.describe} does not appear within {within} s"

/-- Whether the element is absent, or disappears within `within` seconds. -/
def gone? (f : Find) (within : Float := 0) : UI Bool := do
  bool (← request "gone" [("find", f.toJson), ("timeout", seconds within)]) "gone"

/-- The journey fails if the element is there after `within` seconds. -/
def expectGone (f : Find) (within : Float := 1) : UI Unit := do
  unless ← gone? f within do failure s!"{f.describe} is still there after {within} s"

/-- Taps (clicks, on the Mac) the element once it appears, is scrolled into view and is enabled; the journey fails
if it never is (the test kit's checks: LNTest.h). `times`: that many taps, the checks made before the first (a
stepper's steps). -/
def tap (f : Find) (times : Nat := 1) : UI Unit :=
  discard <| request "tap" ([("find", f.toJson)] ++ if times > 1 then [("times", toJson times)] else [])

/-- Holds the element down for `seconds` (the same checks as `tap`): a stepper's button repeats while held, which
reaches a far value in seconds rather than one tap per step. -/
def press (f : Find) (seconds : Float) : UI Unit :=
  discard <| request "press" [("find", f.toJson), ("seconds", toJson seconds)]

/-- Replaces the text of this field (the same checks as `tap`), then closes the keyboard. -/
def type (f : Find) (text : String) : UI Unit := discard <| request "type" [("find", f.toJson), ("text", Json.str text)]

/-- The element's label (or value), without the zero-width spaces the shell puts into long words; waits up to
`within` seconds for it to appear. -/
def text (f : Find) (within : Float := 20) : UI String := do
  let j ← request "text" [("find", f.toJson), ("timeout", seconds within)]
  return (j.getObjValAs? String "text").toOption.getD ""

/-- The element now: whether it exists, is enabled and can be tapped. -/
structure State where
  present : Bool
  enabled : Bool
  hittable : Bool
  deriving Repr

def state (f : Find) : UI State := do
  let j ← request "state" [("find", f.toJson)]
  return { present := ← bool j "exists", enabled := ← bool j "enabled", hittable := ← bool j "hittable" }

/-- Raw driver description of `f` (its node JSON in `Mode.wire`; its type, label, and value in `Mode.xctest`). -/
def describe (f : Find) : UI Json :=
  request "describe" [("find", f.toJson)]

/-- Scrolls until the element can be tapped; whether it can. When it cannot, the log says why if the
driver does. -/
def scrollTo (f : Find) : UI Bool := do
  let j ← request "scroll" [("find", f.toJson)]
  let hittable ← bool j "hittable"
  if !hittable then
    if let .ok why := j.getObjValAs? String "why" then sayProgress (← read).logToStderr s!"  {f.describe} cannot be tapped: {why}"
  return hittable

/-- A screenshot, attached to the test as `name` and written to the screenshots directory as `<name>.png`. -/
def shot (name : String) : UI Unit := do
  let dir := (← read).screenshots
  discard <| request "shot" ([("name", Json.str name)] ++ dir.toList.map fun d => ("directory", Json.str d))
  (← read).taken.modify (·.push name)

/-- (iOS) The Home button: the app goes to the background. -/
def home : UI Unit := do
  recordAction "home"
  discard <| request "home"

/-- The app brought back to the foreground. -/
def activate : UI Unit := do
  recordAction "activate"
  discard <| request "activate"

/-- Whether the app runs headless (`LEANNATIVE_DRIVER=wire`), where the shell is the journey's own. -/
def headless : UI Bool := do return (← read).mode == .wire

/-- (headless) The next `times` answers to the capability `cap` (a name, or a family ending in a dot,
`cloudkit.`) fail: with `answer`, or as the system fails it (`Wire.Fault.defaultAnswer`: a locked device's Keychain,
a cancelled authentication, no network). `when`: only requests whose arguments have these fields (`"*"`: with
any value), so a read the app makes in the background does not take the failure meant for the one the journey
causes. Then the shell answers as before. A relaunch forgets what is not spent. In a simulator the shell is the
real one: the journey fails, saying so. -/
def failNext (cap : String) (times : Nat := 1) (answer : Option Json := none) («when» : List (String × Json) := []) :
    UI Unit := do
  unless ← headless do failure s!"failNext {cap}: capabilities fail only headless (LEANNATIVE_DRIVER=wire)"
  recordAction s!"failNext {(Json.str cap).compress}"
  discard <| request "fault" ([("cap", Json.str cap), ("times", toJson times)] ++ answer.toList.map (("answer", ·)) ++
    (if «when».isEmpty then [] else [("when", Json.mkObj «when»)]))

/-- A line in the journey's log and the test's. -/
def log (message : String) : UI Unit := do
  sayProgress (← read).logToStderr s!"  {message}"
  discard <| request "log" [("message", Json.str message)]

def pause (secs : Float) : UI Unit := IO.sleep (secs * 1000).toUInt32

/-- Checks `check` every `every` seconds until it holds; the journey fails, saying `what`, if it does not within
`within` seconds. -/
def waitUntil (within : Float) (what : String) (check : UI Bool) (every : Float := 0.5) : UI Unit := do
  let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
  repeat
    if ← check then return
    if (← IO.monoMsNow) ≥ deadline then
      if ← check then return
      failure s!"{what}: not within {within} s"
    pause every

def expect (ok : Bool) (message : String) : UI Unit := unless ok do failure message

def expectEq [BEq α] [ToString α] (what : String) (actual expected : α) : UI Unit :=
  unless actual == expected do failure s!"{what}: {actual}, expected {expected}"

/-- `s` as a regular expression matching itself (NSRegularExpression's metacharacters escaped). -/
def escapeRegex (s : String) : String :=
  s.foldl (fun acc c => if "\\^$.|?*+()[]{}".contains c then acc.push '\\' |>.push c else acc.push c) ""

/-- A text that begins with `prefix`. -/
def Find.beginning (pfx : String) : Find := .text ("^" ++ escapeRegex pfx)

/-- The digits of a text as a number ("1,000,000 sats" is 1000000); none when there are none. -/
def digits (s : String) : Option Nat :=
  let ds := s.toList.filter Char.isDigit
  if ds.isEmpty then none else some (ds.foldl (fun n c => n * 10 + (c.toNat - '0'.toNat)) 0)

end LeanNative.Journey

/-- Optional English title and story attached to a `Journey` while preserving the 2-argument `⟨name, run⟩`
constructor. -/
class LeanNative.Journey.JourneyInfo where
  title? : Option String := none
  story : String := ""

instance : LeanNative.Journey.JourneyInfo := {}

/-- A named UI journey. -/
structure LeanNative.Journey where
  name : String
  run : LeanNative.Journey.UI Unit
  [info : LeanNative.Journey.JourneyInfo]

instance : Inhabited LeanNative.Journey := ⟨⟨"", pure ()⟩⟩

def LeanNative.Journey.title (j : LeanNative.Journey) : String :=
  j.info.title?.getD j.name

def LeanNative.Journey.story (j : LeanNative.Journey) : String :=
  j.info.story

namespace LeanNative.Journey
open Lean Std.Async

/-- `<dir>/coverage.json`: what the journeys did together (`total`, a `Tally`), the messages and commands that
never came (`neverMsgs`, `neverCmds`: the app's lists less what came), and which each journey sent and ran. And a
line for the log. -/
def writeCoverage (dir : System.FilePath) (total : Tally) (each : Array (String × Tally)) (toStderr : Bool := false) : IO Unit := do
  let names (m : Std.HashMap String Nat) : Json := toJson ((m.toArray.map (·.1)).qsort (· < ·))
  let perJourney := Json.mkObj (each.toList.map fun (name, t) =>
    (name, Json.mkObj [("msgs", names t.msgs), ("cmds", names t.cmds), ("caps", names t.caps)]))
  let j := Json.mkObj [("total", total.toJson), ("neverMsgs", toJson (Tally.never total.allMsgs total.msgs)),
                       ("neverCmds", toJson (Tally.never total.allCmds total.cmds)), ("journeys", perJourney)]
  IO.FS.writeFile (dir / "coverage.json") (j.pretty ++ "\n")
  sayProgress toStderr s!"journeys: the app took {total.summary} (coverage.json)"

/-- Deterministic living specification Markdown generated from executed journeys (`--spec` / `--spec-out`). -/
def renderSpecMarkdown (entries : Array (Journey × Array StepRecord × Array CheckpointRecord)) : String := Id.run do
  let mut lines : Array String := #["# Living Specification", ""]
  let mut idx := 0
  for (j, steps, cps) in entries do
    idx := idx + 1
    let heading := if entries.size > 1 then s!"## {idx}. {j.title}" else s!"## {j.title}"
    lines := lines.push heading
    lines := lines.push ""
    let story := j.story.trimAscii.toString
    if !story.isEmpty then
      lines := lines.push story
      lines := lines.push ""
    if !steps.isEmpty then
      lines := lines.push "### Steps"
      lines := lines.push ""
      for s in steps do
        let mark := if s.passed then "✓" else "✗"
        lines := lines.push s!"- {mark} {s.title}"
      lines := lines.push ""
    if !cps.isEmpty then
      lines := lines.push "### Visual Checkpoints"
      lines := lines.push ""
      for cp in cps do
        lines := lines.push s!"- `{cp.name}` — {cp.claim}"
      lines := lines.push ""
  while lines.back? == some "" do
    lines := lines.pop
  return "\n".intercalate lines.toList ++ "\n"

private structure CliOpts where
  specMode : Bool := false
  specStdout : Bool := false
  specOut : Option System.FilePath := none
  forceWire : Bool := false
  positional : List String := []

private def parseCliOpts : List String → Except String CliOpts
  | [] => .ok {}
  | "--spec" :: rest => do
    let o ← parseCliOpts rest
    return { o with specMode := true }
  | "--spec-stdout" :: rest => do
    let o ← parseCliOpts rest
    return { o with specMode := true, specStdout := true }
  | "--spec-out" :: out :: rest => do
    let o ← parseCliOpts rest
    return { o with specMode := true, specOut := some (System.FilePath.mk out) }
  | ["--spec-out"] => .error "--spec-out requires an output file path"
  | "--wire" :: rest => do
    let o ← parseCliOpts rest
    return { o with forceWire := true }
  | arg :: rest => do
    let o ← parseCliOpts rest
    return { o with positional := arg :: o.positional }

/-- An app's journey executable: `main := Journey.main [j₁, j₂, …] args (wire := some (Wire.app app))`, run by framework/native/ci/ui-tests as
`<exe> [journey names…] <evidence dir>` (all of them when no name is given; UI_JOURNEY="<exe> <name>" runs one). It listens on 127.0.0.1, writes the
port to `<dir>/driver-port`, waits for the driver (LEANNATIVE_DRIVER_WAIT seconds, default 3600: xcodebuild
builds the tests first), runs the journeys in order (one that fails is reported to the driver as a test failure,
and the next still runs), and writes `<dir>/journeys.json` (each journey's result, time and screenshots). 1 if any failed.
With `LEANNATIVE_DRIVER=wire` (and `wire` given) the app runs headless in a child of this executable
(`<exe> --wire-app <port>`, which this `main` answers by serving the app), and then writes `<dir>/coverage.json`
too, from the record each run of the app kept.
Passing simulator runs (`Mode.xctest`) also write deterministic Markdown to `<dir>/SPEC.md` alongside
`journeys.json` (and to `<path>` when `--spec-out <path>` is passed). With `--spec` (and optional
`--spec-out <path>` / `--spec-stdout`), runs headless (`Mode.wire` when `wire` is given and
`LEANNATIVE_DRIVER` is unset) and writes the same Markdown to `<dir>/SPEC.md` (and `<path>` when
`--spec-out` is passed). -/
def main (journeys : List Journey) (args : List String) (wire : Option WireApp := none) : IO UInt32 := do
  if let ["--wire-app", port] := args then
    match wire, port.toNat? with
    | some w, some p => w.serve p.toUInt16; return 0
    | none, _ => IO.eprintln "--wire-app: this executable's journeys were given no app (Journey.main's wire)"; return 2
    | _, none => IO.eprintln s!"--wire-app: not a port: {port}"; return 2
  let opts ← match parseCliOpts args with
    | .ok o => pure o
    | .error err => IO.eprintln err; return 2
  let toStderr := opts.specStdout
  let (dirStr, names) ← match opts.positional.getLast? with
    | some d => pure (d, opts.positional.dropLast)
    | none =>
      if opts.specMode then
        let tmp := s!"/tmp/leannative-spec-{← IO.monoMsNow}"
        pure (tmp, [])
      else
        IO.eprintln "usage: <journeys> [--spec] [--spec-out <file>] [journey names…] <evidence directory>"
        return 2
  let matchesName (j : Journey) (n : String) : Bool := j.name == n || j.title == n
  let chosen := if names.isEmpty then journeys else journeys.filter fun j => names.any (matchesName j)
  if let some unknown := names.find? (fun n => !journeys.any (matchesName · n)) then
    IO.eprintln s!"no journey named {unknown}: {journeys.map (·.name)}"; return 2
  let dir : System.FilePath := dirStr
  IO.FS.createDirAll dir
  let shots := dir / "screenshots"
  IO.FS.createDirAll shots
  let server ← TCP.Socket.Server.mk
  server.bind (.v4 { addr := Std.Net.IPv4Addr.ofParts 127 0 0 1, port := 0 })
  server.listen 1
  let port := (← server.getSockName).port
  let envDriver ← IO.getEnv "LEANNATIVE_DRIVER"
  let driver :=
    if opts.forceWire || (opts.specMode && wire.isSome && envDriver.isNone) then "wire"
    else envDriver.getD "xctest"
  let wireDir ← if driver == "wire" then
      if wire.isNone then IO.eprintln "LEANNATIVE_DRIVER=wire: this executable's journeys were given no app (Journey.main's wire)"; return 2
      pure (some (dir / "wire").toString)
    else pure none
  unless driver == "xctest" || driver == "wire" do
    IO.eprintln s!"LEANNATIVE_DRIVER: xctest or wire, not {driver}"; return 2
  let link ← IO.mkRef none
  if wireDir.isNone then
    -- written whole, then renamed: ui-tests reads it as soon as it exists
    IO.FS.writeFile (dir / "driver-port.tmp") s!"{port}\n"
    IO.FS.rename (dir / "driver-port.tmp") (dir / "driver-port")
    sayProgress toStderr s!"journeys: listening on 127.0.0.1:{port}"
    let waitSecs := ((← IO.getEnv "LEANNATIVE_DRIVER_WAIT").bind String.toNat?).getD 3600
    let .ok socket ← (accept server (waitSecs * 1000) "the driver (did xcodebuild run LNDriver/testDrive?)").toBaseIO
      | sayProgress toStderr s!"journeys: the driver did not connect within {waitSecs} s (did xcodebuild run LNDriver/testDrive? xcodebuild.log)"; return 1
    link.set (some { socket, pending := ← IO.mkRef .empty })
  else
    sayProgress toStderr s!"journeys: the app itself, headless, on 127.0.0.1:{port}"
  let d : Driver := { mode := if wireDir.isSome then .wire else .xctest, link, server,
                      child := ← IO.mkRef none, wireDir, screenshots := some shots.toString, taken := ← IO.mkRef #[],
                      timing := ← IO.mkRef #[],
                      recordFile := wireDir.map fun w => (w : System.FilePath) / "record.json",
                      readSoFar := ← IO.mkRef {}, journeyTally := ← IO.mkRef {}, totalTally := ← IO.mkRef {},
                      journeyStartMs := ← IO.mkRef 0, steps := ← IO.mkRef #[], checkpoints := ← IO.mkRef #[],
                      activeStep := ← IO.mkRef none, topActions := ← IO.mkRef #[], logToStderr := toStderr }
  let mut tallies : Array (String × Tally) := #[]
  let mut results : Array Json := #[]
  let mut specEntries : Array (Journey × Array StepRecord × Array CheckpointRecord) := #[]
  let mut failed := 0
  for j in chosen do
    let header := if j.title == j.name then j.name else s!"{j.name} — {j.title}"
    sayProgress toStderr s!"journey {header}"
    d.taken.set #[]
    d.timing.set #[]
    d.journeyTally.set {}
    d.steps.set #[]
    d.checkpoints.set #[]
    d.activeStep.set none
    d.topActions.set #[]
    let start ← IO.monoMsNow
    d.journeyStartMs.set start
    let outcome ← (j.run.run d).toBaseIO
    let secs := (Float.ofNat ((← IO.monoMsNow) - start)) / 1000
    takeRecord d
    tallies := tallies.push (j.name, ← d.journeyTally.get)
    let timing ← d.timing.get
    let steps ← d.steps.get
    let checkpoints ← d.checkpoints.get
    let topActions ← d.topActions.get
    specEntries := specEntries.push (j, steps, checkpoints)
    -- where the time went: each command's count, total and longest, for journeys.json and the log
    let timingJson := Json.mkObj (timing.toList.map fun (op, n, total, longest, looks) =>
      (op, Json.mkObj [("count", toJson n), ("ms", toJson total), ("longestMs", toJson longest), ("looks", toJson looks)]))
    let storyFields : List (String × Json) :=
      [("title", Json.str j.title)] ++
      (if j.story.isEmpty then [] else [("story", Json.str j.story)]) ++
      [("steps", Json.arr (steps.map StepRecord.toJson)),
       ("checkpoints", Json.arr (checkpoints.map CheckpointRecord.toJson))] ++
      (if topActions.isEmpty then [] else [("actions", toJson topActions)])
    match outcome with
    | .ok () =>
      sayProgress toStderr s!"journey {j.name}: passed ({secs} s)"
      sayProgress toStderr s!"  driver: {timingSummary timing}"
      results := results.push (Json.mkObj ([("name", Json.str j.name)] ++ storyFields ++
                                           [("passed", Json.bool true), ("seconds", toJson secs),
                                            ("screenshots", toJson (← d.taken.get)), ("driver", timingJson)]))
    | .error e =>
      failed := failed + 1
      sayProgress toStderr s!"journey {j.name}: FAILED ({secs} s): {e}"
      sayProgress toStderr s!"  driver: {timingSummary timing}"
      results := results.push (Json.mkObj ([("name", Json.str j.name)] ++ storyFields ++
                                           [("passed", Json.bool false), ("seconds", toJson secs),
                                            ("failure", Json.str (toString e)), ("screenshots", toJson (← d.taken.get)),
                                            ("driver", timingJson)]))
      -- the failure into the result bundle, and the app stopped for the next journey; the connection may be gone
      try
        discard <| (request "fail" [("message", Json.str s!"journey {j.name}: {e}")]).run d
        discard <| (request "terminate").run d
      catch _ => pure ()
  try discard <| (request "end").run d catch _ => pure ()
  if let some c ← d.child.get then
    try c.kill catch _ => pure ()
    discard <| c.wait
    takeRecord d
  IO.FS.writeFile (dir / "journeys.json") ((Json.arr results).pretty ++ "\n")
  if d.recordFile.isSome then writeCoverage dir (← d.totalTally.get) tallies toStderr
  if (d.mode == .xctest && failed == 0) || (d.mode == .wire && opts.specMode) then
    let specMd := renderSpecMarkdown specEntries
    let specPath := dir / "SPEC.md"
    IO.FS.writeFile specPath specMd
    if let some outPath := opts.specOut then
      if let some p := outPath.parent then
        if !p.toString.isEmpty then IO.FS.createDirAll p
      IO.FS.writeFile outPath specMd
      sayProgress toStderr s!"journeys: wrote living specification to {outPath}"
    else
      sayProgress toStderr s!"journeys: wrote living specification to {specPath}"
    if opts.specStdout then
      let out ← IO.getStdout
      out.putStr specMd
      out.flush
  sayProgress toStderr s!"journeys: {chosen.length - failed} passed, {failed} failed"
  return if failed == 0 then 0 else 1

end LeanNative.Journey
