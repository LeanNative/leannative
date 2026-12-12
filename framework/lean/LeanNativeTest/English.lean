import LeanNative.Native
import LeanNative.Journey
import LeanNative.Journey.Wire
import LeanNative.Journey.English
import LeanNativeShell.Render

/-! # English Journey DSL, Visible-English `Find` selectors, VoiceOver labels, and `--spec`

Exercises the full visible-English UI surface in headless `Mode.wire` against a miniature vault/form app with zero
`Html.identified` wrappers on normal controls (plus duplicate-row disambiguation via `Find.inside`), verifying:

* `journey "Title" "Story" where` and `(slug := ...)` metadata, while `⟨"legacy", do ...⟩` stays intact;
* `step "Claim" do`, action recording (without `checkpoint` disguising hollow steps), and step-prefixed
  actual-vs-expected error diagnostics;
* `enter ... into ...`, `click` / `tapButton`, `turnOn` / `turnOff` (idempotent via `"describe"`, and failing
  explicitly when a toggle never changes state), `choose ... from ...`, `see ... is ...`, `see ...` / `seeText`,
  `seeNo`, `isEnabled` / `isDisabled`;
* `collectWireTexts` skipping off-screen and hidden nodes (collapsed disclosures, unselected tabs, unshown split
  columns, screens covered by sheets/alerts, list-row swipe/menu/pointer actions, masked secure inputs);
* `Wire.find` `.button` scoping under `Find.inside` not leaking open picker options outside the parent;
* `checkpoint` writing `screenshots/<name>.wire.json` and recording `{ name, claim, atMs, visibleTexts }` in
  `journeys.json` while keeping top-level `"screenshots"` compatible with `export-evidence`;
* `--spec` and `--spec-out` emitting deterministic living-specification Markdown;
* `LeanNativeShell`'s per-node Grammar/Render AST and rendered `Html`/`Wire` accessibility properties
  (`isAccessibilityElement`, `accessibilityLabel`, `accessibilityValue`). -/

namespace LeanNativeTest.English
open Lean LeanNative LeanNative.Native LeanNative.Journey LeanNative.Journey.English

initialize failures : IO.Ref Nat ← IO.mkRef 0

def check (name : String) (ok : Bool) (detail : String := "") : IO Unit := do
  if ok then
    IO.println s!"ok   {name}"
  else
    IO.println s!"FAIL {name}{if detail.isEmpty then "" else s!": {detail}"}"
    failures.modify (· + 1)

structure Model where
  vault : String := ""
  amount : String := ""
  autoBackup : Bool := false
  fee : Nat := 0
  submitted : Bool := false
  deriving Inhabited

inductive Msg where
  | vault (s : String)
  | amount (s : String)
  | backup (on : Bool)
  | fee (idx : Nat)
  | create
  | reset
  | noop

def feeOptions : List String := ["Standard", "Fast", "Urgent"]

def update : Msg → Model → Model
  | .vault s, m => { m with vault := s }
  | .amount s, m => { m with amount := s }
  | .backup on, m => { m with autoBackup := on }
  | .fee idx, m => { m with fee := idx }
  | .create, m => { m with submitted := true }
  | .reset, _ => {}
  | .noop, m => m

def view (m : Model) : Html Msg :=
  let ready := !m.vault.trimAscii.isEmpty && !m.amount.trimAscii.isEmpty
  .screen "Test Vault" none
    [ .list
      [ .section "Setup" ""
          [ .input .plain "Vault name" "Primary vault" m.vault Msg.vault none
          , .field "Budget in sats" m.amount Msg.amount none
          , .toggle "Auto backup" m.autoBackup Msg.backup
          , .toggle "Stuck off" false (fun _ => .noop)
          , .toggle "Stuck on" true (fun _ => .noop)
          , .picker "Fee" feeOptions m.fee Msg.fee
          , .button "Create vault" .primary (if ready then some .create else none) ]
      , .section "Readouts" ""
          ([ .labeled "Window spend" (if m.submitted then s!"{m.amount} of 250" else "0 of 250")
           , .labeled "Backup state" (if m.autoBackup then "Enabled" else "Off")
           , .labeled "Selected fee" (feeOptions[m.fee]?.getD "Standard")
           , .identified "row-a" (.col [.labeled "Slot" "Alpha"])
           , .identified "row-b" (.col [.labeled "Slot" "Beta"]) ]
           ++ (if m.submitted then [.text "Vault ready for co-signing" .body, .button "Reset" .plain (some .reset)] else [])) ] ]

def testApp : Native.App Model Msg Unit Unit :=
  { init := {}, update, view, cmds := fun _ _ => [], host := fun _ => .reset, perform := fun _ _ => pure () }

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

def pickerScopingJourney : Journey :=
  journey "Open picker does not leak into Find.inside" (slug := "picker-scoping") where
    step "Opening Fee picker does not expose Fast inside row-a" do
      launch
      tap (.picker "Fee")
      expect (!(← exists? (Find.inside "row-a" (.button "Fast")) 0))
        "open picker option 'Fast' leaked into Find.inside row-a"
      tap (.button "Fast")
      see "Selected fee" is "Fast"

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

/-! ## A capability made to fail headless (`failNext`), against an app that asks the Keychain -/

