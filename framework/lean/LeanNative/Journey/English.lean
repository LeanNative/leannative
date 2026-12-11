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
Passing `--spec` (and optional `--spec-out SPEC.md`) to `Journey.main` runs headless and emits a deterministic
Markdown living specification directly from the passing journeys. -/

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

/-- Extracts all non-empty visible strings from a `Wire.toJson` snapshot in depth-first order. -/
partial def collectWireTexts (j : Json) : Array String := Id.run do
  let mut acc : Array String := #[]
  let pushUnique (arr : Array String) (s : String) : Array String :=
    let t := s.trimAscii.toString
    if t.isEmpty || arr.contains t then arr else arr.push t
  let str? (k : String) : Option String := (j.getObjValAs? String k).toOption
  let tag := (str? "t").getD ""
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
    let v := (str? "value").getD ""
    let p := (str? "placeholder").getD ""
    acc := pushUnique acc (if v.isEmpty then p else v)
  | "field" =>
    let v := (str? "value").getD ""
    let p := (str? "placeholder").getD ""
    acc := pushUnique acc (if v.isEmpty then p else v)
  | "picker" =>
    if let some l := str? "label" then acc := pushUnique acc l
    let opts := ((j.getObjValAs? (Array String) "options").toOption).getD #[]
    let sel := ((j.getObjValAs? Nat "selected").toOption).getD 0
    if let some chosen := opts[sel]? then acc := pushUnique acc chosen
  | "stepper" =>
    if let some l := str? "label" then acc := pushUnique acc l
    let d := (str? "detail").getD ""
    if !d.isEmpty then acc := pushUnique acc d
    else if let some v := (j.getObjValAs? Nat "value").toOption then acc := pushUnique acc s!"{v}"
  | "section" =>
    if let some h := str? "header" then acc := pushUnique acc h
    if let some f := str? "footer" then acc := pushUnique acc f
  | "screen" | "sheet" | "disclosure" =>
    if let some t := str? "title" then acc := pushUnique acc t
  | "alert" | "empty" =>
    if let some t := str? "title" then acc := pushUnique acc t
    if let some m := str? "message" then acc := pushUnique acc m
  | "tabs" =>
    let ls := ((j.getObjValAs? (Array String) "labels").toOption).getD #[]
    for l in ls do acc := pushUnique acc l
  | _ => pure ()
  if let .ok kids := j.getObjValAs? (Array Json) "c" then
    for k in kids do
      for s in collectWireTexts k do
        acc := pushUnique acc s
  return acc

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
  recordAction s!"checkpoint {(Json.str name).compress} {(Json.str claim).compress}"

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

/-- Sets toggle `target` to `on` (inspecting current state via `describe` and tapping iff `current != on`). -/
def setToggle [IntoToggle α] (target : α) (on : Bool) (within : Float := 10.0) : UI Unit := do
  let verb := if on then "turnOn" else "turnOff"
  recordAction s!"{verb} {IntoToggle.describeTarget target}"
  let f := IntoToggle.toFind target
  waitFor f within
  let info ← describe f
  match toggleStateOf info with
  | some cur =>
    if cur != on then
      tap f
      let step ← retryStepSecs
      let deadline := (← IO.monoMsNow) + 3000
      repeat
        let after ← describe f
        if toggleStateOf after == some on then return
        if (← IO.monoMsNow) ≥ deadline then break
        pause step
  | none =>
    failure s!"{IntoToggle.describeTarget target} is not a toggle switch"

/-- Turns on toggle `target` (`turnOn "Auto backup"`). -/
def turnOn [IntoToggle α] (target : α) : UI Unit :=
  setToggle target true

/-- Turns off toggle `target` (`turnOff "Auto backup"`). -/
def turnOff [IntoToggle α] (target : α) : UI Unit :=
  setToggle target false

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
