import LeanNative.Html
import LeanNative.Journey
import LeanNative.Journey.English
import LeanNative.Journey.Regex
import LeanNativeShell.Render

/-! # The English journey DSL against a stand-in for the simulator's driver, VoiceOver labels, and SPEC.md

Journeys run on the iOS Simulator only, through the test kit's driver (`LNDriver.m`). Here this executable runs its
own journeys as `Journey.main` does under `ui-tests`, and the test itself is the driver: it reads each command the
journeys send and answers it as `LNDriver.m` would for a small vault form (`screen`), a stand-in with no UIKit in it.
That checks, with no simulator:

* `journey "Title" "Story" where` and `(slug := ...)` metadata, while `⟨"legacy", do ...⟩` stays intact;
* `step "Claim" do`, action recording (without `checkpoint` disguising hollow steps), and step-prefixed
  actual-vs-expected error diagnostics;
* `enter ... into ...`, `click` / `tapButton`, `turnOn` / `turnOff` (idempotent via `describe`, and failing
  explicitly when a toggle never changes state), `choose ... from ...`, `see ... is ...`, `see ...`, `seeNo`,
  `isEnabled` / `isDisabled`, `Find.inside`, and the commands each sends;
* a driver's refusal failing its step with the driver's reason;
* `checkpoint` recording `{ name, claim, atMs, step }` in `journeys.json` while keeping top-level `"screenshots"`
  compatible with `export-evidence`;
* `SPEC.md` from a passing run, byte for byte, in the evidence directory and at `--spec-out`, and none from a
  failing run; `renderSpecMarkdown` itself;
* `launch` forwarding the host's LeanCov variables; the options `Journey.main` no longer takes refused;
* `themedCheckpoint` on light and dark simulators against a stand-in `simctl`, and without
  `LEANNATIVE_SIMULATOR_UDID`;
* `drag` and `pressKey`: the commands they send, the actions they record, `parseKey`'s notation (`Html.key`'s), a
  key that is not one refused before anything is pressed, and `frame` / `focused` read from `describe`;
* `LeanNativeShell`'s per-node Grammar/Render AST VoiceOver properties (`isAccessibilityElement`,
  `accessibilityLabel`, `accessibilityValue`). -/

namespace LeanNativeTest.English
open Lean LeanNative LeanNative.Journey LeanNative.Journey.English

initialize failures : IO.Ref Nat ← IO.mkRef 0

def check (name : String) (ok : Bool) (detail : String := "") : IO Unit := do
  if ok then
    IO.println s!"ok   {name}"
  else
    IO.println s!"FAIL {name}{if detail.isEmpty then "" else s!": {detail}"}"
    failures.modify (· + 1)

/-! ## The stand-in driver's app: a vault form -/

def feeOptions : List String := ["Standard", "Fast", "Urgent"]

/-- The vault form's state, as the stand-in driver keeps it between commands. -/
structure Vault where
  vault : String := ""
  amount : String := ""
  autoBackup : Bool := false
  fee : Nat := 0
  pickerOpen : Bool := false
  submitted : Bool := false
  deriving Inhabited

/-- One element on the stand-in's screen, as XCTest would find it: its kind, its label, its value, and the
identified row it is in (`Find.inside`). -/
structure El where
  kind : String
  label : String
  value : String := ""
  enabled : Bool := true
  row : Option String := none
  deriving Inhabited

/-- What a person would see of the form. -/
def screen (m : Vault) : Array El :=
  let ready := !m.vault.trimAscii.isEmpty && !m.amount.trimAscii.isEmpty
  #[ { kind := "text", label := "Test Vault" }
   , { kind := "field", label := "Vault name", value := m.vault }
   , { kind := "field", label := "Budget in sats", value := m.amount }
   , { kind := "toggle", label := "Auto backup", value := if m.autoBackup then "1" else "0" }
   , { kind := "toggle", label := "Stuck off", value := "0" }
   , { kind := "toggle", label := "Stuck on", value := "1" }
   , { kind := "picker", label := "Fee", value := feeOptions[m.fee]! } ]
  ++ (if m.pickerOpen then (feeOptions.map fun o => ({ kind := "option", label := o } : El)).toArray else #[])
  ++ #[ { kind := "button", label := "Create vault", enabled := ready }
      , { kind := "labeled", label := "Window spend", value := if m.submitted then s!"{m.amount} of 250" else "0 of 250" }
      , { kind := "labeled", label := "Backup state", value := if m.autoBackup then "Enabled" else "Off" }
      , { kind := "labeled", label := "Selected fee", value := feeOptions[m.fee]! }
      , { kind := "labeled", label := "Slot", value := "Alpha", row := some "row-a" }
      , { kind := "labeled", label := "Slot", value := "Beta", row := some "row-b" } ]
  ++ (if m.submitted then #[{ kind := "text", label := "Vault ready for co-signing" },
                            { kind := "button", label := "Reset" }] else #[])

/-- Whether `el` is what the driver command's `find` names (`Find.toJson`), as `LNDriver.m` finds it. -/
def matchesFind (el : El) (find : Json) : Bool := Id.run do
  let str (k : String) := (find.getObjValAs? String k).toOption
  if let some r := str "in" then
    if el.row != some r then return false
  if let some l := str "button" then return (el.kind == "button" || el.kind == "option") && el.label == l
  if let some l := str "field" then return el.kind == "field" && el.label == l
  if let some l := str "toggle" then return el.kind == "toggle" && el.label == l
  if let some l := str "picker" then return el.kind == "picker" && el.label == l
  if let some l := str "labeled" then return el.kind == "labeled" && el.label == l
  if let some p := str "text" then
    return [el.label, el.value].any fun t => !t.isEmpty && (Regex.matches? p t).toOption == some true
  return false

/-- The form after a tap on `el`. "Stuck off" and "Stuck on" never change. -/
def tapped (m : Vault) (el : El) : Vault :=
  match el.kind, el.label with
  | "button", "Create vault" => { m with submitted := true }
  | "button", "Reset" => {}
  | "toggle", "Auto backup" => { m with autoBackup := !m.autoBackup }
  | "picker", "Fee" => { m with pickerOpen := true }
  | "option", o => { m with fee := (feeOptions.findIdx? (· == o)).getD m.fee, pickerOpen := false }
  | _, _ => m

