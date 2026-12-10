import LeanNative.Native
import LeanNative.Journey
import LeanNative.Journey.Wire
import LeanNative.Journey.English
import LeanNativeShell.Render

/-! # English Journey DSL, Visible-English `Find` selectors, VoiceOver labels, and `--spec`

Exercises the full visible-English UI surface in headless `Mode.wire` against a miniature vault/form app with zero
`Html.identified` wrappers on normal controls (plus duplicate-row disambiguation via `Find.inside`), verifying:

* `journey "Title" "Story" where` and `(slug := ...)` metadata, while `⟨"legacy", do ...⟩` stays intact;
* `step "Claim" do`, action recording, and step-prefixed actual-vs-expected error diagnostics;
* `enter ... into ...`, `click` / `tapButton`, `turnOn` / `turnOff` (idempotent via `"describe"`),
  `choose ... from ...`, `see ... is ...`, `see ...` / `seeText`, `seeNo`, `isEnabled` / `isDisabled`;
* `checkpoint` writing `screenshots/<name>.wire.json` and recording `{ name, claim, atMs, visibleTexts }` in
  `journeys.json` while keeping top-level `"screenshots"` compatible with `export-evidence`;
* `--spec` and `--spec-out` emitting deterministic living-specification Markdown;
* `LeanNativeShell`'s generated Objective-C setting `accessibilityLabel` / `accessibilityValue` on inputs, toggles,
  pickers, and `.labeled` rows. -/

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

def feeOptions : List String := ["Standard", "Fast", "Urgent"]

def update : Msg → Model → Model
  | .vault s, m => { m with vault := s }
  | .amount s, m => { m with amount := s }
  | .backup on, m => { m with autoBackup := on }
  | .fee idx, m => { m with fee := idx }
  | .create, m => { m with submitted := true }
  | .reset, _ => {}

def view (m : Model) : Html Msg :=
  let ready := !m.vault.trimAscii.isEmpty && !m.amount.trimAscii.isEmpty
  .screen "Test Vault" none
    [ .list
      [ .section "Setup" ""
          [ .input .plain "Vault name" "Primary vault" m.vault Msg.vault none
          , .field "Budget in sats" m.amount Msg.amount none
          , .toggle "Auto backup" m.autoBackup Msg.backup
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

def testVoiceOverObjC : IO Unit := do
  let rendered := LeanNativeShell.file [] (LeanNativeShell.renderBefore ++ LeanNativeShell.buildFn ++ LeanNativeShell.renderAfter)
  check "Render.lean sets accessibilityLabel on text input controls"
    (rendered.find? "control.accessibilityLabel = label.length ? label : placeholder;").isSome
  check "Grammar.lean sets accessibilityLabel on UISwitch toggles"
    (rendered.find? "sw.accessibilityLabel = n[@\"label\"];").isSome
  check "Grammar.lean sets accessibilityLabel and accessibilityValue on pickers"
    ((rendered.find? "b.accessibilityLabel = n[@\"label\"];").isSome &&
     (rendered.find? "b.accessibilityValue = chosenTitle;").isSome)
  check "Grammar.lean sets accessibilityLabel and accessibilityValue on labeled rows"
    ((rendered.find? "v.accessibilityLabel = n[@\"label\"];").isSome &&
     (rendered.find? "v.accessibilityValue = n[@\"value\"];").isSome)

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
  | ["--wire-app", port] =>
    LeanNative.Journey.main [happyJourney, legacyJourney, mismatchJourney] ["--wire-app", port]
      (wire := some (LeanNative.Journey.Wire.app testApp))
  | _ =>
    testVoiceOverObjC
    testAllIds
    testWireAndSpec (← IO.appPath)
    let n ← failures.get
    IO.println (if n == 0 then "english-journey: all passed" else s!"english-journey: {n} FAILED")
    return if n == 0 then 0 else 1
