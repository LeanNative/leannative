import Lean.Data.Json
import Std.Async

/-! # Journeys: an app's UI tests as Lean programs on the host

A journey is a Lean program that runs on the Mac, beside the simulator. It drives the app through the test
kit's driver (framework/native/testkit/LNDriver.m, one XCUITest that is the same for every app), and checks
what it sees against anything on the host: the app's own Lean code, a node, a file. Each UI step is one
command to the driver and one answer, so a step that cannot be done (an element that never appears, a
control that stays disabled) fails the journey with the driver's reason. A journey is written in the words on
screen, with `LeanNative.Journey.English`:

    open LeanNative LeanNative.Journey LeanNative.Journey.English

    def counting : Journey :=
      journey "Counting to two" "A person taps '+1' twice, and the count is the one the model gives."
        (slug := "counting")
      where
        step "Tapping '+1' twice shows 'Count: 2'" do
          launch
          click "+1" (times := 2)
          see s!"Count: {([Msg.inc, .inc].foldl (fun m msg => update msg m) app.init).count}"
          checkpoint "counted" "The counter reads 'Count: 2'"

    def main (args : List String) : IO UInt32 := Journey.main [counting] args

framework/native/ci/ui-tests runs an app's journeys when it is given `UI_JOURNEY`, the executable: it starts it
with the evidence directory, the executable listens on 127.0.0.1 and writes its port to `<dir>/driver-port`,
and `xcodebuild test` runs the driver alone, which connects to it. Each journey's result goes to
`<dir>/journeys.json` and the log; a failed journey is also an XCTest failure in the result bundle, with the
journey's message. Screenshots go to `<dir>/screenshots/<name>.png` and into the result bundle. A run whose
journeys all pass writes their living specification, `<dir>/SPEC.md` (`renderSpecMarkdown`).

Journeys run on the iOS Simulator only. What a person cannot do through the screen (make a capability fail, send
a malformed answer) is a unit test's, against the code that handles it. Not under Mac Catalyst: its test runner
is sandboxed, and whether it may connect to the host is untested. -/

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
  deriving Repr, BEq, Inhabited

def CheckpointRecord.toJson (c : CheckpointRecord) : Json :=
  Json.mkObj ([
    ("name", Json.str c.name),
    ("claim", Json.str c.claim),
    ("atMs", Lean.toJson c.atMs)
  ] ++ (if c.step.isEmpty then [] else [("step", Json.str c.step)]))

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
  /-- XCTest's driver, connected once -/
  link : Link
  /-- where `shot` writes its PNGs (the driver also attaches them to the test) -/
  screenshots : Option String
  /-- the screenshots the running journey has taken, for journeys.json -/
  taken : IO.Ref (Array String)
  /-- each command's count, total and longest time (ms) and the driver's looks (snapshots) for it in the running
  journey: where a journey's time goes -/
  timing : IO.Ref (Array (String × Nat × Nat × Nat × Nat))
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

/-- What a journey runs in: IO, with the driver. -/
abbrev UI := ReaderT Driver IO

/-- A line of the journey's output, flushed: ui-tests shows it in the CI log as it happens. -/
def say (line : String) : IO Unit := do
  let out ← IO.getStdout
  out.putStrLn line
  out.flush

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
    let l := d.link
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
reaches a far value in seconds rather than one tap per step. At its middle, or (x, y) points from its top left
corner, `offset` (a word of a long text, held to select it); the journey fails if that point is not on the screen. -/
def press (f : Find) (seconds : Float) (offset : Option (Float × Float) := none) : UI Unit :=
  discard <| request "press" ([("find", f.toJson), ("seconds", toJson seconds)] ++
    offset.toList.map fun (x, y) => ("at", Json.mkObj [("x", toJson x), ("y", toJson y)]))

