import Lean
import LeanNative.Html
import LeanNative.Journey

/-! # English Journeys: inline GOOS user stories and visible-English UI steps

An English journey pairs each human-readable story and step claim with executable steps written in the visible
words on screen — field labels, button titles, toggle and picker names, and `.labeled` row titles — without
maintaining a parallel `Ids.lean` catalog or hand-rolled `waitUntil` polling loops:

    open LeanNative LeanNative.Journey LeanNative.Journey.English

    def tour : Journey :=
      journey "Counter, greeting, and notes"
        "A person counts in the Lean model, types a greeting, jots down notes, and opens the site."
      where
        step "Launching starts at zero with nobody greeted yet" do
          launch
          see "Count: 0"
          see "Nobody yet"
          checkpoint "01-launch" "Counter at 0 and greeting showing Nobody yet"

        step "Typing a name updates the greeting immediately" do
          enter "Ada" into "Name"
          see "Hello, Ada"

Every step records its start/end timestamps, executed DSL actions, and visual QA checkpoints in `journeys.json`.
Passing simulator runs emit a deterministic Markdown living specification to `<dir>/SPEC.md` alongside
`journeys.json` (and honor `--spec-out <path>`), as does passing `--spec` (and optional `--spec-out SPEC.md`)
to `Journey.main` in headless mode. -/

namespace LeanNative.Journey.English
open Lean Lean.Parser.Term LeanNative LeanNative.Journey

/-- Auto-slugifies an English journey title (`"Walking skeleton: Alice spends"` → `"walking-skeleton-alice-spends"`). -/
def slugify (title : String) : String := Id.run do
  let mut out := ""
  let mut needDash := false
  for c in title.toList do
    let lower := c.toLower
    if ('a' ≤ lower && lower ≤ 'z') || ('0' ≤ c && c ≤ '9') then
      if needDash && !out.isEmpty then out := out.push '-'
      out := out.push lower
      needDash := false
    else
      if !out.isEmpty then needDash := true
  return if out.isEmpty then "journey" else out

/-- Constructs a `LeanNative.Journey` carrying its English `title` and `story` metadata. -/
def mkEnglishJourney (title : String) (story : String := "") (slug : Option String := none) (run : UI Unit) :
    LeanNative.Journey :=
  { name := slug.getD (slugify title)
    run := run
    info := { title? := some title, story := story } }

private def formatTenths (ms : Nat) : String :=
  s!"{ms / 1000}.{(ms % 1000) / 100}"

/-- Runs one structured English `step`, logging `✓ <claim>`, recording `{ title, startMs, endMs, passed, actions,
checkpoints }` in `journeys.json`, and prefixing any inner failure with `step "<claim>": ...`. -/
def runStep (claim : String) (body : UI Unit) : UI Unit := do
  let d ← read
  let jStart ← d.journeyStartMs.get
  let startMs := (← IO.monoMsNow) - jStart
  let prev ← d.activeStep.get
  d.activeStep.set (some { title := claim, startMs := startMs })
  try
    body
    let endMs := (← IO.monoMsNow) - jStart
    let done ← d.activeStep.get
    d.activeStep.set prev
    let acts := (done.map (·.actions)).getD #[]
    let cps := (done.map (·.checkpoints)).getD #[]
    d.steps.modify (·.push { title := claim, startMs, endMs, passed := true, actions := acts, checkpoints := cps })
    sayProgress d.logToStderr s!"  ✓ {claim} ({formatTenths (endMs - startMs)} s)"
  catch e =>
    let endMs := (← IO.monoMsNow) - jStart
    let done ← d.activeStep.get
    d.activeStep.set prev
    let acts := (done.map (·.actions)).getD #[]
    let cps := (done.map (·.checkpoints)).getD #[]
    let rawErr := toString e
    d.steps.modify (·.push {
      title := claim, startMs, endMs, passed := false,
      actions := acts, checkpoints := cps, failure := some rawErr
    })
    sayProgress d.logToStderr s!"  ✗ {claim} ({formatTenths (endMs - startMs)} s): {rawErr}"
    failure s!"step {(Json.str claim).compress}: {rawErr}"

private def jsonHidden (j : Json) : Bool :=
  (j.getObjValAs? Bool "hidden").toOption == some true ||
  (j.getObjValAs? Bool "visible").toOption == some false