/-- The stand-in's answer to one command, as `LNDriver.m` answers it (`{"ok": true, …}` or a refusal). -/
def standIn (state : IO.Ref Vault) (cmd : Json) : IO Json := do
  let op := (cmd.getObjValAs? String "op").toOption.getD ""
  let find := (cmd.getObjVal? "find").toOption.getD Json.null
  let m ← state.get
  let el? := (screen m).find? (matchesFind · find)
  let ok (more : List (String × Json) := []) : Json := Json.mkObj (("ok", Json.bool true) :: more)
  let refuse (why : String) : Json := Json.mkObj [("ok", Json.bool false), ("error", Json.str why)]
  let missing := s!"{find.compress} does not appear within 20 s, nor by scrolling"
  match op with
  | "launch" => state.set {}; return ok
  | "exists" => return ok [("exists", Json.bool el?.isSome)]
  | "gone" => return ok [("gone", Json.bool el?.isNone)]
  | "state" => return ok [("exists", Json.bool el?.isSome), ("enabled", Json.bool (el?.any (·.enabled))),
                          ("hittable", Json.bool el?.isSome)]
  | "scroll" => return ok [("hittable", Json.bool el?.isSome)]
  | "text" =>
    match el? with
    | some el => return ok [("text", Json.str (if el.value.isEmpty then el.label else el.value))]
    | none => return refuse missing
  | "describe" =>
    match el? with
    | some el => return ok [("exists", Json.bool true), ("type", Json.str el.kind), ("label", Json.str el.label),
                            ("value", Json.str el.value), ("frame", Json.str "{{16, 120.5}, {358, 44}}"),
                            ("focused", Json.bool (el.kind == "field" && el.label == "Vault name"))]
    | none => return ok [("exists", Json.bool false)]
  | "tap" =>
    match el? with
    | none => return refuse missing
    | some el =>
      if !el.enabled then return refuse s!"{find.compress} stays disabled for 15 s"
      let times := (cmd.getObjValAs? Nat "times").toOption.getD 1
      state.set ((List.range times).foldl (fun m _ => tapped m el) m)
      return ok
  | "type" =>
    match el? with
    | some { kind := "field", label := "Vault name", .. } =>
      state.set { m with vault := (cmd.getObjValAs? String "text").toOption.getD "" }; return ok
    | some { kind := "field", label := "Budget in sats", .. } =>
      state.set { m with amount := (cmd.getObjValAs? String "text").toOption.getD "" }; return ok
    | _ => return refuse missing
  -- the banner pulled down far enough clears the form; a shorter drag leaves it
  | "drag" =>
    match el? with
    | none => return refuse missing
    | some el =>
      let dy := (cmd.getObjValAs? Int "dy").toOption.getD 0
      if el.label == "Vault ready for co-signing" && dy ≥ 300 then state.set {}
      return ok
  -- cmd-return is Create vault's key
  | "key" =>
    let key := (cmd.getObjValAs? String "key").toOption.getD ""
    let mods := (cmd.getObjValAs? (List String) "modifiers").toOption.getD []
    let ready := !m.vault.trimAscii.isEmpty && !m.amount.trimAscii.isEmpty
    if key == "return" && mods == ["cmd"] && ready then state.set { m with submitted := true }
    return ok
  | _ => return ok

/-! ## Journeys against the stand-in -/

def happyJourney : Journey :=
  journey "Alice configures a vault with visible labels"
    "Alice fills out her vault form using only visible English labels, toggles backup idempotently, picks a fee tier, and verifies the live readouts."
  where
    step "At launch Create vault is disabled and window spend is 0 of 250" do
      launch
      isDisabled "Create vault"
      see "Window spend" is "0 of 250"
      see "Backup state" is "Off"
      seeNo "Vault ready for co-signing"

    step "Alice enters her vault details, enables backup, and picks Fast fee" do
      enter "Treasury" into "Vault name"
      enter "200" into "Budget in sats"
      turnOn "Auto backup"
      -- calling turnOn a second time must inspect state and keep it on without flipping off
      turnOn "Auto backup"
      see "Backup state" is "Enabled"
      choose "Fast" from "Fee"
      see "Selected fee" is "Fast"
      isEnabled "Create vault"

    step "Submitting updates the labeled summary and records a checkpoint" do
      click "Create vault"
      see "Window spend" is "200 of 250"
      see "Vault ready for co-signing"
      see (Find.inside "row-a" (.labeled "Slot")) is "Alpha"
      see (Find.inside "row-b" (.labeled "Slot")) is "Beta"
      checkpoint "01-vault-ready" "Test Vault screen shows 200 of 250 window spend, Fast fee, and Vault ready banner"
      turnOff "Auto backup"
      see "Backup state" is "Off"

def legacyJourney : Journey := ⟨"legacy-compat", do
  launch
  waitFor (.labeled "Window spend")
  expectEq "initial window spend" (← text (.labeled "Window spend")) "0 of 250"⟩

def mismatchJourney : Journey :=
  journey "Intentional mismatch check" (slug := "intentional-mismatch") where
    step "Deliberately expects wrong window spend" do
      launch
      see "Window spend" is "999 of 250" (within := 0.15)

def refusedJourney : Journey :=
  journey "A refused tap" (slug := "refused") where
    step "Tapping the disabled Create vault is refused" do
      launch
      tap (.button "Create vault")

def stuckToggleOnJourney : Journey :=
  journey "Stuck off toggle fails turnOn" (slug := "stuck-toggle-on") where
    step "Trying to turn on Stuck off fails when state stays off" do
      launch
      turnOn "Stuck off" (within := 0.15)

def stuckToggleOffJourney : Journey :=
  journey "Stuck on toggle fails turnOff" (slug := "stuck-toggle-off") where
    step "Trying to turn off Stuck on fails when state stays on" do
      launch
      turnOff "Stuck on" (within := 0.15)

def hollowCheckpointJourney : Journey :=
  journey "Checkpoint-only step remains hollow" (slug := "hollow-checkpoint") where
    step "Launch establishes the initial screen" do
      launch
      see "Window spend" is "0 of 250"
    step "Only takes a checkpoint without any UI action" do
      checkpoint "01-hollow" "Window spend reads '0 of 250'"

def simCovJourney : Journey :=
  journey "Simulator coverage and spec"
    "Verifies simulator launch env forwarding and SPEC.md emission."
    (slug := "sim-cov")
  where
    step "Launching forwards host coverage env without altering action name" do
      launch
      see "Window spend"
    step "Explicit launch env overrides LEAN_COV_FILE while keeping LEAN_COV_SITES" do
      launch [("APP_FLAG", "1"), ("LEAN_COV_FILE", "/override/custom.cov")]
      checkpoint "01-sim" "Screen shows 'Window spend'"

def simFailJourney : Journey :=
  journey "Failing simulator journey" (slug := "sim-fail") where
    step "Fails deliberately" do
      launch
      failure "deliberate simulator failure"

/-- `themedCheckpoint` with a stand-in for `xcrun simctl`: each call's arguments go to the file
`ENGLISH_TEST_SIMCTL_LOG` names, one line each, and the appearance it reports is `ENGLISH_TEST_APPEARANCE`'s
(default `light`). -/
def fakeSimctl (args : Array String) : IO String := do
  if let some path ← IO.getEnv "ENGLISH_TEST_SIMCTL_LOG" then
    let h ← IO.FS.Handle.mk path .append
    h.putStrLn (" ".intercalate args.toList)
  if args.size == 3 then return (← IO.getEnv "ENGLISH_TEST_APPEARANCE").getD "light"
  return ""