inductive KeychainMsg where
  | read (sync : Bool)
  | got (line : String)

/-- Two buttons that read one Keychain item, locally or synchronizable, and a line with the shell's answer. -/
def keychainApp : Native.App String KeychainMsg Bool String :=
  { init := "Nothing read"
    update := fun msg m => match msg with
      | .got line => line
      | .read _ => m
    view := fun line => .screen "Keychain" none
      [ .col [ .button "Local get" .plain (some (.read false)), .button "Sync get" .plain (some (.read true))
             , .text line .body ] ]
    cmds := fun msg _ => match msg with
      | .read sync => [sync]
      | .got _ => []
    host := KeychainMsg.got
    perform := fun sync fx => discard <| IO.asTask (prio := .dedicated) do
      let args := Json.mkObj ([("key", Json.str "probe"), ("service", Json.str "english-test")] ++
        (if sync then [("synchronizable", Json.bool true)] else []))
      let answer ← IO.wait (← fx.ask "keychain.get" args)
      let status := (answer.getObjValAs? Int "status").toOption.getD 0
      fx.post s!"{if sync then "Sync" else "Local"} get: {status}" }

/-- The next `keychain.get` fails as a locked device's does (-25308), the one after is the shell's own again (no
such item, -25300); a failure kept for requests with an argument (`when`) waits for one, passed over by the local
reads before it. -/
def failNextJourney : Journey :=
  journey "A Keychain read made to fail" (slug := "fail-next") where
    step "A failure for the synchronizable read waits for it; the next local read fails once" do
      launch [("ENGLISH_TEST_APP", "keychain")]
      failNext "keychain.get" (when := [("synchronizable", "*")])
      failNext "keychain.get"
      click "Local get"
      see "Local get: -25308"
      click "Local get"
      see "Local get: -25300"
      click "Sync get"
      see "Sync get: -25308"

/-- Steps that cannot be done fail with the driver's reason, and nothing is tapped. -/
def refusalJourney : Journey :=
  journey "Refused steps" (slug := "refusals") where
    step "A missing control and a disabled one are refused" do
      launch [("LEANNATIVE_WIRE_APPEAR_TIMEOUT", "0.3"), ("LEANNATIVE_WIRE_ENABLED_TIMEOUT", "0.3")]
      let refused (body : UI Unit) : UI Bool := do
        try body; return false catch _ => return true
      expect (← refused (tap (.button "No such control"))) "tapping a missing control succeeded"
      expect (← refused (tap (.button "Create vault"))) "tapping the disabled Create vault succeeded"
      see "Window spend" is "0 of 250"

/-! ## Structured Grammar/Render AST & rendered Wire VoiceOver assertions -/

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

  -- 2. Verify real rendered Html → Wire → Wire.scene nodes expose matching accessibility fields & selectors
  let tree : Html Unit :=
    .screen "A11y" none
      [ .list
        [ .section "Controls" ""
            [ .input .plain "Vault name" "Primary vault" "Treasury" (fun _ => ()) none
            , .input .plain "" "Fallback placeholder" "" (fun _ => ()) none
            , .field "Budget in sats" "200" (fun _ => ()) none
            , .toggle "Auto backup" true (fun _ => ())
            , .picker "Fee" ["Standard", "Fast", "Urgent"] 1 (fun _ => ())
            , .labeled "Window spend" "200 of 250" ] ] ]
  let sc := Wire.scene tree.toWire
  let findText (f : Find) : Option String :=
    match Wire.find sc none f with
    | .ok (some t) => some t.elem?.text
    | _ => none
  let findJson (f : Find) : Option Json :=
    match Wire.find sc none f with
    | .ok (some t) => some t.elem?.node.toJson
    | _ => none

  check "rendered .input resolves by visible label and reads value"
    (findText (.field "Vault name") == some "Treasury")
  check "rendered .input with empty label resolves by placeholder fallback"
    (findText (.field "Fallback placeholder") == some "Fallback placeholder")
  check "rendered .field resolves by placeholder and reads value"
    (findText (.field "Budget in sats") == some "200")
  check "rendered .toggle resolves by visible label and carries on state"
    (match findJson (.toggle "Auto backup") with
     | some j => (j.getObjValAs? String "label").toOption == some "Auto backup" &&
                 (j.getObjValAs? Bool "on").toOption == some true
     | none => false)
  check "rendered .picker resolves by visible label and reads selected option"
    (findText (.picker "Fee") == some "Fast")
  check "rendered .labeled resolves by visible label and reads value (not label)"
    (findText (.labeled "Window spend") == some "200 of 250")