private def jsonTag (j : Json) : String :=
  (j.getObjValAs? String "t").toOption.getD ""

private def jsonIsOverlay (j : Json) : Bool :=
  let t := jsonTag j
  t == "sheet" || t == "alert"

/-- The shown content of a `tabs` node: its one child when it has one (`Html.tabs` takes the selected tab's
content), else the child at the selected index (an app that passes every tab's content). -/
private def selectedTab (j : Json) (kids : Array Json) : Option Json :=
  if kids.size == 1 then kids[0]?
  else kids[(j.getObjValAs? Nat "selected").toOption.getD 0]?

/-- Visible structural children of a `Wire.toJson` node: excludes collapsed disclosure bodies,
unselected tabs, and unshown split columns. -/
private def visibleWireChildren (j : Json) : Array Json :=
  if jsonHidden j then #[]
  else
    let kids := (j.getObjValAs? (Array Json) "c").toOption.getD #[]
    match jsonTag j with
    | "disclosure" =>
      if (j.getObjValAs? Bool "expanded").toOption == some true then kids else #[]
    | "tabs" =>
      match selectedTab j kids with
      | some k => #[k]
      | none => #[]
    | "split" =>
      let shown := (j.getObjValAs? Nat "shown").toOption.getD 0
      match kids[shown]? with
      | some k => #[k]
      | none => #[]
    | _ => kids

/-- First-level visible overlays (`sheet` / `alert`) presented inside `j`, mirroring `Wire.Elem.overlays`. -/
private partial def visibleWireOverlays (j : Json) : Array Json := Id.run do
  let mut out : Array Json := #[]
  for k in visibleWireChildren j do
    if jsonHidden k then continue
    if jsonIsOverlay k then
      out := out.push k
    else
      for o in visibleWireOverlays k do
        out := out.push o
  return out

/-- Resolves a `Wire.toJson` snapshot to the active visible presentation and uncovered tab-bar labels,
mirroring `LeanNative.Journey.Wire.scene`. -/
private partial def resolveVisibleScene (j : Json) : Array String × Json :=
  let (tabLabels, base) := selectBase j #[]
  descend base tabLabels
where
  selectBase (cur : Json) (tabs : Array String) : Array String × Json :=
    if jsonHidden cur then (tabs, cur)
    else
      let kids := (cur.getObjValAs? (Array Json) "c").toOption.getD #[]
      match jsonTag cur with
      | "tabs" =>
        let ls := (cur.getObjValAs? (Array String) "labels").toOption.getD #[]
        match selectedTab cur kids with
        | some k => selectBase k ls
        | none => (ls, cur)
      | "split" =>
        let shown := (cur.getObjValAs? Nat "shown").toOption.getD 0
        match kids[shown]? with
        | some k => selectBase k tabs
        | none => (tabs, cur)
      | _ => (tabs, cur)
  descend (cur : Json) (tabs : Array String) : Array String × Json :=
    let os := visibleWireOverlays cur
    match os.find? (fun o => jsonTag o == "alert") with
    | some a => (#[], a)
    | none =>
      match os.back? with
      | some s => descend s #[]
      | none => (tabs, cur)

/-- List-row action buttons (`decor.swipe`, `decor.menu`, `decor.pointer`) are hidden in UIKit
(`Render.lean`'s `LNRowActions`: `hidden = YES`, `accessibilityElementsHidden = YES`). -/
private def isHiddenListAction (inList : Bool) (j : Json) : Bool :=
  if !inList || jsonTag j != "button" then false
  else
    match j.getObjVal? "decor" with
    | .error _ => false
    | .ok decor =>
      let swipe := (decor.getObjValAs? String "swipe").toOption.getD "none"
      let inMenu := (decor.getObjValAs? Bool "menu").toOption.getD false
      let pointer := (decor.getObjValAs? String "pointer").toOption.getD ""
      (swipe == "leading" || swipe == "trailing") || inMenu || !pointer.isEmpty

/-- Extracts all non-empty visible strings from a `Wire.toJson` snapshot in depth-first order, skipping
off-screen and hidden nodes (unselected tabs, unshown split columns, screens covered by sheets/alerts,
collapsed disclosure bodies, hidden list-row swipe/menu/pointer actions, and masked secure input values). -/
partial def collectWireTexts (j : Json) : Array String := Id.run do
  let pushUnique (arr : Array String) (s : String) : Array String :=
    let t := s.trimAscii.toString
    if t.isEmpty || arr.contains t then arr else arr.push t
  let rec walk (inList : Bool) (n : Json) (acc : Array String) : Array String := Id.run do
    if jsonHidden n || isHiddenListAction inList n then return acc
    let mut acc := acc
    let str? (k : String) : Option String := (n.getObjValAs? String k).toOption
    let tag := jsonTag n
    match tag with
    | "text" =>
      if let some s := str? "s" then acc := pushUnique acc s
    | "button" | "toggle" | "progress" | "share" | "link" =>
      if let some l := str? "label" then acc := pushUnique acc l
    | "labeled" =>
      if let some l := str? "label" then acc := pushUnique acc l
      if let some v := str? "value" then acc := pushUnique acc v
    | "input" =>
      if let some l := str? "label" then acc := pushUnique acc l
      let kind := (str? "kind").getD "plain"
      let v := (str? "value").getD ""
      let p := (str? "placeholder").getD ""
      if kind == "secure" then
        if v.isEmpty then acc := pushUnique acc p
      else
        acc := pushUnique acc (if v.isEmpty then p else v)
    | "field" =>
      let v := (str? "value").getD ""
      let p := (str? "placeholder").getD ""
      acc := pushUnique acc (if v.isEmpty then p else v)
    | "picker" =>
      if let some l := str? "label" then acc := pushUnique acc l
      let opts := ((n.getObjValAs? (Array String) "options").toOption).getD #[]
      let sel := ((n.getObjValAs? Nat "selected").toOption).getD 0
      if let some chosen := opts[sel]? then acc := pushUnique acc chosen
    | "stepper" =>
      if let some l := str? "label" then acc := pushUnique acc l
      let d := (str? "detail").getD ""
      if !d.isEmpty then acc := pushUnique acc d
      else if let some v := (n.getObjValAs? Nat "value").toOption then acc := pushUnique acc s!"{v}"
    | "section" =>
      if let some h := str? "header" then acc := pushUnique acc h
      if let some f := str? "footer" then acc := pushUnique acc f
    | "screen" | "sheet" | "disclosure" =>
      if let some t := str? "title" then acc := pushUnique acc t
    | "alert" | "empty" =>
      if let some t := str? "title" then acc := pushUnique acc t
      if let some m := str? "message" then acc := pushUnique acc m
    | "tabs" =>
      let ls := ((n.getObjValAs? (Array String) "labels").toOption).getD #[]
      for l in ls do acc := pushUnique acc l
    | _ => pure ()
    let childInList := inList || tag == "list"
    for k in visibleWireChildren n do
      if !jsonIsOverlay k then
        acc := walk childInList k acc
    return acc
  if jsonHidden j then return #[]
  let (tabLabels, active) := resolveVisibleScene j
  let mut acc : Array String := #[]
  for l in tabLabels do acc := pushUnique acc l
  return walk false active acc

/-- Captures a screenshot (`<name>.png` on Simulator, `<name>.wire.json` in `Mode.wire`) paired with an English
visual QA claim, recording `{ name, claim, atMs }` in `journeys.json` while keeping `"screenshots"` intact. -/
def checkpoint (name : String) (claim : String) : UI Unit := do
  shot name
  let d ← read
  let atMs := (← IO.monoMsNow) - (← d.journeyStartMs.get)
  let stepTitle := ((← d.activeStep.get).map (·.title)).getD ""
  let (wireSnap, visTexts) ←
    if d.mode == .wire then
      match d.screenshots with
      | some dir =>
        let p := System.FilePath.mk dir / s!"{name}.wire.json"
        if ← p.pathExists then
          match Json.parse (← IO.FS.readFile p) with
          | .ok j => pure (some s!"screenshots/{name}.wire.json", collectWireTexts j)
          | .error _ => pure (some s!"screenshots/{name}.wire.json", #[])
        else pure (none, #[])
      | none => pure (none, #[])
    else pure (none, #[])
  let cp : CheckpointRecord := {
    name := name, claim := claim, atMs := atMs,
    step := stepTitle, wireSnapshot := wireSnap, visibleTexts := visTexts
  }
  d.checkpoints.modify (·.push cp)
  if let some st ← d.activeStep.get then
    d.activeStep.set (some { st with checkpoints := st.checkpoints.push cp })
  -- Do not record `checkpoint` as a step DSL action: a step containing only checkpoints is hollow.

/-- The appearance a simulator is not in (`simctl ui <udid> appearance` says `light` or `dark`). -/
def otherAppearance : String → Except String String
  | "light" => .ok "dark"
  | "dark" => .ok "light"
  | s => .error s!"not a simulator appearance: {(Json.str s).compress}"

/-- `xcrun simctl <args>`, its output trimmed; a failure says what simctl said. -/
def simctl (args : Array String) : IO String := do
  let out ← IO.Process.output { cmd := "/usr/bin/xcrun", args := #["simctl"] ++ args }
  if out.exitCode != 0 then
    failure s!"xcrun simctl {" ".intercalate args.toList}: {out.stderr.trimAscii}"
  return out.stdout.trimAscii.toString

/-- `themedCheckpoint`, with `run` in place of `xcrun simctl` (a test's stand-in) and `settle` seconds for the screen
to redraw after each appearance change. -/
def themedCheckpointWith (run : Array String → IO String) (name claim : String) (settle : Float := 0.3) :
    UI Unit := do
  checkpoint name claim
  if ← headless then return
  let some udid := (← IO.getEnv "LEANNATIVE_SIMULATOR_UDID").filter (!·.isEmpty)
    | failure s!"themedCheckpoint {name}: LEANNATIVE_SIMULATOR_UDID is not set (framework/native/ci/ui-tests sets it to the simulator it runs on)"
  let previous ← run #["ui", udid, "appearance"]
  let other ← match otherAppearance previous with
    | .ok o => pure o
    | .error e => failure s!"themedCheckpoint {name}: {e}"
  try
    discard <| run #["ui", udid, "appearance", other]
    pause settle
    shot s!"{name}-{other}"
  finally
    discard <| run #["ui", udid, "appearance", previous]
    pause settle

/-- `checkpoint name claim`, then in a simulator the same screen in the other appearance as one more screenshot,
`<name>-dark` (or `<name>-light` when the simulator is dark). The simulator is the one `ui-tests` runs on
(`LEANNATIVE_SIMULATOR_UDID`), never whichever happens to be booted, so journeys on other simulators of the same Mac
are not touched; its appearance is put back however the shot ends. Headless there is no appearance and it is
`checkpoint` alone, so the run's `SPEC.md` and the claims `journey-qa` judges are the same with either driver: the
second screenshot carries no claim of its own. -/
def themedCheckpoint (name claim : String) : UI Unit :=
  themedCheckpointWith simctl name claim

/-- Launches the app with explicit environment variables (`launch` without arguments also works directly). -/
def launchEnv (env : List (String × String)) : UI Unit :=
  launch env

private def retryStepSecs : UI Float := do
  return if (← headless) then 0.02 else 0.2

/-! ## Target resolution by visible English labels (with `Find` escape hatch for duplicate rows) -/

/-- Something `enter val into target` can type into: a visible field label (`String`), or an explicit `Find`. -/
class IntoField (α : Type) where
  toFind : α → Find
  describeTarget : α → String

instance : IntoField String where
  toFind := Find.field
  describeTarget s := (Json.str s).compress

instance : IntoField Find where
  toFind f := f
  describeTarget f := f.describe

/-- Something `click` / `tapButton` / `isEnabled` / `isDisabled` can address: a visible button label (`String`,
falling back to `.id`), or an explicit `Find`. -/
class IntoClick (α : Type) where
  candidates : α → List Find
  primary : α → Find
  describeTarget : α → String

instance : IntoClick String where
  candidates s := [.button s, .id s]
  primary s := .button s
  describeTarget s := (Json.str s).compress

instance : IntoClick Find where
  candidates f := [f]
  primary f := f
  describeTarget f := f.describe

/-- Something `turnOn` / `turnOff` can switch: a visible toggle label (`String`), or an explicit `Find`. -/
class IntoToggle (α : Type) where
  toFind : α → Find
  describeTarget : α → String

instance : IntoToggle String where
  toFind := Find.toggle
  describeTarget s := (Json.str s).compress

instance : IntoToggle Find where
  toFind f := f
  describeTarget f := f.describe

/-- Something `choose opt from target` can open: a visible picker label (`String`), or an explicit `Find`. -/
class IntoPicker (α : Type) where
  toFind : α → Find
  describeTarget : α → String

instance : IntoPicker String where
  toFind := Find.picker
  describeTarget s := (Json.str s).compress

instance : IntoPicker Find where
  toFind f := f
  describeTarget f := f.describe

/-- Something `see target is expected` can read: a visible `.labeled` row, input field, or `.id` (`String`), or an
explicit `Find`. -/
class SeeTarget (α : Type) where
  candidates : α → List Find
  describeTarget : α → String

instance : SeeTarget String where
  candidates s := [.labeled s, .field s, .id s]
  describeTarget s := (Json.str s).compress

instance : SeeTarget Find where
  candidates f := [f]
  describeTarget f := f.describe

/-- Something `seeNo target` can check for absence: a visible substring (`String`), or an explicit `Find`. -/
class SeeNoTarget (α : Type) where
  toFind : α → Find
  describeTarget : α → String

instance : SeeNoTarget String where
  toFind s := .text (escapeRegex s)
  describeTarget s := (Json.str s).compress

instance : SeeNoTarget Find where
  toFind f := f
  describeTarget f := f.describe

/-! ## Visible-English actions (auto-scrolling, auto-waiting, action-recorded) -/

/-- Enters `value` into `target` (auto-scrolling into view and replacing any previous text). -/
def enterInto [IntoField α] (value : String) (target : α) : UI Unit := do
  recordAction s!"enter {(Json.str value).compress} into {IntoField.describeTarget target}"
  type (IntoField.toFind target) value

/-- Resolves the first present candidate for `target` (polling briefly before delegating to the primary finder,
which auto-scrolls in XCTest). -/
private def resolveClickFind [IntoClick α] (target : α) (within : Float := 2.0) : UI Find := do
  let cands := IntoClick.candidates target
  match cands with
  | [single] => return single
  | _ =>
    let step ← retryStepSecs
    let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
    repeat
      for f in cands do
        if ← exists? f 0 then return f
      if (← IO.monoMsNow) ≥ deadline then break
      pause step
    return IntoClick.primary target

/-- Taps or clicks `target` (auto-scrolling into view and waiting until enabled). -/
def click [IntoClick α] (target : α) (times : Nat := 1) : UI Unit := do
  let suffix := if times > 1 then s!" ({times}×)" else ""
  recordAction s!"click {IntoClick.describeTarget target}{suffix}"
  let f ← resolveClickFind target
  tap f (times := times)

/-- Synonym for `click` on a visible button label (`tapButton "Create vault"`). -/
def tapButton (label : String) (times : Nat := 1) : UI Unit :=
  click label (times := times)

private def toggleStateOf (j : Json) : Option Bool :=
  match (j.getObjVal? "node").toOption.bind (fun n => (n.getObjValAs? Bool "on").toOption) with
  | some b => some b
  | none =>
    match (j.getObjValAs? String "value").toOption with
    | some "1" | some "true" => some true
    | some "0" | some "false" => some false
    | _ => none

/-- Sets toggle `target` to `on` (inspecting current state via `describe`, tapping iff `current != on`,
and failing if the toggle does not reach the requested state within timeout). -/
def setToggle [IntoToggle α] (target : α) (on : Bool) (within : Float := 10.0) : UI Unit := do
  let verb := if on then "turnOn" else "turnOff"
  let desc := IntoToggle.describeTarget target
  recordAction s!"{verb} {desc}"
  let f := IntoToggle.toFind target
  waitFor f within
  let info ← describe f
  match toggleStateOf info with
  | some cur =>
    if cur != on then
      tap f
      let want := if on then "on" else "off"
      let confirmWithin := max 0.0 (min within 3.0)
      let step ← retryStepSecs
      let deadline := (← IO.monoMsNow) + (confirmWithin * 1000).toUInt64.toNat
      let checkNow : UI (Except String Unit) := do
        let after ← describe f
        match toggleStateOf after with
        | some now =>
          if now == on then return .ok ()
          else
            let got := if now then "on" else "off"
            return .error s!"expected {desc} to turn {want}, but it stayed {got} after {confirmWithin} s"
        | none =>
          return .error s!"expected {desc} to turn {want}, but its toggle state could not be read after {confirmWithin} s"
      repeat
        match ← checkNow with
        | .ok () => return
        | .error _ => pure ()
        if (← IO.monoMsNow) ≥ deadline then
          match ← checkNow with
          | .ok () => return
          | .error err => failure err
        pause step
  | none =>
    failure s!"{desc} is not a toggle switch"

/-- Turns on toggle `target` (`turnOn "Auto backup"`). -/
def turnOn [IntoToggle α] (target : α) (within : Float := 10.0) : UI Unit :=
  setToggle target true within

/-- Turns off toggle `target` (`turnOff "Auto backup"`). -/
def turnOff [IntoToggle α] (target : α) (within : Float := 10.0) : UI Unit :=
  setToggle target false within

/-- Opens picker `target` and chooses `option` (`choose "Fast" from "Fee"`). -/
def chooseFrom [IntoPicker α] (option : String) (target : α) : UI Unit := do
  recordAction s!"choose {(Json.str option).compress} from {IntoPicker.describeTarget target}"
  let f := IntoPicker.toFind target
  tap f
  tap (.button option)

/-! ## Auto-polling English expectations with actual-vs-expected diagnostics -/

private def pollExpectation (within : Float) (attempt : UI (Except String Unit)) : UI Unit := do
  let step ← retryStepSecs
  let deadline := (← IO.monoMsNow) + (within * 1000).toUInt64.toNat
  let mut lastErr := "condition did not hold"
  repeat
    match ← attempt with
    | .ok () => return
    | .error err => lastErr := err
    if (← IO.monoMsNow) ≥ deadline then
      match ← attempt with
      | .ok () => return
      | .error err => failure err
    pause step
  failure lastErr

private def readFirstCandidate [SeeTarget α] (target : α) : UI (Option String) := do
  for f in SeeTarget.candidates target do
    if ← exists? f 0 then
      try
        return some (← text f 0)
      catch _ =>
        pure ()
  return none

/-- Auto-polls until `target` (`.labeled`, `.field`, or `.id`) shows exact string `expected`. -/
def seeIs [SeeTarget α] (target : α) (expected : String) (within : Float := 10.0) : UI Unit := do
  let desc := SeeTarget.describeTarget target
  recordAction s!"see {desc} is {(Json.str expected).compress}"
  pollExpectation within do
    match ← readFirstCandidate target with
    | some actual =>
      if actual == expected then return .ok ()
      else return .error s!"expected {desc} to show {(Json.str expected).compress}, but saw {(Json.str actual).compress}"
    | none =>
      return .error s!"expected {desc} to show {(Json.str expected).compress}, but {desc} did not appear within {within} s"

/-- Auto-polls until `target` shows a string containing `sub`. -/
def seeContains [SeeTarget α] (target : α) (sub : String) (within : Float := 10.0) : UI Unit := do
  let desc := SeeTarget.describeTarget target
  recordAction s!"see {desc} contains {(Json.str sub).compress}"
  pollExpectation within do
    match ← readFirstCandidate target with
    | some actual =>
      if (actual.find? sub).isSome then return .ok ()
      else return .error s!"expected {desc} to contain {(Json.str sub).compress}, but saw {(Json.str actual).compress}"
    | none =>
      return .error s!"expected {desc} to contain {(Json.str sub).compress}, but {desc} did not appear within {within} s"

/-- Auto-polls until `target` shows a string starting with `pfx`. -/
def seePrefix [SeeTarget α] (target : α) (pfx : String) (within : Float := 10.0) : UI Unit := do
  let desc := SeeTarget.describeTarget target
  recordAction s!"see {desc} starts with {(Json.str pfx).compress}"
  pollExpectation within do
    match ← readFirstCandidate target with
    | some actual =>
      if actual.startsWith pfx then return .ok ()
      else return .error s!"expected {desc} to start with {(Json.str pfx).compress}, but saw {(Json.str actual).compress}"
    | none =>
      return .error s!"expected {desc} to start with {(Json.str pfx).compress}, but {desc} did not appear within {within} s"

/-- Auto-polls until visible text containing `sub` appears anywhere on screen. -/
def seeText (sub : String) (within : Float := 10.0) : UI Unit := do
  recordAction s!"see {(Json.str sub).compress}"
  let f := Find.text (escapeRegex sub)
  unless ← exists? f within do
    failure s!"expected to see {(Json.str sub).compress} on screen, but it did not appear within {within} s"

/-- Auto-polls until `target` (a visible text substring or explicit `Find`) is absent from the screen. -/
def seeNo [SeeNoTarget α] (target : α) (within : Float := 5.0) : UI Unit := do
  let desc := SeeNoTarget.describeTarget target
  recordAction s!"seeNo {desc}"
  let f := SeeNoTarget.toFind target
  unless ← gone? f within do
    failure s!"expected {desc} not to appear on screen, but it was still visible after {within} s"

/-- Auto-polls until `target` appears and is enabled. -/
def isEnabled [IntoClick α] (target : α) (within : Float := 10.0) : UI Unit := do
  let desc := IntoClick.describeTarget target
  recordAction s!"isEnabled {desc}"
  let f ← resolveClickFind target (within := min within 2.0)
  pollExpectation within do
    let st ← state f
    if !st.present then
      return .error s!"expected {desc} to be enabled, but it was not on screen within {within} s"
    else if st.enabled then
      return .ok ()
    else
      return .error s!"expected {desc} to be enabled, but it stayed disabled for {within} s"

/-- Auto-polls until `target` appears and is disabled. -/
def isDisabled [IntoClick α] (target : α) (within : Float := 10.0) : UI Unit := do
  let desc := IntoClick.describeTarget target
  recordAction s!"isDisabled {desc}"
  let f ← resolveClickFind target (within := min within 2.0)
  pollExpectation within do
    let st ← state f
    if !st.present then
      return .error s!"expected {desc} to be disabled, but it was not on screen within {within} s"
    else if !st.enabled then
      return .ok ()
    else
      return .error s!"expected {desc} to be disabled, but it stayed enabled for {within} s"

/-! ## Scoped English Story & Sentence Syntax -/

scoped syntax "journey " str (ppSpace str)? ("(" "slug" " := " term ")")? " where" doSeq : term
scoped macro_rules
  | `(journey $t:str $s:str (slug := $sl) where $body) => `(mkEnglishJourney $t $s (some $sl) (do $body))
  | `(journey $t:str $s:str where $body) => `(mkEnglishJourney $t $s none (do $body))
  | `(journey $t:str (slug := $sl) where $body) => `(mkEnglishJourney $t "" (some $sl) (do $body))
  | `(journey $t:str where $body) => `(mkEnglishJourney $t "" none (do $body))

scoped syntax "step " termBeforeDo " do" doSeq : doElem
scoped macro_rules
  | `(doElem| step $claim:term do $body) => `(doElem| runStep $claim (do $body))

scoped syntax "enter " term " into " term : doElem
scoped macro_rules
  | `(doElem| enter $val:term into $target:term) => `(doElem| enterInto $val $target)

scoped syntax "choose " term " from " term : doElem
scoped macro_rules
  | `(doElem| choose $opt:term from $target:term) => `(doElem| chooseFrom $opt $target)

scoped syntax (name := seeIsWithin) (priority := high + 1) "see " term " is " term:max "(" ident " := " term ")" : doElem
scoped syntax (name := seeIsPlain) (priority := high) "see " term " is " term : doElem
scoped syntax (name := seeTextWithin) (priority := low + 1) "see " term:max "(" ident " := " term ")" : doElem
scoped syntax (name := seeTextPlain) (priority := low) "see " term : doElem

scoped macro_rules (kind := seeIsWithin)
  | `(doElem| see $target:term is $expected:term ($k:ident := $w:term)) =>
    if k.getId == `within then `(doElem| seeIs $target $expected (within := $w))
    else Macro.throwErrorAt k s!"unknown option `{k.getId}` (expected `within`)"

scoped macro_rules (kind := seeIsPlain)
  | `(doElem| see $target:term is $expected:term) => `(doElem| seeIs $target $expected)

scoped macro_rules (kind := seeTextWithin)
  | `(doElem| see $sub:term ($k:ident := $w:term)) =>
    if k.getId == `within then `(doElem| seeText $sub (within := $w))
    else Macro.throwErrorAt k s!"unknown option `{k.getId}` (expected `within`)"

scoped macro_rules (kind := seeTextPlain)
  | `(doElem| see $sub:term) => `(doElem| seeText $sub)

end LeanNative.Journey.English