def themedJourney : Journey :=
  journey "Themed checkpoint" (slug := "themed") where
    step "Launching shows 'Window spend' in both appearances" do
      launch
      see "Window spend"
      themedCheckpointWith fakeSimctl "01-themed" "Screen shows 'Window spend'" (settle := 0)

def keysAndDragJourney : Journey :=
  journey "Keys and a drag" (slug := "keys-drag") where
    step "Pressing 'cmd+return' with the form filled shows 'Vault ready for co-signing'" do
      launch
      enter "Treasury" into "Vault name"
      expect (← focused (.field "Vault name")) "the Vault name field does not have the keyboard"
      expect (!(← focused (.field "Budget in sats"))) "the Budget in sats field has the keyboard"
      enter "200" into "Budget in sats"
      pressKey "cmd+return"
      see "Vault ready for co-signing"
      -- keys typed with shift: a capital goes as its small letter with shift, `#` as itself
      pressKey "G"
      pressKey "#"
    step "Dragging the banner down by 400 points clears the form to '0 of 250'" do
      let some r ← frame (.labeled "Window spend") | failure "Window spend has no frame"
      expectEq "Window spend's frame" r { x := 16, y := 120.5, width := 358, height := 44 }
      expectEq "a missing element's frame" (← frame (.labeled "No such row")) none
      press (.labeled "Window spend") 0.5 (offset := some (24, 10))
      drag (Find.text "^Vault ready") 0 400
      seeNo "Vault ready for co-signing"
      see "Window spend" is "0 of 250"

def badKeyJourney : Journey :=
  journey "A key that is not one" (slug := "bad-key") where
    step "Pressing 'cmd+hyper+k' is refused before anything is pressed" do
      launch
      pressKey "cmd+hyper+k"

/-! ## Structured Grammar/Render AST VoiceOver assertions -/

private structure PropAssign where
  receiver : String
  prop : String
  rhs : String
  guardedBy : Option String := none
  deriving BEq, Repr

/-- Parses a single ObjC statement line into a property assignment (`<recv>.<prop> = <rhs>;`),
supporting an inline `if (<cond>) <recv>.<prop> = <rhs>;` guard. -/
private def parsePropAssign? (line : String) : Option PropAssign :=
  let t := line.trimAscii.toString
  if t.startsWith "//" || !t.endsWith ";" then none
  else
    let body := (t.dropEnd 1).toString
    let (guard?, stmt) :=
      if body.startsWith "if (" then
        match body.splitOn ") " with
        | cond :: rest =>
          if rest.isEmpty then (none, body)
          else (some ((cond.drop 4).toString), ") ".intercalate rest)
        | _ => (none, body)
      else (none, body)
    match stmt.splitOn " = " with
    | [lhs, rhs] =>
      let lhs := lhs.trimAscii.toString
      let rhs := rhs.trimAscii.toString
      match lhs.splitOn "." with
      | [recv, prop] =>
        let recv := recv.trimAscii.toString
        let prop := prop.trimAscii.toString
        if !recv.isEmpty && !prop.isEmpty && !recv.contains ' ' && !prop.contains ' ' then
          some { receiver := recv, prop := prop, rhs := rhs, guardedBy := guard? }
        else none
      | _ => none
    | _ => none

private partial def collectAssigns (stmts : List LeanNativeShell.Stmt) (skipUpdate : Bool := false) : List PropAssign :=
  stmts.flatMap fun s =>
    match s with
    | .l line => (parsePropAssign? line).toList
    | .pp _ | .blank => []
    | .blk parts _ =>
      parts.flatMap fun (head, body) =>
        if skipUpdate && head.trimAscii.toString.startsWith "box.update =" then []
        else collectAssigns body skipUpdate

private def updateBlockOf (stmts : List LeanNativeShell.Stmt) : List LeanNativeShell.Stmt :=
  stmts.flatMap fun s =>
    match s with
    | .blk parts _ =>
      parts.flatMap fun (head, body) =>
        if head.trimAscii.toString.startsWith "box.update =" then body else []
    | _ => []

private partial def callsFn (stmts : List LeanNativeShell.Stmt) (fnName : String) : Bool :=
  stmts.any fun s =>
    match s with
    | .l line => (line.find? s!"{fnName}(").isSome
    | .blk parts _ => parts.any fun (_, body) => callsFn body fnName
    | _ => false

private def findFnBody (stmts : List LeanNativeShell.Stmt) (sigPrefix : String) : Option (List LeanNativeShell.Stmt) :=
  stmts.findSome? fun s =>
    match s with
    | .blk parts _ =>
      parts.findSome? fun (head, body) =>
        if head.trimAscii.toString.startsWith sigPrefix then some body else none
    | _ => none

private def hasAssign (xs : List PropAssign) (recv prop rhs : String) (guard? : Option String := none) : Bool :=
  xs.any fun a => a.receiver == recv && a.prop == prop && a.rhs == rhs && a.guardedBy == guard?

def testVoiceOverAccessibility : IO Unit := do
  -- 1. Inspect each Grammar NodeKind's own Stmt AST (initial build vs box.update) and Render helper ASTs
  let node? (tag : String) := LeanNativeShell.nodes.find? (·.tag == tag)

  match node? "toggle" with
  | none => check "Grammar defines toggle node" false
  | some k =>
    let initA := collectAssigns k.render (skipUpdate := true)
    let updA := collectAssigns (updateBlockOf k.render)
    check "toggle build hides decorative label and binds UISwitch accessibilityLabel"
      (hasAssign initA "l" "isAccessibilityElement" "NO" &&
       hasAssign initA "sw" "accessibilityLabel" "n[@\"label\"]")
      s!"init assigns={repr initA}"
    check "toggle box.update refreshes UISwitch accessibilityLabel"
      (hasAssign updA "sw" "accessibilityLabel" "m[@\"label\"]")
      s!"update assigns={repr updA}"

  match node? "labeled" with
  | none => check "Grammar defines labeled node" false
  | some k =>
    let initA := collectAssigns k.render (skipUpdate := true)
    check "labeled build hides key label and sets isAccessibilityElement/accessibilityLabel/accessibilityValue on value label"
      (hasAssign initA "l" "isAccessibilityElement" "NO" &&
       hasAssign initA "v" "isAccessibilityElement" "YES" &&
       hasAssign initA "v" "accessibilityLabel" "n[@\"label\"]" &&
       hasAssign initA "v" "accessibilityValue" "n[@\"value\"]")
      s!"init assigns={repr initA}"

  match node? "picker" with
  | none => check "Grammar defines picker node" false
  | some k =>
    let initA := collectAssigns k.render (skipUpdate := true)
    check "picker build sets guarded accessibilityLabel and accessibilityValue on UIButton"
      (hasAssign initA "b" "accessibilityLabel" "n[@\"label\"]" (guard? := some "[n[@\"label\"] length] > 0") &&
       hasAssign initA "b" "accessibilityValue" "chosenTitle")
      s!"init assigns={repr initA}"

  for tag in ["input", "field"] do
    match node? tag with
    | none => check s!"Grammar defines {tag} node" false
    | some k =>
      check s!"{tag} delegates build to LNBuildInput and box.update to LNUpdateInput"
        (callsFn k.render "LNBuildInput" && callsFn (updateBlockOf k.render) "LNUpdateInput")

  match findFnBody LeanNativeShell.renderBefore "static void LNBuildInput(" with
  | none => check "Render defines LNBuildInput" false
  | some body =>
    let a := collectAssigns body
    check "LNBuildInput binds control.accessibilityLabel to label or placeholder fallback"
      (hasAssign a "control" "accessibilityLabel" "label.length ? label : placeholder")
      s!"assigns={repr a}"

  match findFnBody LeanNativeShell.renderBefore "static BOOL LNUpdateInput(" with
  | none => check "Render defines LNUpdateInput" false
  | some body =>
    let a := collectAssigns body
    check "LNUpdateInput refreshes control.accessibilityLabel to label or placeholder fallback"
      (hasAssign a "control" "accessibilityLabel" "label.length ? label : placeholder")
      s!"assigns={repr a}"