def testCollectWireTexts : IO Unit := do
  -- Collapsed vs expanded disclosure
  let collapsed : Html Unit :=
    .screen "Settings" none
      [ .disclosure "Advanced" false (fun _ => ()) [.text "Hidden disclosure body" .body]
      , .disclosure "Summary" true (fun _ => ()) [.text "Visible disclosure body" .body] ]
  let collapsedTexts := collectWireTexts collapsed.toWire.toJson
  check "collectWireTexts excludes collapsed disclosure children while keeping its title"
    (collapsedTexts.contains "Advanced" && !collapsedTexts.contains "Hidden disclosure body")
    s!"got {collapsedTexts}"
  check "collectWireTexts includes expanded disclosure children"
    (collapsedTexts.contains "Summary" && collapsedTexts.contains "Visible disclosure body")
    s!"got {collapsedTexts}"

  -- Tabs: only selected tab's content is visible
  let tabbed : Html Unit :=
    .tabs ["Home", "Archive"] ["house", "archivebox"] 0 (fun _ => ())
      [ .screen "Home" none [.text "Visible home content" .body]
      , .screen "Archive" none [.text "Off-screen archive content" .body] ]
  let tabTexts := collectWireTexts tabbed.toWire.toJson
  check "collectWireTexts excludes unselected tab content"
    (tabTexts.contains "Home" && tabTexts.contains "Archive" &&
     tabTexts.contains "Visible home content" && !tabTexts.contains "Off-screen archive content")
    s!"got {tabTexts}"

  -- Tabs given only the selected tab's content (as `Html.tabs` documents it): that content, whichever tab it is
  let secondTab : Html Unit :=
    .tabs ["Home", "Archive"] ["house", "archivebox"] 1 (fun _ => ())
      [ .screen "Archive" none [.text "Archive content" .body] ]
  let secondTexts := collectWireTexts secondTab.toWire.toJson
  check "collectWireTexts shows a later tab's content when only the selected tab's content is given"
    (secondTexts.contains "Home" && secondTexts.contains "Archive content") s!"got {secondTexts}"

  -- Split: only shown column's content is visible
  let splitView : Html Unit :=
    .split 1
      [ .screen "Sidebar" none [.text "Off-screen sidebar item" .body]
      , .screen "Detail" none [.text "Shown detail content" .body] ]
  let splitTexts := collectWireTexts splitView.toWire.toJson
  check "collectWireTexts excludes unshown split column content"
    (splitTexts.contains "Detail" && splitTexts.contains "Shown detail content" &&
     !splitTexts.contains "Sidebar" && !splitTexts.contains "Off-screen sidebar item")
    s!"got {splitTexts}"

  -- Sheet and alert overlays cover underlying screen (and tab bar)
  let withSheet : Html Unit :=
    .tabs ["Main", "Other"] ["star", "circle"] 0 (fun _ => ())
      [ .screen "Main" none
          [ .text "Covered behind sheet" .body
          , .sheet "Edit Sheet" (some ()) [.text "Inside sheet" .body] ]
      , .screen "Other" none [.text "Other tab" .body] ]
  let sheetTexts := collectWireTexts withSheet.toWire.toJson
  check "collectWireTexts excludes screen and tabs covered by a sheet"
    (sheetTexts.contains "Edit Sheet" && sheetTexts.contains "Inside sheet" &&
     !sheetTexts.contains "Covered behind sheet" && !sheetTexts.contains "Other")
    s!"got {sheetTexts}"

  let withAlert : Html Unit :=
    .screen "Main" none
      [ .text "Covered behind alert" .body
      , .sheet "Edit Sheet" (some ())
          [ .text "Covered behind alert in sheet" .body
          , .alert "Confirm" "Delete item?" [.button "Delete" .destructive (some ())] ] ]
  let alertTexts := collectWireTexts withAlert.toWire.toJson
  check "collectWireTexts excludes sheet and screen covered by an alert"
    (alertTexts.contains "Confirm" && alertTexts.contains "Delete item?" && alertTexts.contains "Delete" &&
     !alertTexts.contains "Covered behind alert" && !alertTexts.contains "Covered behind alert in sheet")
    s!"got {alertTexts}"

  -- Hidden list-row actions (decor.swipe, decor.menu, decor.pointer) vs visible buttons
  let withListActions : Html Unit :=
    .screen "Mail" none
      [ .list
        [ .section "Inbox" ""
            [ .col
              [ .text "Hello world" .body
              , .button "Reply" .plain (some ())
              , Html.swipe .trailing (.button "Swipe delete" .destructive (some ()))
              , Html.swipe .leading (.button "Swipe flag" .plain (some ()))
              , Html.inMenu (.button "Menu archive" .plain (some ()))
              , Html.onClickWith "cmd" (.button "Cmd pick" .plain (some ())) ] ] ]
      , Html.swipe .trailing (.button "Outside list button" .plain (some ())) ]
  let listTexts := collectWireTexts withListActions.toWire.toJson
  check "collectWireTexts excludes hidden list-row swipe/menu/pointer buttons while keeping visible buttons"
    (listTexts.contains "Hello world" && listTexts.contains "Reply" &&
     listTexts.contains "Outside list button" &&
     !listTexts.contains "Swipe delete" && !listTexts.contains "Swipe flag" &&
     !listTexts.contains "Menu archive" && !listTexts.contains "Cmd pick")
    s!"got {listTexts}"

  -- Secure input hides plaintext value, while still showing label and empty-value placeholder
  let secureFilled : Html Unit :=
    .screen "Auth" none
      [ .input .secure "Passphrase" "Enter secret" "hunter2" (fun _ => ()) none
      , .input .secure "Backup PIN" "Optional PIN" "" (fun _ => ()) none ]
  let secTexts := collectWireTexts secureFilled.toWire.toJson
  check "collectWireTexts excludes masked secure input value while keeping label and empty placeholder"
    (secTexts.contains "Passphrase" && !secTexts.contains "hunter2" &&
     secTexts.contains "Backup PIN" && secTexts.contains "Optional PIN")
    s!"got {secTexts}"

  -- Explicit JSON hidden / visible=false markers
  let explicitHidden := Json.mkObj [
    ("t", Json.str "screen"), ("title", Json.str "Root"),
    ("c", Json.arr #[
      Json.mkObj [("t", Json.str "text"), ("s", Json.str "Shown")],
      Json.mkObj [("t", Json.str "text"), ("s", Json.str "Flagged hidden"), ("hidden", Json.bool true)],
      Json.mkObj [("t", Json.str "text"), ("s", Json.str "Flagged invisible"), ("visible", Json.bool false)]
    ])
  ]
  let expTexts := collectWireTexts explicitHidden
  check "collectWireTexts skips nodes with hidden=true or visible=false"
    (expTexts.contains "Shown" && !expTexts.contains "Flagged hidden" && !expTexts.contains "Flagged invisible")
    s!"got {expTexts}"