/-- Presses the element (the same checks as `tap`) at the middle of its visible part and drags by `dx`, `dy` points
(down and right positive), slowly, holding a moment at the end before lifting: the content follows the finger and is
not flung on, so a list scrolls by about that distance, and a sheet pulled down by more than half its height closes.
Recorded as a step's action (`drag <element> by (dx, dy)`). -/
def drag (f : Find) (dx dy : Int) : UI Unit := do
  recordAction s!"drag {f.describe} by ({dx}, {dy})"
  discard <| request "drag" [("find", f.toJson), ("dx", toJson dx), ("dy", toJson dy)]

/-- The keys `pressKey` takes by name; any other key is one character. -/
def keyNames : List String := ["return", "escape", "tab", "space", "delete", "up", "down", "left", "right"]

/-- The modifiers `pressKey` takes. -/
def keyModifiers : List String := ["cmd", "shift", "alt", "ctrl"]

/-- A key as `Html.key` writes one (`"down"`, `"cmd+k"`, `"cmd+shift+n"`, `"cmd++"`, `"#"`, `"G"`): the key (one
character, or a name of `keyNames`) and its modifiers (of `keyModifiers`), in the order written. The modifiers and a
name are read in any case. A capital letter is its small one with shift, as the shell reads it and a keyboard types
it: `"G"` is `("g", ["shift"])`, and `"cmd+G"` is cmd-shift-G, not cmd-G. Any other character is itself, also one
typed with shift: `"#"` is `("#", [])`, which the driver types as the keys that make it (Shift-3 on a US keyboard). -/
def parseKey (spec : String) : Except String (String × List String) := do
  let (mods, name) :=
    if spec == "+" then ([], "+")
    else if spec.endsWith "++" then (((spec.dropEnd 2).toString.splitOn "+"), "+")
    else match (spec.splitOn "+").reverse with
      | name :: mods => (mods.reverse, name)
      | [] => ([], "")
  let mods := mods.map (·.toLower)
  if let some m := mods.find? (!keyModifiers.contains ·) then
    throw s!"{(Json.str spec).compress}: {(Json.str m).compress} is not a modifier ({", ".intercalate keyModifiers})"
  let small := name.toLower
  if keyNames.contains small then return (small, mods)
  unless name.length == 1 do
    throw s!"{(Json.str spec).compress} is not a key: one character, or {", ".intercalate keyNames}, after any modifiers joined with +"
  return (small, if small != name && !mods.contains "shift" then mods ++ ["shift"] else mods)

/-- Presses a key of the hardware keyboard, with its modifiers, as `Html.key` writes it: `pressKey "down"`,
`pressKey "cmd+k"`. It goes to whatever has the keyboard: a field being typed in takes a key with neither `cmd` nor
`ctrl` as text. A key that is not one fails the journey before anything is pressed. Recorded as a step's action
(`pressKey "cmd+k"`). -/
def pressKey (spec : String) : UI Unit := do
  let (name, mods) ← match parseKey spec with
    | .ok k => pure k
    | .error e => failure s!"pressKey {e}"
  recordAction s!"pressKey {(Json.str spec).compress}"
  discard <| request "key" [("key", Json.str name), ("modifiers", toJson mods)]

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

/-- The driver's description of `f`: its type, label, value, frame and children (`LNDriver.m`'s `describe`). -/
def describe (f : Find) : UI Json :=
  request "describe" [("find", f.toJson)]

/-- An element's frame on screen, in points from the screen's top left corner. -/
structure Rect where
  x : Float
  y : Float
  width : Float
  height : Float
  deriving Repr, BEq, Inhabited

@[inline] def Rect.ofXYWH (x y width height : Float) : Rect :=
  { x, y, width, height }

instance : ToString Rect := ⟨fun r => s!"\{\{{r.x}, {r.y}}, \{{r.width}, {r.height}}}"⟩

/-- `NSStringFromCGRect`'s text, `{{x, y}, {w, h}}`, as a `Rect`. -/
def Rect.parse (s : String) : Option Rect :=
  let nums := (s.split (fun c => c == '{' || c == '}' || c == ',')).toList.map (·.toString.trimAscii.toString)
    |>.filter (!·.isEmpty)
  match nums with
  | [xs, ys, ws, hs] =>
    let (okX, x) := parseFloat xs
    let (okY, y) := parseFloat ys
    let (okW, w) := parseFloat ws
    let (okH, h) := parseFloat hs
    if okX && okY && okW && okH then
      some { x, y, width := w, height := h }
    else
      none
  | _ => none
