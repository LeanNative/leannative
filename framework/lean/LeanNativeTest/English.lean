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
  | ["--wire-app", port] =>
    LeanNative.Journey.main
      [happyJourney, legacyJourney, mismatchJourney, stuckToggleOnJourney, stuckToggleOffJourney,
       hollowCheckpointJourney, pickerScopingJourney]
      ["--wire-app", port]
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | _ =>
    testVoiceOverAccessibility
    testCollectWireTexts
    testFindInsidePickerScoping
    testAllIds
    testWireAndSpec (← IO.appPath)
    let n ← failures.get
    IO.println (if n == 0 then "english-journey: all passed" else s!"english-journey: {n} FAILED")
    return if n == 0 then 0 else 1