def testFindInsidePickerScoping : IO Unit := do
  let tree : Html Unit :=
    .screen "Scoping" none
      [ .picker "Fee" ["Standard", "Fast", "Urgent"] 0 (fun _ => ())
      , .identified "row-a" (.col [.labeled "Slot" "Alpha"])
      , .identified "row-b" (.col [.labeled "Slot" "Beta", .button "Fast" .plain (some ())]) ]
  let sc := Wire.scene tree.toWire
  let pickerPath? := match Wire.find sc none (.picker "Fee") with
    | .ok (some t) => some t.elem?.path
    | _ => none
  match pickerPath? with
  | none => check "Fee picker located in scene" false
  | some pPath =>
    let topRes := Wire.find sc (some pPath) (.button "Fast")
    check "top-level Find.button still resolves open picker option"
      (match topRes with | .ok (some (.pickerOption _ 1)) => true | _ => false)
    let rowARes := Wire.find sc (some pPath) (.inside "row-a" (.button "Fast"))
    check "Find.inside row-a does not leak open picker option outside row-a"
      (match rowARes with | .ok none => true | _ => false)
    let rowBRes := Wire.find sc (some pPath) (.inside "row-b" (.button "Fast"))
    check "Find.inside row-b matches row-b's own button rather than external open picker option"
      (match rowBRes with
       | .ok (some (.elem e)) => match e.node with | .button "Fast" .. => true | _ => false
       | _ => false)

def testAllIds : IO Unit := do
  let tree := view {}
  check "Html.allIds collects identified duplicate-row containers"
    (tree.allIds == ["row-a", "row-b"]) s!"got {tree.allIds}"
  check "slugify normalizes punctuation and casing"
    (slugify "Walking skeleton: Alice co-signs #1!" == "walking-skeleton-alice-co-signs-1")