where
  /-- A decimal number as XCTest writes one (`-12.5`, `300`, `1e-05`): `(false, 0.0)` for anything else. -/
  parseFloat (t : String) : Bool × Float :=
    match Json.parse t with
    | .ok (.num n) => (true, n.toFloat)
    | _ => (false, 0.0)

/-- Where the element is now (`describe`'s frame), with no wait; none when it is not there. Its place in a list
says how far the list is scrolled, even when it is scrolled off the screen. -/
def frame (f : Find) : UI (Option Rect) := do
  let j ← describe f
  if !((j.getObjValAs? Bool "exists").toOption.getD false) then return none
  return (j.getObjValAs? String "frame").toOption.bind Rect.parse

/-- Whether the element has the keyboard's focus now (`describe`'s `focused`): false when it is not there. -/
def focused (f : Find) : UI Bool := do
  return ((← describe f).getObjValAs? Bool "focused").toOption.getD false

/-- Scrolls until the element can be tapped; whether it can. When it cannot, the log says why if the
driver does. -/
def scrollTo (f : Find) : UI Bool := do
  let j ← request "scroll" [("find", f.toJson)]
  let hittable ← bool j "hittable"
  if !hittable then
    if let .ok why := j.getObjValAs? String "why" then say s!"  {f.describe} cannot be tapped: {why}"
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

/-- A line in the journey's log and the test's. -/
def log (message : String) : UI Unit := do
  say s!"  {message}"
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