def testAllIds : IO Unit := do
  let tree : Html Unit :=
    .screen "Rows" none
      [ .list [ .section "Readouts" ""
          [ .labeled "Window spend" "0 of 250"
          , .identified "row-a" (.col [.labeled "Slot" "Alpha"])
          , .identified "row-b" (.col [.labeled "Slot" "Beta"]) ] ] ]
  check "Html.allIds collects identified duplicate-row containers"
    (tree.allIds == ["row-a", "row-b"]) s!"got {tree.allIds}"
  check "slugify normalizes punctuation and casing"
    (slugify "Walking skeleton: Alice co-signs #1!" == "walking-skeleton-alice-co-signs-1")

/-- `renderSpecMarkdown` alone: one journey's heading has no number, a failed step is `✗`, and a journey with no
story, steps or checkpoints is its heading. -/
def testRenderSpec : IO Unit := do
  let failedStep : StepRecord := { title := "It went wrong", startMs := 0, endMs := 1, passed := false }
  let one := renderSpecMarkdown #[(mismatchJourney, #[failedStep], #[])]
  check "renderSpecMarkdown: one journey, unnumbered, its failed step marked ✗"
    (one == "# Living Specification\n\n## Intentional mismatch check\n\n### Steps\n\n- ✗ It went wrong\n") one
  let two := renderSpecMarkdown #[(legacyJourney, #[], #[]), (legacyJourney, #[], #[])]
  check "renderSpecMarkdown: several journeys numbered, an empty one its heading alone"
    (two == "# Living Specification\n\n## 1. legacy-compat\n\n## 2. legacy-compat\n") two

def testEnvForwardingPure : IO Unit := do
  check "forwardedEnvKeys forwards LEAN_COV_FILE and LEAN_COV_SITES only (never LEAN_COV_DEFER_INIT)"
    (forwardedEnvKeys == ["LEAN_COV_FILE", "LEAN_COV_SITES"])
    s!"got {forwardedEnvKeys}"
  let merged1 := mergeForwardedEnv [] [("LEAN_COV_FILE", "/tmp/a.cov"), ("LEAN_COV_SITES", "42")]
  check "mergeForwardedEnv appends forwarded keys to empty caller env"
    (merged1 == [("LEAN_COV_FILE", "/tmp/a.cov"), ("LEAN_COV_SITES", "42")])
    s!"got {merged1}"
  let merged2 := mergeForwardedEnv [("APP_ENV", "1"), ("LEAN_COV_FILE", "/custom.cov")]
    [("LEAN_COV_FILE", "/host.cov"), ("LEAN_COV_SITES", "42")]
  check "mergeForwardedEnv preserves caller override and appends remaining forwarded keys"
    (merged2 == [("APP_ENV", "1"), ("LEAN_COV_FILE", "/custom.cov"), ("LEAN_COV_SITES", "42")])
    s!"got {merged2}"
  let merged3 := mergeForwardedEnv [] [("LEAN_COV_FILE", ""), ("LEAN_COV_SITES", "42")]
  check "mergeForwardedEnv skips empty forwarded values"
    (merged3 == [("LEAN_COV_SITES", "42")])
    s!"got {merged3}"

private def mockNewline? (b : ByteArray) : Option Nat := Id.run do
  for i in [0:b.size] do
    if b.get! i == 10 then return some i
  return none

private partial def mockReadLine (socket : Std.Async.TCP.Socket.Client) (pending : IO.Ref ByteArray) :
    IO (Option String) := do
  let buf ← pending.get
  match mockNewline? buf with
  | some i =>
    pending.set (buf.extract (i + 1) buf.size)
    return String.fromUTF8? (buf.extract 0 i)
  | none =>
    match ← awaitSocket (socket.native.recv? 65536) with
    | some more => pending.set (buf ++ more); mockReadLine socket pending
    | none => return none

private partial def mockConnect (port : UInt16) (attempts : Nat) : IO Std.Async.TCP.Socket.Client := do
  let socket ← Std.Async.TCP.Socket.Client.mk
  try
    awaitSocket (socket.native.connect (.v4 { addr := Std.Net.IPv4Addr.ofParts 127 0 0 1, port }))
    return socket
  catch e =>
    if attempts == 0 then throw e
    IO.sleep 50
    mockConnect port (attempts - 1)


private def waitForDriverPort (portFile : System.FilePath) : IO UInt16 := do
  -- generous: the child is this executable again, started on a Mac that may be busy with simulators
  for _ in [:2400] do
    if ← portFile.pathExists then
      let raw := (← IO.FS.readFile portFile).trimAscii.toString
      if let some p := raw.toNat? then
        return p.toUInt16
    IO.sleep 25
  throw (IO.userError s!"timed out waiting for {portFile}")