def testWireAndSpec (selfExe : System.FilePath) : IO Unit := do
  let dir ← IO.FS.createTempDir
  let specCopy := dir / "exported" / "SPEC.md"
  let proc ← IO.Process.output {
    cmd := selfExe.toString
    args := #["--run-fixture", "--spec", dir.toString, "--spec-out", specCopy.toString]
  }
  check "headless English + legacy journeys exit 0 under --spec" (proc.exitCode == 0) proc.stderr
  let journeysPath := dir / "journeys.json"
  check "journeys.json written" (← journeysPath.pathExists)
  if ← journeysPath.pathExists then
    let .ok (.arr arr) := Json.parse (← IO.FS.readFile journeysPath)
      | check "journeys.json is a JSON array" false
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
        let st2 := steps[2]
        let acts2 := (st2.getObjValAs? (Array String) "actions").toOption.getD #[]
        let cps2 := (st2.getObjValAs? (Array Json) "checkpoints").toOption.getD #[]
        check "checkpoint is not recorded as a step action"
          (!acts2.any (·.startsWith "checkpoint ") && cps2.size == 1)
          s!"actions={acts2}, checkpoints={cps2.size}"
      let cps := (j0.getObjValAs? (Array Json) "checkpoints").toOption.getD #[]
      check "checkpoint recorded with visibleTexts from wire snapshot"
        (cps.size == 1 &&
          (((cps[0]!.getObjValAs? (Array String) "visibleTexts").toOption.getD #[]).contains "200 of 250"))
  check "SPEC.md written in evidence dir and --spec-out path"
    ((← (dir / "SPEC.md").pathExists) && (← specCopy.pathExists))
  if (← (dir / "SPEC.md").pathExists) && (← specCopy.pathExists) then
    let md1 ← IO.FS.readFile (dir / "SPEC.md")
    let md2 ← IO.FS.readFile specCopy
    check "SPEC.md and --spec-out match byte-for-byte" (md1 == md2)
    check "SPEC.md includes title, story, ✓ step claims, and checkpoint claim"
      ((md1.find? "# Living Specification").isSome &&
       (md1.find? "Alice configures a vault with visible labels").isSome &&
       (md1.find? "- ✓ Submitting updates the labeled summary and records a checkpoint").isSome &&
       (md1.find? "`01-vault-ready`").isSome)

  -- Verify failure diagnostics produce clear step-prefixed English actual-vs-expected error
  let failDir := dir / "mismatch"
  let failProc ← IO.Process.output {
    cmd := selfExe.toString
    args := #["--run-mismatch", "--wire", failDir.toString]
  }
  check "mismatch journey exits non-zero" (failProc.exitCode != 0)
  let combined := failProc.stdout ++ "\n" ++ failProc.stderr
  check "failure message reports step claim and actual vs expected values"
    ((combined.find? "Deliberately expects wrong window spend").isSome &&
     (combined.find? "expected \"Window spend\" to show \"999 of 250\", but saw \"0 of 250\"").isSome)
    combined

  -- Verify stuck toggle fails explicitly instead of returning success after timeout
  let stuckOnDir := dir / "stuck-on"
  let stuckOnProc ← IO.Process.output {
    cmd := selfExe.toString
    args := #["--run-stuck-on", "--wire", stuckOnDir.toString]
  }
  let stuckOnOut := stuckOnProc.stdout ++ "\n" ++ stuckOnProc.stderr
  check "setToggle turnOn fails when switch never changes from off"
    (stuckOnProc.exitCode != 0 &&
     (stuckOnOut.find? "expected \"Stuck off\" to turn on, but it stayed off").isSome)
    stuckOnOut

  let stuckOffDir := dir / "stuck-off"
  let stuckOffProc ← IO.Process.output {
    cmd := selfExe.toString
    args := #["--run-stuck-off", "--wire", stuckOffDir.toString]
  }
  let stuckOffOut := stuckOffProc.stdout ++ "\n" ++ stuckOffProc.stderr
  check "setToggle turnOff fails when switch never changes from on"
    (stuckOffProc.exitCode != 0 &&
     (stuckOffOut.find? "expected \"Stuck on\" to turn off, but it stayed on").isSome)
    stuckOffOut

  -- Verify checkpoint-only step records zero actions (hollow step) while still recording checkpoint metadata
  let hollowDir := dir / "hollow-cp"
  let hollowProc ← IO.Process.output {
    cmd := selfExe.toString
    args := #["--run-hollow-cp", "--wire", hollowDir.toString]
  }
  check "hollow checkpoint-only journey runs to emit journeys.json" (hollowProc.exitCode == 0) hollowProc.stderr
  if ← (hollowDir / "journeys.json").pathExists then
    let .ok (.arr harr) := Json.parse (← IO.FS.readFile (hollowDir / "journeys.json"))
      | check "hollow journeys.json is JSON array" false
    if h : 0 < harr.size then
      let steps := (harr[0].getObjValAs? (Array Json) "steps").toOption.getD #[]
      if hs : 1 < steps.size then
        let st := steps[1]
        let acts := (st.getObjValAs? (Array String) "actions").toOption.getD #[]
        let cps := (st.getObjValAs? (Array Json) "checkpoints").toOption.getD #[]
        check "checkpoint-only step records zero DSL actions while keeping checkpoint metadata"
          (acts.isEmpty && cps.size == 1 && (cps[0]!.getObjValAs? String "name").toOption == some "01-hollow")
          s!"actions={acts}, checkpoints={cps}"

  -- Verify open picker does not leak into Find.inside in the live wire driver
  let scopeDir := dir / "picker-scope"
  let scopeProc ← IO.Process.output {
    cmd := selfExe.toString
    args := #["--run-picker-scope", "--wire", scopeDir.toString]
  }
  check "live wire driver does not leak open picker option into Find.inside"
    (scopeProc.exitCode == 0) (scopeProc.stdout ++ "\n" ++ scopeProc.stderr)

  IO.FS.removeDirAll dir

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
  for _ in [:200] do
    if ← portFile.pathExists then
      let raw := (← IO.FS.readFile portFile).trimAscii.toString
      if let some p := raw.toNat? then
        return p.toUInt16
    IO.sleep 25
  throw (IO.userError s!"timed out waiting for {portFile}")

private def runWithMockDriver (selfExe : System.FilePath) (args : Array String) (dir : System.FilePath)
    (env : Array (String × Option String) := #[]) : IO (UInt32 × Array Json × Array String) := do
  let child ← IO.Process.spawn {
    cmd := selfExe.toString
    args := args
    env := env
    stdout := .null
    stderr := .null
  }
  let port ← waitForDriverPort (dir / "driver-port")
  let socket ← mockConnect port 40
  let pending ← IO.mkRef ByteArray.empty
  let mut launchEnvs : Array Json := #[]
  let mut shots : Array String := #[]
  repeat
    let some line ← mockReadLine socket pending | break
    let .ok cmd := Json.parse line | break
    let op := (cmd.getObjValAs? String "op").toOption.getD ""
    let reply : Json := match op with
      | "launch" => Json.mkObj [("ok", true)]
      | "exists" => Json.mkObj [("ok", true), ("exists", true)]
      | "gone" => Json.mkObj [("ok", true), ("gone", true)]
      | "text" => Json.mkObj [("ok", true), ("text", Json.str "Ready")]
      | "state" => Json.mkObj [("ok", true), ("exists", true), ("enabled", true), ("hittable", true)]
      | _ => Json.mkObj [("ok", true)]
    if op == "launch" then
      launchEnvs := launchEnvs.push ((cmd.getObjVal? "env").toOption.getD (Json.mkObj []))
    if op == "shot" then
      shots := shots.push ((cmd.getObjValAs? String "name").toOption.getD "")
    let payload := (reply.compress ++ "\n").toUTF8
    awaitSocket (socket.native.send #[payload])
    if op == "end" then break
  let rc ← child.wait
  return (rc, launchEnvs, shots)

def testSimulatorEnvAndSpec (selfExe : System.FilePath) : IO Unit := do
  let dir ← IO.FS.createTempDir
  -- Reference --wire --spec output for the exact same journey
  let wireDir := dir / "wire-ref"
  let wireProc ← IO.Process.output {
    cmd := selfExe.toString
    args := #["--run-sim-cov-wire", "--spec", wireDir.toString]
  }
  check "wire --spec reference run exits 0" (wireProc.exitCode == 0) wireProc.stderr
  let wireMd ← IO.FS.readFile (wireDir / "SPEC.md")

  -- 1. Simulator-only (wire := none) run WITHOUT --spec: forwards LEAN_COV_FILE & LEAN_COV_SITES,
  --    omits LEAN_COV_DEFER_INIT, preserves caller overrides, and emits SPEC.md matching --wire --spec.
  let simDir := dir / "sim-auto"
  let (rc1, envs1, _) ← runWithMockDriver selfExe #["--run-sim-cov", simDir.toString] simDir #[
    ("LEAN_COV_FILE", some "/tmp/leannative-sim-cov/sim.cov"),
    ("LEAN_COV_SITES", some "4321"),
    ("LEAN_COV_DEFER_INIT", some "1"),
    ("LEANNATIVE_DRIVER", none)
  ]
  check "simulator-only journey exits 0" (rc1 == 0) s!"rc={rc1}"
  check "mock driver received two launch commands" (envs1.size == 2) s!"envs={envs1}"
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
  if ← (simDir / "journeys.json").pathExists then
    let .ok (.arr jarr) := Json.parse (← IO.FS.readFile (simDir / "journeys.json"))
      | check "simulator journeys.json is JSON array" false
    if hj : 0 < jarr.size then
      let steps := (jarr[0].getObjValAs? (Array Json) "steps").toOption.getD #[]
      if hs : 1 < steps.size then
        let a0 := (steps[0].getObjValAs? (Array String) "actions").toOption.getD #[]
        let a1 := (steps[1].getObjValAs? (Array String) "actions").toOption.getD #[]
        check "forwarded coverage env does not alter recorded launch action text"
          (a0.contains "launch" && a1.contains "launch (2 env)")
          s!"a0={a0}, a1={a1}"
  check "passing simulator run writes SPEC.md alongside journeys.json without --spec"
    (← (simDir / "SPEC.md").pathExists)
  if ← (simDir / "SPEC.md").pathExists then
    let simMd ← IO.FS.readFile (simDir / "SPEC.md")
    check "simulator SPEC.md matches --wire --spec byte-for-byte" (simMd == wireMd)
      s!"sim:\n{simMd}\nwire:\n{wireMd}"

  -- 2. Relative LEAN_COV_FILE is resolved against host cwd for the simulator app
  let relDir := dir / "sim-rel"
  let (rcRel, envsRel, _) ← runWithMockDriver selfExe #["--run-sim-cov", relDir.toString] relDir #[
    ("LEAN_COV_FILE", some "profiles/sim-rel.cov"),
    ("LEAN_COV_SITES", some "99"),
    ("LEANNATIVE_DRIVER", none)
  ]
  check "simulator run with relative LEAN_COV_FILE exits 0" (rcRel == 0)
  if h : 0 < envsRel.size then
    let p := (envsRel[0].getObjValAs? String "LEAN_COV_FILE").toOption.getD ""
    check "relative LEAN_COV_FILE is absolutized for simulator launchEnvironment"
      (p.startsWith "/" && p.endsWith "/profiles/sim-rel.cov")
      s!"got {p}"

  -- 3. --spec-out in simulator mode (both wire := none and wire := some with LEANNATIVE_DRIVER=xctest)
  let outDir1 := dir / "sim-spec-out-1"
  let outCopy1 := dir / "exported" / "SIM_SPEC_1.md"
  let (rcOut1, _, _) ← runWithMockDriver selfExe
    #["--run-sim-cov", "--spec-out", outCopy1.toString, outDir1.toString] outDir1
    #[("LEANNATIVE_DRIVER", none)]
  check "simulator-only --spec-out writes SPEC.md and target file matching --wire --spec"
    (rcOut1 == 0 && (← (outDir1 / "SPEC.md").pathExists) && (← outCopy1.pathExists) &&
     (← IO.FS.readFile outCopy1) == wireMd)

  let outDir2 := dir / "sim-spec-out-2"
  let outCopy2 := dir / "exported" / "SIM_SPEC_2.md"
  let (rcOut2, _, _) ← runWithMockDriver selfExe
    #["--run-sim-cov-wire", "--spec-out", outCopy2.toString, outDir2.toString] outDir2
    #[("LEANNATIVE_DRIVER", some "xctest")]
  check "LEANNATIVE_DRIVER=xctest with --spec-out stays in simulator mode even when wire is provided"
    (rcOut2 == 0 && (← (outDir2 / "SPEC.md").pathExists) && (← outCopy2.pathExists) &&
     (← IO.FS.readFile outCopy2) == wireMd)

  -- 4. Failing simulator journey does not emit SPEC.md or overwrite --spec-out
  let failDir := dir / "sim-fail"
  let failCopy := dir / "exported" / "FAIL_SPEC.md"
  let (rcFail, _, _) ← runWithMockDriver selfExe
    #["--run-sim-fail", "--spec-out", failCopy.toString, failDir.toString] failDir
    #[("LEANNATIVE_DRIVER", none)]
  check "failing simulator journey exits non-zero and writes neither SPEC.md nor --spec-out"
    (rcFail != 0 && !(← (failDir / "SPEC.md").pathExists) && !(← failCopy.pathExists))

  IO.FS.removeDirAll dir

/-- `themedCheckpoint`: headless it is `checkpoint` alone; in a simulator it records the same one checkpoint and
`SPEC.md`, takes the other appearance's screenshot on the simulator `LEANNATIVE_SIMULATOR_UDID` names, and puts the
appearance back; without that variable it fails before asking simctl anything. -/
def testThemedCheckpoint (selfExe : System.FilePath) : IO Unit := do
  check "otherAppearance light is dark" ((otherAppearance "light").toOption == some "dark")
  check "otherAppearance dark is light" ((otherAppearance "dark").toOption == some "light")
  check "otherAppearance refuses anything else" ((otherAppearance "unsupported").toOption.isNone)
  let dir ← IO.FS.createTempDir
  let readLog (p : System.FilePath) : IO (List String) := do
    if ← p.pathExists then
      return (← IO.FS.readFile p).splitOn "\n" |>.filter (!·.isEmpty)
    else return []
  -- headless: one checkpoint, one snapshot, no simctl
  let wireDir := dir / "wire"
  let wireLog := dir / "wire-simctl.log"
  let wireProc ← IO.Process.output {
    cmd := selfExe.toString
    args := #["--run-themed-wire", "--spec", wireDir.toString]
    env := #[("ENGLISH_TEST_SIMCTL_LOG", some wireLog.toString), ("LEANNATIVE_SIMULATOR_UDID", some "SIM-WIRE")]
  }
  check "headless themedCheckpoint journey exits 0" (wireProc.exitCode == 0) wireProc.stderr
  check "headless themedCheckpoint asks simctl nothing" ((← readLog wireLog).isEmpty)
  let wireMd ← IO.FS.readFile (wireDir / "SPEC.md")
  if let .ok (.arr arr) := Json.parse (← IO.FS.readFile (wireDir / "journeys.json")) then
    if h : 0 < arr.size then
      check "headless themedCheckpoint takes one snapshot"
        ((arr[0].getObjValAs? (Array String) "screenshots").toOption == some #["01-themed"])
        (arr[0].compress)
  -- simulator, light: a dark shot after the checkpoint's, on the named simulator, then light again
  let simDir := dir / "sim"
  let simLog := dir / "sim-simctl.log"
  let (rc, _, shots) ← runWithMockDriver selfExe #["--run-themed", simDir.toString] simDir #[
    ("LEANNATIVE_DRIVER", none), ("LEANNATIVE_SIMULATOR_UDID", some "SIM-1234"),
    ("ENGLISH_TEST_SIMCTL_LOG", some simLog.toString), ("ENGLISH_TEST_APPEARANCE", some "light")]
  check "simulator themedCheckpoint journey exits 0" (rc == 0) s!"rc={rc}"
  check "simulator themedCheckpoint shoots the checkpoint, then its dark variant"
    (shots == #["01-themed", "01-themed-dark"]) s!"shots={shots}"
  let calls ← readLog simLog
  check "simulator themedCheckpoint asks, sets dark and puts light back, on LEANNATIVE_SIMULATOR_UDID only"
    (calls == ["ui SIM-1234 appearance", "ui SIM-1234 appearance dark", "ui SIM-1234 appearance light"])
    s!"calls={calls}"
  if let .ok (.arr arr) := Json.parse (← IO.FS.readFile (simDir / "journeys.json")) then
    if h : 0 < arr.size then
      let cps := (arr[0].getObjValAs? (Array Json) "checkpoints").toOption.getD #[]
      check "the variant is a screenshot, not a second checkpoint" (cps.size == 1) s!"checkpoints={cps.size}"
  if ← (simDir / "SPEC.md").pathExists then
    check "simulator SPEC.md with themedCheckpoint matches the headless one"
      ((← IO.FS.readFile (simDir / "SPEC.md")) == wireMd)
  else check "simulator themedCheckpoint run writes SPEC.md" false
  -- simulator, dark: the variant is light, and dark is put back
  let darkDir := dir / "sim-dark"
  let darkLog := dir / "sim-dark-simctl.log"
  let (rcDark, _, darkShots) ← runWithMockDriver selfExe #["--run-themed", darkDir.toString] darkDir #[
    ("LEANNATIVE_DRIVER", none), ("LEANNATIVE_SIMULATOR_UDID", some "SIM-DARK"),
    ("ENGLISH_TEST_SIMCTL_LOG", some darkLog.toString), ("ENGLISH_TEST_APPEARANCE", some "dark")]
  check "a dark simulator's variant is light, and dark is put back"
    (rcDark == 0 && darkShots == #["01-themed", "01-themed-light"] &&
     (← readLog darkLog) == ["ui SIM-DARK appearance", "ui SIM-DARK appearance light", "ui SIM-DARK appearance dark"])
    s!"rc={rcDark} shots={darkShots}"
  -- no simulator named: the journey fails, and no simulator's appearance is asked or changed
  let noDir := dir / "sim-none"
  let noLog := dir / "sim-none-simctl.log"
  let (rcNone, _, _) ← runWithMockDriver selfExe #["--run-themed", noDir.toString] noDir #[
    ("LEANNATIVE_DRIVER", none), ("LEANNATIVE_SIMULATOR_UDID", none), ("ENGLISH_TEST_SIMCTL_LOG", some noLog.toString)]
  check "without LEANNATIVE_SIMULATOR_UDID themedCheckpoint fails and asks simctl nothing"
    (rcNone != 0 && (← readLog noLog).isEmpty) s!"rc={rcNone}"
  IO.FS.removeDirAll dir

/-- `failNext` and refused steps, headless: the coverage native-demo's journeys had of them, as a test. -/
def testFailNextAndRefusals (selfExe : System.FilePath) : IO Unit := do
  let dir ← IO.FS.createTempDir
  let failProc ← IO.Process.output {
    cmd := selfExe.toString, args := #["--run-fail-next", "--wire", (dir / "fail-next").toString] }
  check "failNext: the locked device's -25308 once, the shell's -25300 after, the kept one for the sync read"
    (failProc.exitCode == 0) (failProc.stdout ++ "\n" ++ failProc.stderr)
  let refusalProc ← IO.Process.output {
    cmd := selfExe.toString, args := #["--run-refusals", "--wire", (dir / "refusals").toString] }
  check "a missing control and a disabled one are refused, and nothing is tapped"
    (refusalProc.exitCode == 0) (refusalProc.stdout ++ "\n" ++ refusalProc.stderr)
  IO.FS.removeDirAll dir

end LeanNativeTest.English

open LeanNativeTest.English in
def main (args : List String) : IO UInt32 := do
  match args with
  | "--run-fixture" :: rest =>
    LeanNative.Journey.main [happyJourney, legacyJourney] rest
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | "--run-mismatch" :: rest =>
    LeanNative.Journey.main [mismatchJourney] rest
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | "--run-stuck-on" :: rest =>
    LeanNative.Journey.main [stuckToggleOnJourney] rest
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | "--run-stuck-off" :: rest =>
    LeanNative.Journey.main [stuckToggleOffJourney] rest
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | "--run-hollow-cp" :: rest =>
    LeanNative.Journey.main [hollowCheckpointJourney] rest
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | "--run-picker-scope" :: rest =>
    LeanNative.Journey.main [pickerScopingJourney] rest
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | "--run-sim-cov" :: rest =>
    LeanNative.Journey.main [simCovJourney] rest
  | "--run-sim-cov-wire" :: rest =>
    LeanNative.Journey.main [simCovJourney] rest
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | "--run-sim-fail" :: rest =>
    LeanNative.Journey.main [simFailJourney] rest
  | "--run-themed" :: rest =>
    LeanNative.Journey.main [themedJourney] rest
  | "--run-themed-wire" :: rest =>
    LeanNative.Journey.main [themedJourney] rest
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | "--run-refusals" :: rest =>
    LeanNative.Journey.main [refusalJourney] rest
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | "--run-fail-next" :: rest =>
    LeanNative.Journey.main [failNextJourney] rest
      (wire := some (LeanNative.Journey.Wire.app keychainApp))
  | ["--wire-app", port] =>
    -- the headless app is this executable again; a journey's launch environment says which app it serves
    if (← IO.getEnv "ENGLISH_TEST_APP") == some "keychain" then
      LeanNative.Journey.main [failNextJourney] ["--wire-app", port]
        (wire := some (LeanNative.Journey.Wire.app keychainApp))
    else
      LeanNative.Journey.main
        [simCovJourney, happyJourney, legacyJourney, mismatchJourney, stuckToggleOnJourney, stuckToggleOffJourney,
         hollowCheckpointJourney, pickerScopingJourney, themedJourney, refusalJourney]
        ["--wire-app", port]
        (wire := some (LeanNative.Journey.Wire.app testApp))
  | _ =>
    testVoiceOverAccessibility
    testCollectWireTexts
    testFindInsidePickerScoping
    testAllIds
    testEnvForwardingPure
    testWireAndSpec (← IO.appPath)
    testSimulatorEnvAndSpec (← IO.appPath)
    testThemedCheckpoint (← IO.appPath)
    testFailNextAndRefusals (← IO.appPath)
    let n ← failures.get
    IO.println (if n == 0 then "english-journey: all passed" else s!"english-journey: {n} FAILED")
    return if n == 0 then 0 else 1