/-- The living specification: deterministic Markdown of the journeys a passing run executed (`<dir>/SPEC.md`, and
`--spec-out`'s path). -/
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
  specOut : Option System.FilePath := none
  positional : List String := []

private def parseCliOpts : List String → Except String CliOpts
  | [] => .ok {}
  | "--spec-out" :: out :: rest => do
    let o ← parseCliOpts rest
    return { o with specOut := some (System.FilePath.mk out) }
  | ["--spec-out"] => .error "--spec-out requires an output file path"
  | arg :: rest => do
    if arg.startsWith "--" then
      throw s!"{arg}: not an option (journeys run on the simulator, through framework/native/ci/ui-tests; a passing run writes SPEC.md, and --spec-out <path> a copy)"
    let o ← parseCliOpts rest
    return { o with positional := arg :: o.positional }

/-- An app's journey executable: `main := Journey.main [j₁, j₂, …] args`, run by framework/native/ci/ui-tests as
`<exe> [--spec-out <path>] [journey names…] <evidence dir>` (all of them when no name is given; UI_JOURNEY="<exe>
<name>" runs one). It listens on 127.0.0.1, writes the port to `<dir>/driver-port`, waits for the driver
(LEANNATIVE_DRIVER_WAIT seconds, default 3600: xcodebuild builds the tests first), runs the journeys in order (one
that fails is reported to the driver as a test failure, and the next still runs), and writes `<dir>/journeys.json`
(each journey's result, time and screenshots). 1 if any failed. A run whose journeys all passed also writes their
living specification (`renderSpecMarkdown`) to `<dir>/SPEC.md`, and to `<path>` when `--spec-out <path>` is given;
a failed run writes neither. -/
def main (journeys : List Journey) (args : List String) : IO UInt32 := do
  let opts ← match parseCliOpts args with
    | .ok o => pure o
    | .error err => IO.eprintln err; return 2
  let some dirStr := opts.positional.getLast?
    | IO.eprintln "usage: <journeys> [--spec-out <file>] [journey names…] <evidence directory>"; return 2
  let names := opts.positional.dropLast
  let matchesName (j : Journey) (n : String) : Bool := j.name == n || j.title == n
  let chosen := if names.isEmpty then journeys else journeys.filter fun j => names.any (matchesName j)
  if let some unknown := names.find? (fun n => !journeys.any (matchesName · n)) then
    IO.eprintln s!"no journey named {unknown}: {journeys.map (·.name)}"; return 2
  if let some driver ← IO.getEnv "LEANNATIVE_DRIVER" then
    unless driver.isEmpty || driver == "xctest" do
      IO.eprintln s!"LEANNATIVE_DRIVER: journeys run on the simulator's driver, xctest, not {driver}"; return 2
  let dir : System.FilePath := dirStr
  IO.FS.createDirAll dir
  let shots := dir / "screenshots"
  IO.FS.createDirAll shots
  let server ← TCP.Socket.Server.mk
  server.bind (.v4 { addr := Std.Net.IPv4Addr.ofParts 127 0 0 1, port := 0 })
  server.listen 1
  let port := (← server.getSockName).port
  -- written whole, then renamed: ui-tests reads it as soon as it exists
  IO.FS.writeFile (dir / "driver-port.tmp") s!"{port}\n"
  IO.FS.rename (dir / "driver-port.tmp") (dir / "driver-port")
  say s!"journeys: listening on 127.0.0.1:{port}"
  let waitSecs := ((← IO.getEnv "LEANNATIVE_DRIVER_WAIT").bind String.toNat?).getD 3600
  let .ok socket ← (accept server (waitSecs * 1000) "the driver (did xcodebuild run LNDriver/testDrive?)").toBaseIO
    | say s!"journeys: the driver did not connect within {waitSecs} s (did xcodebuild run LNDriver/testDrive? xcodebuild.log)"; return 1
  let d : Driver := { link := { socket, pending := ← IO.mkRef .empty }, screenshots := some shots.toString,
                      taken := ← IO.mkRef #[], timing := ← IO.mkRef #[], journeyStartMs := ← IO.mkRef 0,
                      steps := ← IO.mkRef #[], checkpoints := ← IO.mkRef #[], activeStep := ← IO.mkRef none,
                      topActions := ← IO.mkRef #[] }
  let mut results : Array Json := #[]
  let mut specEntries : Array (Journey × Array StepRecord × Array CheckpointRecord) := #[]
  let mut failed := 0
  for j in chosen do
    let header := if j.title == j.name then j.name else s!"{j.name} — {j.title}"
    say s!"journey {header}"
    d.taken.set #[]
    d.timing.set #[]
    d.steps.set #[]
    d.checkpoints.set #[]
    d.activeStep.set none
    d.topActions.set #[]
    let start ← IO.monoMsNow
    d.journeyStartMs.set start
    let outcome ← (j.run.run d).toBaseIO
    let secs := (Float.ofNat ((← IO.monoMsNow) - start)) / 1000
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
      say s!"journey {j.name}: passed ({secs} s)"
      say s!"  driver: {timingSummary timing}"
      results := results.push (Json.mkObj ([("name", Json.str j.name)] ++ storyFields ++
                                           [("passed", Json.bool true), ("seconds", toJson secs),
                                            ("screenshots", toJson (← d.taken.get)), ("driver", timingJson)]))
    | .error e =>
      failed := failed + 1
      say s!"journey {j.name}: FAILED ({secs} s): {e}"
      say s!"  driver: {timingSummary timing}"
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
  IO.FS.writeFile (dir / "journeys.json") ((Json.arr results).pretty ++ "\n")
  if failed == 0 then
    let specMd := renderSpecMarkdown specEntries
    let specPath := dir / "SPEC.md"
    IO.FS.writeFile specPath specMd
    if let some outPath := opts.specOut then
      if let some p := outPath.parent then
        if !p.toString.isEmpty then IO.FS.createDirAll p
      IO.FS.writeFile outPath specMd
      say s!"journeys: wrote living specification to {outPath}"
    else
      say s!"journeys: wrote living specification to {specPath}"
  say s!"journeys: {chosen.length - failed} passed, {failed} failed"
  return if failed == 0 then 0 else 1

end LeanNative.Journey