/-- This executable run with `args` as an app's journeys run under `ui-tests`, and the stand-in as its driver: the
exit code, every command the journeys sent, and what they printed. -/
private def runWithStandIn (selfExe : System.FilePath) (args : Array String) (dir : System.FilePath)
    (env : Array (String × Option String) := #[]) : IO (UInt32 × Array Json × String) := do
  let child ← IO.Process.spawn {
    cmd := selfExe.toString
    args := args
    env := env
    stdout := .piped
    stderr := .piped
  }
  let out ← IO.asTask (prio := .dedicated) child.stdout.readToEnd
  let err ← IO.asTask (prio := .dedicated) child.stderr.readToEnd
  let state ← IO.mkRef ({} : Vault)
  let mut commands : Array Json := #[]
  let port ← waitForDriverPort (dir / "driver-port")
  let socket ← mockConnect port 40
  let pending ← IO.mkRef ByteArray.empty
  repeat
    let some line ← mockReadLine socket pending | break
    let .ok cmd := Json.parse line | break
    commands := commands.push cmd
    let reply ← standIn state cmd
    awaitSocket (socket.native.send #[(reply.compress ++ "\n").toUTF8])
    if (cmd.getObjValAs? String "op").toOption == some "end" then break
  let rc ← child.wait
  let printed := (← IO.ofExcept (← IO.wait out)) ++ "\n" ++ (← IO.ofExcept (← IO.wait err))
  return (rc, commands, printed)

private def opOf (cmd : Json) : String := (cmd.getObjValAs? String "op").toOption.getD ""

private def launchEnvs (commands : Array Json) : Array Json :=
  (commands.filter (opOf · == "launch")).map fun c => (c.getObjVal? "env").toOption.getD (Json.mkObj [])

private def shotsOf (commands : Array Json) : Array String :=
  (commands.filter (opOf · == "shot")).map fun c => (c.getObjValAs? String "name").toOption.getD ""

/-- The commands of `op` whose `find` is `find`. -/
private def sentTo (commands : Array Json) (op : String) (find : Find) : Nat :=
  (commands.filter fun c => opOf c == op && (c.getObjVal? "find").toOption == some find.toJson).size

private def journeysOf (dir : System.FilePath) : IO (Array Json) := do
  match Json.parse (← IO.FS.readFile (dir / "journeys.json")) with
  | .ok (.arr a) => return a
  | _ => return #[]

def fixtureSpec : String :=
  "# Living Specification\n\n" ++
  "## 1. Alice configures a vault with visible labels\n\n" ++
  "Alice fills out her vault form using only visible English labels, toggles backup idempotently, picks a fee tier, and verifies the live readouts.\n\n" ++
  "### Steps\n\n" ++
  "- ✓ At launch Create vault is disabled and window spend is 0 of 250\n" ++
  "- ✓ Alice enters her vault details, enables backup, and picks Fast fee\n" ++
  "- ✓ Submitting updates the labeled summary and records a checkpoint\n\n" ++
  "### Visual Checkpoints\n\n" ++
  "- `01-vault-ready` — Test Vault screen shows 200 of 250 window spend, Fast fee, and Vault ready banner\n\n" ++
  "## 2. legacy-compat\n"

def simCovSpec : String :=
  "# Living Specification\n\n## Simulator coverage and spec\n\n" ++
  "Verifies simulator launch env forwarding and SPEC.md emission.\n\n### Steps\n\n" ++
  "- ✓ Launching forwards host coverage env without altering action name\n" ++
  "- ✓ Explicit launch env overrides LEAN_COV_FILE while keeping LEAN_COV_SITES\n\n" ++
  "### Visual Checkpoints\n\n- `01-sim` — Screen shows 'Window spend'\n"

def themedSpec : String :=
  "# Living Specification\n\n## Themed checkpoint\n\n### Steps\n\n" ++
  "- ✓ Launching shows 'Window spend' in both appearances\n\n" ++
  "### Visual Checkpoints\n\n- `01-themed` — Screen shows 'Window spend'\n"

/-- The English verbs against the stand-in: what they send, what they record, `SPEC.md`, and their failures. -/
def testVerbsAndSpec (selfExe : System.FilePath) : IO Unit := do
  let dir ← IO.FS.createTempDir
  let specCopy := dir / "exported" / "SPEC.md"
  let runDir := dir / "fixture"
  let (rc, commands, printed) ← runWithStandIn selfExe
    #["--run-fixture", "--spec-out", specCopy.toString, runDir.toString] runDir #[("LEANNATIVE_DRIVER", none)]
  check "English + legacy journeys pass against the stand-in driver" (rc == 0) printed
  check "turnOn twice and turnOff once tap the switch twice (each reads it first)"
    (sentTo commands "tap" (.toggle "Auto backup") == 2 && sentTo commands "describe" (.toggle "Auto backup") ≥ 3)
    s!"taps={sentTo commands "tap" (.toggle "Auto backup")}"
  check "enter types into the field by its label"
    ((commands.filter fun c => opOf c == "type" && (c.getObjVal? "find").toOption == some (Find.field "Vault name").toJson
        && (c.getObjValAs? String "text").toOption == some "Treasury").size == 1)
  check "choose taps the picker, then its option"
    (sentTo commands "tap" (.picker "Fee") == 1 && sentTo commands "tap" (.button "Fast") == 1)
  check "click taps the button by its label" (sentTo commands "tap" (.button "Create vault") == 1)
  check "see … is reads a labeled row inside an identified one"
    (sentTo commands "text" (.inside "row-a" (.labeled "Slot")) ≥ 1)
  check "checkpoint takes its screenshot" (shotsOf commands == #["01-vault-ready"]) s!"{shotsOf commands}"
  let arr ← journeysOf runDir
  check "two journeys recorded" (arr.size == 2) s!"size={arr.size}"
  if h : 0 < arr.size then
    let j0 := arr[0]
    check "journey name auto-slugified"
      ((j0.getObjValAs? String "name").toOption == some "alice-configures-a-vault-with-visible-labels")
    check "journey title preserved"
      ((j0.getObjValAs? String "title").toOption == some "Alice configures a vault with visible labels")
    check "top-level screenshots backward-compatible array of strings"
      ((j0.getObjValAs? (Array String) "screenshots").toOption == some #["01-vault-ready"])
    let steps := (j0.getObjValAs? (Array Json) "steps").toOption.getD #[]
    check "three steps recorded" (steps.size == 3) s!"steps={steps.size}"
    if h2 : 2 < steps.size then
      let acts1 := (steps[1].getObjValAs? (Array String) "actions").toOption.getD #[]
      check "a step records its verbs as actions"
        (acts1 == #["enter \"Treasury\" into \"Vault name\"", "enter \"200\" into \"Budget in sats\"",
                    "turnOn \"Auto backup\"", "turnOn \"Auto backup\"", "see \"Backup state\" is \"Enabled\"",
                    "choose \"Fast\" from \"Fee\"", "see \"Selected fee\" is \"Fast\"", "isEnabled \"Create vault\""])
        s!"{acts1}"
      let acts2 := (steps[2].getObjValAs? (Array String) "actions").toOption.getD #[]
      let cps2 := (steps[2].getObjValAs? (Array Json) "checkpoints").toOption.getD #[]
      check "checkpoint is not recorded as a step action"
        (!acts2.any (·.startsWith "checkpoint ") && cps2.size == 1)
        s!"actions={acts2}, checkpoints={cps2.size}"
    let cps := (j0.getObjValAs? (Array Json) "checkpoints").toOption.getD #[]
    check "checkpoint recorded with its claim and step"
      (cps.size == 1 &&
        (cps[0]!.getObjValAs? String "step").toOption == some "Submitting updates the labeled summary and records a checkpoint" &&
        (cps[0]!.getObjValAs? String "claim").toOption ==
          some "Test Vault screen shows 200 of 250 window spend, Fast fee, and Vault ready banner")
  check "SPEC.md written in the evidence directory and at --spec-out"
    ((← (runDir / "SPEC.md").pathExists) && (← specCopy.pathExists))
  if (← (runDir / "SPEC.md").pathExists) && (← specCopy.pathExists) then
    let md1 ← IO.FS.readFile (runDir / "SPEC.md")
    check "SPEC.md is the journeys' titles, story, ✓ steps and checkpoints, exactly" (md1 == fixtureSpec) md1
    check "SPEC.md and --spec-out match byte-for-byte" (md1 == (← IO.FS.readFile specCopy))

  -- a failing see: the step's claim, and actual against expected; no SPEC.md from a failed run
  let failDir := dir / "mismatch"
  let (failRc, _, failOut) ← runWithStandIn selfExe #["--run-mismatch", failDir.toString] failDir
    #[("LEANNATIVE_DRIVER", none)]
  check "mismatch journey exits non-zero" (failRc != 0)
  check "failure message reports step claim and actual vs expected values"
    ((failOut.find? "Deliberately expects wrong window spend").isSome &&
     (failOut.find? "expected \"Window spend\" to show \"999 of 250\", but saw \"0 of 250\"").isSome)
    failOut
  check "a failed run writes no SPEC.md" (!(← (failDir / "SPEC.md").pathExists))

  -- the driver's refusal is the step's failure, with the driver's reason
  let refusedDir := dir / "refused"
  let (refusedRc, refusedCommands, refusedOut) ← runWithStandIn selfExe #["--run-refused", refusedDir.toString]
    refusedDir #[("LEANNATIVE_DRIVER", none)]
  check "a refused tap fails its step with the driver's reason"
    (refusedRc != 0 && (refusedOut.find? "Tapping the disabled Create vault is refused").isSome &&
     (refusedOut.find? "stays disabled for 15 s").isSome)
    refusedOut
  check "a failed journey is reported to the driver, and its app terminated"
    (refusedCommands.any (opOf · == "fail") && refusedCommands.any (opOf · == "terminate"))

  -- a switch that never changes fails turnOn / turnOff instead of passing at its timeout
  let stuckOnDir := dir / "stuck-on"
  let (stuckOnRc, _, stuckOnOut) ← runWithStandIn selfExe #["--run-stuck-on", stuckOnDir.toString] stuckOnDir
    #[("LEANNATIVE_DRIVER", none)]
  check "setToggle turnOn fails when switch never changes from off"
    (stuckOnRc != 0 && (stuckOnOut.find? "expected \"Stuck off\" to turn on, but it stayed off").isSome) stuckOnOut
  let stuckOffDir := dir / "stuck-off"
  let (stuckOffRc, _, stuckOffOut) ← runWithStandIn selfExe #["--run-stuck-off", stuckOffDir.toString] stuckOffDir
    #[("LEANNATIVE_DRIVER", none)]
  check "setToggle turnOff fails when switch never changes from on"
    (stuckOffRc != 0 && (stuckOffOut.find? "expected \"Stuck on\" to turn off, but it stayed on").isSome) stuckOffOut

  -- a checkpoint-only step records zero actions (hollow) and keeps its checkpoint
  let hollowDir := dir / "hollow-cp"
  let (hollowRc, _, hollowOut) ← runWithStandIn selfExe #["--run-hollow-cp", hollowDir.toString] hollowDir
    #[("LEANNATIVE_DRIVER", none)]
  check "hollow checkpoint-only journey runs to emit journeys.json" (hollowRc == 0) hollowOut
  let harr ← journeysOf hollowDir
  if h : 0 < harr.size then
    let steps := (harr[0].getObjValAs? (Array Json) "steps").toOption.getD #[]
    if hs : 1 < steps.size then
      let acts := (steps[1].getObjValAs? (Array String) "actions").toOption.getD #[]
      let cps := (steps[1].getObjValAs? (Array Json) "checkpoints").toOption.getD #[]
      check "checkpoint-only step records zero DSL actions while keeping checkpoint metadata"
        (acts.isEmpty && cps.size == 1 && (cps[0]!.getObjValAs? String "name").toOption == some "01-hollow")
        s!"actions={acts}, checkpoints={cps}"
    else check "hollow journey recorded two steps" false
  else check "hollow journeys.json has the journey" false
  IO.FS.removeDirAll dir


/-- `parseKey` takes `Html.key`'s notation, and `Rect.parse` `NSStringFromCGRect`'s. -/
def testKeyAndFrameParsing : IO Unit := do
  let ok (spec : String) (want : String × List String) :=
    check s!"parseKey {spec}" ((parseKey spec).toOption == some want) s!"{repr (parseKey spec).toOption}"
  ok "down" ("down", [])
  ok "cmd+k" ("k", ["cmd"])
  ok "Cmd+Shift+N" ("n", ["cmd", "shift"])
  ok "ctrl+alt+right" ("right", ["ctrl", "alt"])
  ok "cmd++" ("+", ["cmd"])
  ok "+" ("+", [])
  ok "[" ("[", [])
  -- a capital is its small letter with shift, as the shell reads Html.key; a shifted character is itself
  ok "G" ("g", ["shift"])
  ok "g" ("g", [])
  ok "shift+g" ("g", ["shift"])
  ok "shift+G" ("g", ["shift"])
  ok "cmd+G" ("g", ["cmd", "shift"])
  ok "#" ("#", [])
  ok "?" ("?", [])
  ok "shift+3" ("3", ["shift"])
  ok "Return" ("return", [])
  for bad in ["", "cmd+", "hyper+k", "cmd+pageup", "kk"] do
    check s!"parseKey refuses {(Json.str bad).compress}" (parseKey bad).toOption.isNone
  check "Rect.parse reads NSStringFromCGRect"
    (Rect.parse "{{-12.5, 300}, {390, 44.33}}" == some { x := -12.5, y := 300, width := 390, height := 44.33 })
  check "Rect.parse refuses what is not a frame" (Rect.parse "{{1, 2}, {3}}" == none && Rect.parse "" == none)

/-- `drag` and `pressKey` against the stand-in: the commands, the recorded actions, and a bad key refused before
anything is sent. -/
def testDragAndKeys (selfExe : System.FilePath) : IO Unit := do
  let dir ← IO.FS.createTempDir
  let runDir := dir / "keys-drag"
  let (rc, commands, printed) ← runWithStandIn selfExe #["--run-keys-drag", runDir.toString] runDir
    #[("LEANNATIVE_DRIVER", none)]
  check "pressKey and drag journey passes against the stand-in" (rc == 0) printed
  let keys := commands.filter (opOf · == "key")
  let sent := keys.map fun k => ((k.getObjValAs? String "key").toOption.getD "", (k.getObjValAs? (List String) "modifiers").toOption.getD [])
  check "pressKey sends the key and its modifiers"
    (sent.toList.head? == some ("return", ["cmd"])) s!"{keys}"
  check "pressKey \"G\" sends g with shift, and \"#\" sends # alone (the driver types the keys that make it)"
    (sent.toList == [("return", ["cmd"]), ("g", ["shift"]), ("#", [])]) s!"{keys}"
  let drags := commands.filter (opOf · == "drag")
  check "drag sends the element and the offset in points"
    (drags.size == 1 && (drags[0]!.getObjVal? "find").toOption == some (Find.text "^Vault ready").toJson &&
     (drags[0]!.getObjValAs? Int "dx").toOption == some 0 && (drags[0]!.getObjValAs? Int "dy").toOption == some 400)
    s!"{drags}"
  let presses := commands.filter (opOf · == "press")
  check "press at an offset sends the point from the element's corner"
    (presses.size == 1 && ((presses[0]!.getObjValAs? Json "at").toOption.map fun a =>
      ((a.getObjValAs? Float "x").toOption, (a.getObjValAs? Float "y").toOption)) == some (some 24, some 10))
    s!"{presses}"
  let arr ← journeysOf runDir
  let steps := ((arr[0]?.map fun j => (j.getObjValAs? (Array Json) "steps").toOption.getD #[]).getD #[])
  let actsOf (i : Nat) := ((steps[i]?.map fun s => (s.getObjValAs? (Array String) "actions").toOption.getD #[]).getD #[])
  check "pressKey is recorded as the step's action, with the key as written"
    ((actsOf 0).contains "pressKey \"cmd+return\"" && (actsOf 0).contains "pressKey \"G\"" &&
     (actsOf 0).contains "pressKey \"#\"") s!"{actsOf 0}"
  check "drag is recorded as the step's action, with its offset"
    ((actsOf 1).contains "drag a text matching ^Vault ready by (0, 400)") s!"{actsOf 1}"
  let badDir := dir / "bad-key"
  let (badRc, badCommands, badOut) ← runWithStandIn selfExe #["--run-bad-key", badDir.toString] badDir
    #[("LEANNATIVE_DRIVER", none)]
  check "a key that is not one fails its step, saying why, and nothing is pressed"
    (badRc != 0 && (badOut.find? "\"hyper\" is not a modifier").isSome && !badCommands.any (opOf · == "key")) badOut
  IO.FS.removeDirAll dir

def testSimulatorEnvAndSpec (selfExe : System.FilePath) : IO Unit := do
  let dir ← IO.FS.createTempDir
  -- 1. forwards LEAN_COV_FILE & LEAN_COV_SITES, omits LEAN_COV_DEFER_INIT, preserves caller overrides, and writes
  --    SPEC.md on its own
  let simDir := dir / "sim-auto"
  let (rc1, cmds1, out1) ← runWithStandIn selfExe #["--run-sim-cov", simDir.toString] simDir #[
    ("LEAN_COV_FILE", some "/tmp/leannative-sim-cov/sim.cov"),
    ("LEAN_COV_SITES", some "4321"),
    ("LEAN_COV_DEFER_INIT", some "1"),
    ("LEANNATIVE_DRIVER", none)
  ]
  let envs1 := launchEnvs cmds1
  check "simulator journey exits 0" (rc1 == 0) out1
  check "the driver received two launch commands" (envs1.size == 2) s!"envs={envs1}"
  if h : 1 < envs1.size then
    let e0 := envs1[0]
    let e1 := envs1[1]
    check "default launch forwards LEAN_COV_FILE and LEAN_COV_SITES and omits LEAN_COV_DEFER_INIT"
      ((e0.getObjValAs? String "LEAN_COV_FILE").toOption == some "/tmp/leannative-sim-cov/sim.cov" &&
       (e0.getObjValAs? String "LEAN_COV_SITES").toOption == some "4321" &&
       (e0.getObjVal? "LEAN_COV_DEFER_INIT").toOption.isNone)
      s!"env0={e0.compress}"
    check "explicit launch env overrides LEAN_COV_FILE while still forwarding LEAN_COV_SITES"
      ((e1.getObjValAs? String "APP_FLAG").toOption == some "1" &&
       (e1.getObjValAs? String "LEAN_COV_FILE").toOption == some "/override/custom.cov" &&
       (e1.getObjValAs? String "LEAN_COV_SITES").toOption == some "4321" &&
       (e1.getObjVal? "LEAN_COV_DEFER_INIT").toOption.isNone)
      s!"env1={e1.compress}"
  let jarr ← journeysOf simDir
  if hj : 0 < jarr.size then
    let steps := (jarr[0].getObjValAs? (Array Json) "steps").toOption.getD #[]
    if hs : 1 < steps.size then
      let a0 := (steps[0].getObjValAs? (Array String) "actions").toOption.getD #[]
      let a1 := (steps[1].getObjValAs? (Array String) "actions").toOption.getD #[]
      check "forwarded coverage env does not alter recorded launch action text"
        (a0.contains "launch" && a1.contains "launch (2 env)")
        s!"a0={a0}, a1={a1}"
  check "passing simulator run writes SPEC.md alongside journeys.json without --spec-out"
    (← (simDir / "SPEC.md").pathExists)
  if ← (simDir / "SPEC.md").pathExists then
    let simMd ← IO.FS.readFile (simDir / "SPEC.md")
    check "simulator SPEC.md is the journey's, exactly" (simMd == simCovSpec) simMd

  -- 2. Relative LEAN_COV_FILE is resolved against host cwd for the simulator app
  let relDir := dir / "sim-rel"
  let (rcRel, cmdsRel, _) ← runWithStandIn selfExe #["--run-sim-cov", relDir.toString] relDir #[
    ("LEAN_COV_FILE", some "profiles/sim-rel.cov"),
    ("LEAN_COV_SITES", some "99"),
    ("LEANNATIVE_DRIVER", none)
  ]
  check "simulator run with relative LEAN_COV_FILE exits 0" (rcRel == 0)
  let envsRel := launchEnvs cmdsRel
  if h : 0 < envsRel.size then
    let p := (envsRel[0].getObjValAs? String "LEAN_COV_FILE").toOption.getD ""
    check "relative LEAN_COV_FILE is absolutized for simulator launchEnvironment"
      (p.startsWith "/" && p.endsWith "/profiles/sim-rel.cov")
      s!"got {p}"

  -- 3. --spec-out, with LEANNATIVE_DRIVER=xctest as ui-tests sets it
  let outDir := dir / "sim-spec-out"
  let outCopy := dir / "exported" / "SIM_SPEC.md"
  let (rcOut, _, _) ← runWithStandIn selfExe
    #["--run-sim-cov", "--spec-out", outCopy.toString, outDir.toString] outDir
    #[("LEANNATIVE_DRIVER", some "xctest")]
  check "--spec-out writes SPEC.md and the target file, the same"
    (rcOut == 0 && (← (outDir / "SPEC.md").pathExists) && (← outCopy.pathExists) &&
     (← IO.FS.readFile outCopy) == simCovSpec)

  -- 4. Failing simulator journey does not emit SPEC.md or overwrite --spec-out
  let failDir := dir / "sim-fail"
  let failCopy := dir / "exported" / "FAIL_SPEC.md"
  let (rcFail, _, _) ← runWithStandIn selfExe
    #["--run-sim-fail", "--spec-out", failCopy.toString, failDir.toString] failDir
    #[("LEANNATIVE_DRIVER", none)]
  check "failing simulator journey exits non-zero and writes neither SPEC.md nor --spec-out"
    (rcFail != 0 && !(← (failDir / "SPEC.md").pathExists) && !(← failCopy.pathExists))

  -- 5. What Journey.main no longer takes is refused before it listens: --spec, --wire, another driver
  for (what, args, env) in [
      ("--spec", #["--run-sim-cov", "--spec", (dir / "gone-spec").toString], #[("LEANNATIVE_DRIVER", none)]),
      ("--wire", #["--run-sim-cov", "--wire", (dir / "gone-wire").toString], #[("LEANNATIVE_DRIVER", none)]),
      ("LEANNATIVE_DRIVER=wire", #["--run-sim-cov", (dir / "gone-driver").toString], #[("LEANNATIVE_DRIVER", some "wire")])] do
    let p ← IO.Process.output { cmd := selfExe.toString, args, env }
    check s!"{what} is refused (exit 2), with the reason" (p.exitCode == 2 && !p.stderr.trimAscii.isEmpty)
      s!"exit {p.exitCode}: {p.stderr}"
  IO.FS.removeDirAll dir

/-- `themedCheckpoint` in a simulator: it records the one checkpoint and `SPEC.md` a `checkpoint` would, takes the
other appearance's screenshot on the simulator `LEANNATIVE_SIMULATOR_UDID` names, and puts the appearance back;
without that variable it fails before asking simctl anything. -/
def testThemedCheckpoint (selfExe : System.FilePath) : IO Unit := do
  check "otherAppearance light is dark" ((otherAppearance "light").toOption == some "dark")
  check "otherAppearance dark is light" ((otherAppearance "dark").toOption == some "light")
  check "otherAppearance refuses anything else" ((otherAppearance "unsupported").toOption.isNone)
  let dir ← IO.FS.createTempDir
  let readLog (p : System.FilePath) : IO (List String) := do
    if ← p.pathExists then
      return (← IO.FS.readFile p).splitOn "\n" |>.filter (!·.isEmpty)
    else return []
  -- light: a dark shot after the checkpoint's, on the named simulator, then light again
  let simDir := dir / "sim"
  let simLog := dir / "sim-simctl.log"
  let (rc, cmds, out) ← runWithStandIn selfExe #["--run-themed", simDir.toString] simDir #[
    ("LEANNATIVE_DRIVER", none), ("LEANNATIVE_SIMULATOR_UDID", some "SIM-1234"),
    ("ENGLISH_TEST_SIMCTL_LOG", some simLog.toString), ("ENGLISH_TEST_APPEARANCE", some "light")]
  check "simulator themedCheckpoint journey exits 0" (rc == 0) out
  check "simulator themedCheckpoint shoots the checkpoint, then its dark variant"
    (shotsOf cmds == #["01-themed", "01-themed-dark"]) s!"shots={shotsOf cmds}"
  let calls ← readLog simLog
  check "simulator themedCheckpoint asks, sets dark and puts light back, on LEANNATIVE_SIMULATOR_UDID only"
    (calls == ["ui SIM-1234 appearance", "ui SIM-1234 appearance dark", "ui SIM-1234 appearance light"])
    s!"calls={calls}"
  let arr ← journeysOf simDir
  if h : 0 < arr.size then
    let cps := (arr[0].getObjValAs? (Array Json) "checkpoints").toOption.getD #[]
    check "the variant is a screenshot, not a second checkpoint" (cps.size == 1) s!"checkpoints={cps.size}"
  if ← (simDir / "SPEC.md").pathExists then
    let md ← IO.FS.readFile (simDir / "SPEC.md")
    check "SPEC.md with themedCheckpoint is a plain checkpoint's" (md == themedSpec) md
  else check "simulator themedCheckpoint run writes SPEC.md" false
  -- dark: the variant is light, and dark is put back
  let darkDir := dir / "sim-dark"
  let darkLog := dir / "sim-dark-simctl.log"
  let (rcDark, darkCmds, _) ← runWithStandIn selfExe #["--run-themed", darkDir.toString] darkDir #[
    ("LEANNATIVE_DRIVER", none), ("LEANNATIVE_SIMULATOR_UDID", some "SIM-DARK"),
    ("ENGLISH_TEST_SIMCTL_LOG", some darkLog.toString), ("ENGLISH_TEST_APPEARANCE", some "dark")]
  check "a dark simulator's variant is light, and dark is put back"
    (rcDark == 0 && shotsOf darkCmds == #["01-themed", "01-themed-light"] &&
     (← readLog darkLog) == ["ui SIM-DARK appearance", "ui SIM-DARK appearance light", "ui SIM-DARK appearance dark"])
    s!"rc={rcDark} shots={shotsOf darkCmds}"
  -- no simulator named: the journey fails, and no simulator's appearance is asked or changed
  let noDir := dir / "sim-none"
  let noLog := dir / "sim-none-simctl.log"
  let (rcNone, _, _) ← runWithStandIn selfExe #["--run-themed", noDir.toString] noDir #[
    ("LEANNATIVE_DRIVER", none), ("LEANNATIVE_SIMULATOR_UDID", none), ("ENGLISH_TEST_SIMCTL_LOG", some noLog.toString)]
  check "without LEANNATIVE_SIMULATOR_UDID themedCheckpoint fails and asks simctl nothing"
    (rcNone != 0 && (← readLog noLog).isEmpty) s!"rc={rcNone}"
  IO.FS.removeDirAll dir

end LeanNativeTest.English

open LeanNativeTest.English in
def main (args : List String) : IO UInt32 := do
  match args with
  | "--run-fixture" :: rest => LeanNative.Journey.main [happyJourney, legacyJourney] rest
  | "--run-mismatch" :: rest => LeanNative.Journey.main [mismatchJourney] rest
  | "--run-refused" :: rest => LeanNative.Journey.main [refusedJourney] rest
  | "--run-stuck-on" :: rest => LeanNative.Journey.main [stuckToggleOnJourney] rest
  | "--run-stuck-off" :: rest => LeanNative.Journey.main [stuckToggleOffJourney] rest
  | "--run-hollow-cp" :: rest => LeanNative.Journey.main [hollowCheckpointJourney] rest
  | "--run-sim-cov" :: rest => LeanNative.Journey.main [simCovJourney] rest
  | "--run-sim-fail" :: rest => LeanNative.Journey.main [simFailJourney] rest
  | "--run-themed" :: rest => LeanNative.Journey.main [themedJourney] rest
  | "--run-keys-drag" :: rest => LeanNative.Journey.main [keysAndDragJourney] rest
  | "--run-bad-key" :: rest => LeanNative.Journey.main [badKeyJourney] rest
  | _ =>
    testVoiceOverAccessibility
    testAllIds
    testRenderSpec
    testEnvForwardingPure
    testKeyAndFrameParsing
    testVerbsAndSpec (← IO.appPath)
    testSimulatorEnvAndSpec (← IO.appPath)
    testThemedCheckpoint (← IO.appPath)
    testDragAndKeys (← IO.appPath)
    let n ← failures.get
    IO.println (if n == 0 then "english-journey: all passed" else s!"english-journey: {n} FAILED")
    return if n == 0 then 0 else 1
