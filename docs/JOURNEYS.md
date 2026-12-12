# Journeys and QA

A LeanNative journey (`LeanNative.Journey`) is a Lean program that runs on the host and drives the app through the
same labels a person and VoiceOver see. Every step checks outcomes against the app's own pure Lean `update`, with
no parallel `Ids.lean` catalog and no hand-rolled `waitUntil` polling loops. One journey executable produces four
outputs: a headless wire run with coverage, a living Markdown specification (`SPEC.md`), a Simulator run with
screenshots and video, and an automated evidence audit (`journey-qa`). With its default backend the audit matches
the quoted strings, numbers and approval/refusal words of each English claim against that claim's own recorded
text; it does not judge the screenshot or video images, and a claim with nothing it can check fails the run as
not judged rather than passing. See section 4 below.

## Visible-English VoiceOver selectors

`LeanNative.Journey.Find` (`framework/lean/LeanNative/Journey.lean`) addresses controls by their visible English
labels rather than synthetic identifiers. The generated Objective-C shell (`LeanNativeShell/Render.lean`,
`LeanNativeShell/Grammar.lean`) populates standard UIKit VoiceOver properties so assistive technology and XCTest
(`framework/native/testkit/LNDriver.m`, `LNTest.m`) see the same labels; `LeanNative.Journey.Wire` mirrors the
same resolution order when running headless.

| Selector | UIKit / VoiceOver binding (`Render.lean`, `Grammar.lean`) | Headless `Wire.lean` lookup order |
|---|---|---|
| `Find.field label` | `Render.lean` sets `control.accessibilityLabel = label.length ? label : placeholder` on create and update for `UITextField` / `UITextView` | `.input` label → `.input`/`.field` placeholder → `.id` |
| `Find.toggle label` | `Grammar.lean` sets `l.isAccessibilityElement = NO` and `sw.accessibilityLabel = n[@"label"]` (updated on re-render) | `.toggle` label → `.id` |
| `Find.picker label` | `Grammar.lean` sets `b.accessibilityLabel = n[@"label"]` and `b.accessibilityValue = chosenTitle` | `.picker` label → `.id` |
| `Find.labeled label` | `Grammar.lean` sets `l.isAccessibilityElement = NO`, `v.isAccessibilityElement = YES`, `v.accessibilityLabel = n[@"label"]`, `v.accessibilityValue = n[@"value"]` | `.labeled` label → `.id` |

The remaining `Find` constructors cover buttons (`Find.button`), tab items (`Find.tab`), alert actions
(`Find.alert`), navigation bars (`Find.nav`, `Find.back`), visible text regexes (`Find.text`, `Find.beginning`),
scoped containers (`Find.inside`), and explicit identifiers (`Find.id`).

### When to use visible labels vs. `Find.inside` and `.id`

- **Visible English labels (`String`) — the default.** Use visible labels for unique controls on screen. Passing a
  plain `String` to the English DSL verifies both the user-visible copy and the VoiceOver accessibility label on
  every run, without maintaining synthetic `Html.identified` strings across the view tree.
- **`Find.inside parentId child` — duplicate rows and compound controls.** When repeated rows share identical
  visible labels (for example, several `"Slot"` rows or `"Delete"` buttons, or a stepper's `"Increment"` /
  `"Decrement"` halves), attach `Html.identified` only to the enclosing row container and keep visible labels
  inside it:

  ```lean
  see (Find.inside "row-a" (.labeled "Slot")) is "Alpha"
  click (Find.inside "row-3" (.button "Delete"))
  ```

- **`Find.id` (`Html.identified`) — localized multi-language apps and unlabeled controls.** When an app ships
  translations and runs the same journey suite across locales, or when an icon-only button has no distinct visible
  label, pass an explicit `Find.id`. Every verb in `LeanNative.Journey.English` accepts either a `String` or an
  explicit `Find` via its target typeclasses (`IntoField`, `IntoClick`, `IntoToggle`, `IntoPicker`, `SeeTarget`,
  `SeeNoTarget`).

## Hybrid inline English DSL (`LeanNative.Journey.English`)

Importing `LeanNative.Journey.English` brings in scoped `do`-block syntax that pairs human-readable story and step
claims with executable UI steps. Existing `⟨"name", do ...⟩` journeys remain supported alongside it.

| Form | Behavior |
|---|---|
| `journey "Title" "Story" (slug := "...") where ...` | Declares a `Journey` with English `title` and `story` metadata (`story` and `slug` are optional; default slug is derived by `slugify`) |
| `step "Claim" do ...` | Groups actions under a claim, logs `✓`/`✗` with duration, records `{ title, startMs, endMs, passed, actions, checkpoints }` in `journeys.json`, and prefixes failures with `step "<claim>": ...` |
| `enter val into target` | Auto-scrolls to `target` (`Find.field` or explicit `Find`) and replaces its text |
| `click target` / `click target (times := n)` | Resolves visible button label (falling back to `.id`), auto-scrolls, waits until enabled, and taps (`tapButton` is a synonym) |
| `turnOn target` / `turnOff target` | Idempotent switch control: inspects current state via `describe` and taps only when the toggle differs from the requested state |
| `choose opt from target` | Opens picker `target` and selects visible option `opt` |
| `see target is expected` | Auto-polls `.labeled`, `.field`, or `.id` until exact match, reporting actual vs. expected on timeout (`seeContains`, `seePrefix`, and `(within := secs)` also available) |
| `see "substring"` | Auto-polls until visible text containing the substring appears on screen |
| `seeNo target` | Auto-polls until a visible text substring (or explicit `Find`) is absent |
| `isEnabled target` / `isDisabled target` | Auto-polls control state until present and enabled (or disabled) |
| `checkpoint "name" "Visual QA claim"` | Calls `shot name` (`<name>.png` on Simulator, `<name>.wire.json` + `visibleTexts` headless) and attaches `{ name, claim, atMs, step }` to `journeys.json` while keeping `"screenshots"` compatible with `export-evidence` |
| `themedCheckpoint "name" "Visual QA claim"` | `checkpoint`, then on a Simulator one more screenshot of the same screen in the other appearance (`<name>-dark`, or `<name>-light` on a dark simulator), taken on the simulator `LEANNATIVE_SIMULATOR_UDID` names (`ui-tests` sets it) and put back afterwards; it fails if that variable is unset rather than change whichever simulator is booted. Headless it is `checkpoint` alone, so `SPEC.md` and the claims `journey-qa` judges are the same on both drivers |

Standard `LeanNative.Journey` primitives (`launch`, `activate`, `home`, `failNext`, `log`, `expect`, `expectEq`)
compose freely inside `step` blocks, as do pure Lean expressions over the app's own `update`.

### Example: `examples/simple/Simple/Journeys.lean`

```lean
import LeanNative.Journey
import LeanNative.Journey.Wire
import LeanNative.Journey.English
import Simple.App

namespace Simple.Journeys
open LeanNative LeanNative.Journey LeanNative.Journey.English

/-- Count, greet, jot down two notes and clear them, then exercise the app's one shell capability (`open`). -/
def tour : Journey :=
  journey "Counting, greeting, notes, and opening the site"
    "A person launches Simple, counts up and down against the Lean model, types their name, jots down two notes and clears them, and asks the shell to open leannative.com."
    (slug := "tour")
  where
    step "Launching starts at Count: 0 with nobody greeted and note actions disabled" do
      launch
      see "Count: 0"
      see "Greeting" is "Nobody yet"
      isDisabled "Add"
      isDisabled "Clear"
      checkpoint "simple-launch" "The counter reads 'Count: 0' and the greeting reads 'Nobody yet'"

    step "Tapping '+1' three times and '−1' once matches the pure model update, and typing 'Ada' greets her" do
      click "+1" (times := 3)
      click "−1"
      let counted := [Msg.inc, .inc, .inc, .dec].foldl (fun m msg => update msg m) app.init
      see s!"Count: {counted.count}"
      enter "Ada" into "Name"
      see "Greeting" is "Hello, Ada"
      checkpoint "simple-counter" "The counter reads 'Count: 2' and the greeting reads 'Hello, Ada'"

    step "Adding 'Buy milk' and 'Prove it in Lean' lists them in order, and 'Clear' removes them" do
      for item in ["Buy milk", "Prove it in Lean"] do
        enter item into "Note"
        click "Add"
      see "Buy milk"
      see "Prove it in Lean"
      see "2 notes"
      checkpoint "simple-notes" "The notes read '2 notes', 'Buy milk' and 'Prove it in Lean'"
      click "Clear"
      seeNo "Buy milk"
      seeNo "Prove it in Lean"
      isDisabled "Clear"

    step "Opening 'leannative.com' asks the shell capability and reports its answer" do
      click "leannative.com"
      activate
      let opened := update (.host (.opened true)) (update .openSite app.init)
      see "Status" is opened.status

end Simple.Journeys

open Simple.Journeys in
def main (args : List String) : IO UInt32 :=
  LeanNative.Journey.main [tour] args (wire := some (LeanNative.Journey.Wire.app Simple.app))
```

## Writing an app's journeys: few, long, and the same on both drivers

These are the lessons of moving a real app's suite to the English DSL (winnowwallet/winnow-lean #176 and #177, a
Bitcoin wallet with a regtest node behind it). They are what this repository's examples now do.

**Few, long journeys.** A journey is a person's story through the app, not one feature per test: winnow went from
28 journeys to 5, each a sequence of `step` blocks that carries the state one step leaves into the next (a wallet
funded in step 1 is the one that pays in step 2). Each launch, each fixture start, and on a Simulator each
relaunch and settle is paid once per journey, so fewer journeys is most of the speed. native-demo here went from 9
journeys to 2, bluetooth-auth from 2 to 1 (a relaunch inside a journey is a `launch` step, not a new journey).

**The same journey on both drivers.** Every journey runs unchanged headless (`wire-journeys`: the app's own
`update` and `view` in a child process, with whatever real services the app needs) and on the Simulator
(`ui-tests` with `UI_JOURNEY`). Do not branch on `headless` to skip work on one of them: a step that cannot run on
both does not belong in a journey. The run's `SPEC.md` is then the same from either driver, which CI checks.

**Protocol-only coverage goes to unit suites.** What a journey would only check through the headless shell (a
capability made to fail with `failNext`, a driver's refusal timings, a parser, a wire format) is faster and more
precise as a test of its own. native-demo's headless-only `failNext` journey is now part of
`LeanNativeTest/English.lean`; winnow moved six journey modules' coverage into its records, backend and IO suites.
When you drop a journey, say in the pull request where each behaviour it covered is still tested.

**One shared fixture.** `ui-tests` and `wire-journeys` take the same `UI_BEFORE` / `UI_AFTER` hooks and pass the
`KEY=VALUE` lines the hook leaves in `<UI_OUT>/test-env` to the journeys, so one fixture script serves both
drivers. Start the expensive part once and let every suite attach to it: winnow's `scripts/ui-fixture` reuses one
regtest `bitcoind` (named by an environment variable) for its regtest suites and its headless journeys instead of
one node per suite.

**Direct finders where the target is known.** A plain `String` target is resolved among several candidates
(`click "Send"` tries `Find.button` then `Find.id`; `see "Fee" is …` tries `Find.labeled`, `Find.field` and
`Find.id`), and each candidate it checks is one more round trip to XCTest's driver. When you know what the control is, say
so: `click (Find.button "Send")`, `see (Find.labeled "Fee") is "1 sat/vB"`. The recorded action still names the
visible label (`click the button Send`), which is what `journey-qa` matches step claims against. Lean cannot infer
`.button` through the DSL's target classes, so write `Find.button` in full, or give it a short name in the app's
journeys (winnow's `btn` and `lbl`).

**What the screenshot shows is what the claim is about.** A headless snapshot holds the whole view tree; a
Simulator screenshot holds what fits on the screen. Before a `checkpoint` whose claim quotes text below the fold,
`scrollTo` it (bluetooth-auth scrolls to 'Forget' before `bluetooth-auth-remembered`). `journey-qa --require-png`
reads the PNG with Vision OCR and fails the run when it is not there.

**Appearance variants without touching other simulators.** `themedCheckpoint` takes the dark (or light) variant on
the simulator `ui-tests` chose, by `LEANNATIVE_SIMULATOR_UDID`, so journeys running on other simulators of the same
Mac are left alone. Use it for the few screens whose look you want in both appearances.

**A committed spec, checked.** Commit the `--spec` output beside the app (these examples keep
`examples/<example>/JOURNEYS_SPEC.md`) and have CI diff the run's `SPEC.md` against it, headless and after the
Simulator run:

```bash
APP_DIR=examples/simple framework/native/ci/wire-journeys journeys --spec --spec-out "$PWD/examples/simple/JOURNEYS_SPEC.md"
```

**Strict audit on both runs.** Run `journey-qa --backend heuristic` on the headless bundle and
`journey-qa --backend heuristic --require-png` on the Simulator's, and never pass `--allow-unjudged`: a claim the
rules cannot judge is a claim to rewrite (quote the on-screen text it is about, and keep negations such as
"missing" or "not" out of the unquoted words).

**Remove what nothing uses.** End-to-end flags and fault hooks kept "just in case" are code paths the journeys do
not run; winnow removed its `Faults.check` hooks and seven unused `WINNOW_E2E_*` flags.

**One sequential CI job.** Check out once, build the Lean once, build the Debug Simulator app once and reuse it
(`UI_PREPARED=1` with the same `DERIVED_DATA`) for the UI tests and the journeys, then media and release checks, in
one job rather than parallel jobs or shards that each repeat the checkout and builds and queue for runners.
GitHub runs at most five macOS jobs at a time for an organization. A job that must run on a different runner
stays separate: this repository's `ui-catalyst` drives the runner's own mouse and keyboard, so it stays on
GitHub's runner while `check` may run on a self-hosted Mac.

What winnow measured (winnow-lean #177's description, before on its #175 CI run):

| Suite | Before | After |
|---|---|---|
| Headless journeys | 28 journeys, 6 min 53 s | 5 journeys, 69–82 s |
| Regtest suites and headless journeys | one `bitcoind` per suite (`app / lean` job 9 min 24 s) | one shared `bitcoind`, 4 min 24 s |
| Simulator journeys | 14 journeys on 3 shards: 14 min 54 s of XCTest, 28 min 50 s of runner time, 24 min 07 s wall | 5 journeys in one job: 10 min 20 s of XCTest, 11 min 06 s wall |

## Four outputs from one journey

Passing `wire := some (LeanNative.Journey.Wire.app myApp)` to `LeanNative.Journey.main` lets the same executable
produce four independent artifacts:

| Output | How to run | What it produces |
|---|---|---|
| **1. Headless wire + coverage** | `<exe> --wire <dir>` or `APP_DIR=… framework/native/ci/wire-journeys journeys` | `journeys.json`, `screenshots/<name>.wire.json` (visible wire trees), and `coverage.json` (`total`, `neverMsgs`, `neverCmds`, per-journey `msgs`/`cmds`/`caps`) |
| **2. Living Markdown spec** | Simulator `ui-tests` (automatic on pass) or `<exe> --spec [--spec-out SPEC.md] [--spec-stdout] [dir]` | Deterministic `SPEC.md` listing each journey's title, story, executed steps (`✓`/`✗`), and visual checkpoints |
| **3. Simulator UI tests + media** | `APP_DIR=… APP_ROOT=… SCHEME=… UI_JOURNEY=<exe> framework/native/ci/ui-tests` then `journey-media` | `journeys.json`, `SPEC.md` (on pass), real `screenshots/<name>.png`, `.xcresult`, browser-ready MP4, and `journey-provenance.json` (version 2, SHA-256 verified) |
| **4. QA audit** | `framework/native/ci/journey-qa <bundle-dir> [--media <media-dir>] [--require-png] [--require-video] [--report <out.json>]` | Default backend: checks bundle structure, requires each English claim to be supported by its own snapshot text or step trace (a claim it cannot judge fails the run unless `--allow-unjudged`), then runs three negative controls (`leannative.journey-qa-report/1`). Judging screenshot images needs an external model backend to be configured |

### 1. Headless wire run (`--wire` and `coverage.json`)

In `Mode.wire` (`--wire` or `LEANNATIVE_DRIVER=wire`), the journey executable spawns itself as `--wire-app <port>`
with the compiled app and `LeanNative.Journey.Wire.Shell` (a file-backed Keychain, sandboxed paths under
`LEANNATIVE_WIRE_DIR`, clipboard, and scripted capability faults via `failNext`). No simulator or XCTest is needed,
so it runs on Linux and macOS in seconds.

When the run finishes, `LeanNative.Journey.writeCoverage` writes `<dir>/coverage.json` tallying every `Msg`, `Cmd`,
and shell capability observed during the run alongside `neverMsgs` and `neverCmds` when the app provides
`Native.Tagging` (via `LeanNative.TagDeriving`).

### 2. Living Markdown specification (`--spec`)

```bash
examples/simple/.lake/build/bin/journeys --spec --spec-out SPEC.md /tmp/simple-spec
```

Passing simulator runs (`Mode.xctest`) emit the exact same `SPEC.md` automatically alongside `journeys.json`
(and also write `--spec-out <path>` when passed), so simulator-only apps can check `diff -u SPEC.md <dir>/SPEC.md`
directly without running `--wire`.

`--spec` runs the journeys headless (when `wire` is provided and `LEANNATIVE_DRIVER` is unset) and emits
deterministic Markdown via `LeanNative.Journey.renderSpecMarkdown` to `<dir>/SPEC.md` (and to `--spec-out <path>`,
or stdout with `--spec-stdout`, sending progress lines to stderr). Checking `diff -u SPEC.md <generated>` in CI
guarantees that the specification matches the executed journeys rather than stale prose.

### 3. Simulator `ui-tests` and `journey-media`

```bash
APP_DIR=examples/simple APP_ROOT=Simple SCHEME=Simple \
  UI_JOURNEY="$PWD/examples/simple/.lake/build/bin/journeys" \
  framework/native/ci/ui-tests
```

On macOS with Xcode, `ui-tests` drives the built UIKit app through `LNDriver.m` on a throwaway iOS Simulator,
capturing real PNG screenshots at every `checkpoint`, writing `SPEC.md` on pass, and recording the screen. When
`LEAN_COV_FILE` and `LEAN_COV_SITES` are set in the caller's environment, `ui-tests` and `Journey.launch`
automatically forward them into the simulator app's launch environment (without forwarding `LEAN_COV_DEFER_INIT`)
so instrumented simulator builds record source-level coverage directly. `export-evidence` and
`journey-media` verify every screenshot and transcode the recording into a browser-ready MP4 with
`journey-provenance.json` (version 2), hashing every file and refusing any run that did not pass.

### 4. Evidence audit and its negative controls (`journey-qa`)

```bash
framework/native/ci/journey-qa /tmp/simple-wire --report /tmp/simple-qa.json
framework/native/ci/journey-qa "$SIM_RUN" --media "$MEDIA_DIR" --require-png --require-video
```

What `journey-qa` checks depends on the backend. The default backend (`heuristic`, which is what `--backend auto`
selects unless `--cmd` / `JOURNEY_QA_CMD` is set, or `JOURNEY_QA_ENABLE_API=1` is set together with an API key)
runs only the text rules in items 1–2 below. It does not look at the screenshot or video images: PNG and MP4 files
are checked for valid headers only, except that on macOS the text Vision OCR reads in a PNG is part of that
checkpoint's text. A claim passes only when the rules can tie it to its own evidence; a claim they can neither
confirm nor refute is reported as NOT JUDGED, and with the heuristic backend that fails the run. The last line and
the report say so each time:

```
journey-qa: passed (1 journeys, 4 steps, 3 checkpoints; backend=heuristic: text rules only: quoted strings,
numbers and approval/refusal words in the claims were matched against the recorded text; the rest of each sentence
was not checked, and the screenshots and video were NOT judged; negative control: 3 sabotaged variants, none passed)
```

The audit of English claims against the screenshot images runs only when an external model backend is configured
(`--backend gemini|anthropic|openai` with the matching API key, or `--backend cmd`). The text rules run first and
their rejections stand; the backend's verdict then decides, including for the claims the rules left unjudged
(`left_to_backend` in the report). The API backends are sent up to eight checkpoint PNGs together with the claims
and trace; a `cmd` judge (`--cmd <command>` or `JOURNEY_QA_CMD`) receives the bundle JSON on stdin, which names the
PNG paths. No backend is sent video frames; for the MP4 only the path, duration, and dimensions are passed on.

1. **Structural and temporal integrity.** Checks that `journeys.json` exists and every journey and step passed;
   every `step` executed at least one recorded DSL action and the journey executed verification assertions (`see`,
   `seeNo`, `isEnabled`, `isDisabled`); every `checkpoint` appears in top-level `screenshots`, carries a claim, has
   monotonic `atMs` within its enclosing step, has the same claim where its step records it, and has a valid
   non-empty `.png` or `.wire.json`; and any MP4 recording has a positive `mvhd` duration and `tkhd` dimensions.
2. **Claim support.** Each claim is compared with its own evidence and nothing else in the bundle. A checkpoint's
   evidence is the text of its own snapshot: `<name>.wire.json` and `visibleTexts` in wire mode, and for a Simulator
   `.png` the text macOS Vision OCR reads in it (`VNRecognizeTextRequest`, compiled from pure Objective-C with no
   Swift and no third-party packages). On macOS, a helper build failure or OCR error/timeout fails the run rather
   than silently yielding no text; the helper is installed under a fixed executable name (`leannative-vision-ocr`)
   so macOS keeps its compiled Vision model cache across runs (after the first one-time on-device compilation for a
   machine and macOS build, OCR finishes in a fraction of a second per screenshot). A step's evidence is its own
   recorded DSL actions, apart from `checkpoint`
   actions, which only repeat claims. Three kinds of thing in a claim are checked:
   - a quoted string (`"…"` or `'…'`) must occur with the same case in one evidence string, on word boundaries;
   - numbers (any word with a digit in it) and approval/refusal words (`approved`, `refused`, `rejected`, …)
     outside quotes: in each stretch of the claim between quotes, the words from the first of these to the last
     are taken as one quotation and must occur word for word and in order, case and punctuation aside, in one
     evidence string. A single such word must occur there next to the word before it or after it in the claim, so
     `Count: 2` is supported by a screen showing "Count: 2" and not by one showing "2 notes".

   Any of these that the evidence does not support fails the run, with every backend. The rest of the sentence is
   not checked: `'Clear' is disabled` is supported by a screen that shows "Clear". Three kinds of claim are NOT
   JUDGED: one with no quoted string, number or approval/refusal word; one with a negation outside quotes (`not`,
   `no`, `without`, …), since the rules cannot tell what it denies; and a checkpoint whose snapshot yielded no
   text (a PNG where OCR did not run or read nothing; the DSL trace does not stand in for the screen). A journey
   with no steps or checkpoints is not judged either.

   With the heuristic backend a run with a NOT JUDGED claim exits 1, naming the claims. Make the claim checkable
   by quoting the on-screen text it is about (`checkpoint "simple-counter" "The counter reads 'Count: 2' and the
   greeting reads 'Hello, Ada'"`), or configure a model backend. `--allow-unjudged` instead passes the run with a
   warning; the report then has `"judged_by": "heuristic"` and the claims under `"unjudged"`, and the last line
   reads `passed with N claim(s) NOT JUDGED (--allow-unjudged)`. This repository's CI does not set it.
3. **Negative controls.** Enabled by default on every run. `journey-qa` clones the passing bundle into three
   sabotaged variants: `counterfactual-claim` replaces the first checkpoint's claim with a fixed sentence quoting
   the text "SABOTAGED COUNTERFACTUAL VAULT BREACH 987654" and the numbers 987654 and 999999;
   `hollow-step-actions` empties the recorded DSL actions of the first step; `unsupported-fluent-claim` replaces
   the first checkpoint's claim with "The word *w* is nowhere on this screen", *w* being a word that is on it: a
   fluent false sentence with nothing for the text rules to check. The text rules must reject the first two and
   must report the third as not judged, never as supported. A model or cmd backend, when one is active, must
   reject the first and the third. Otherwise `journey-qa` exits 1. The control sabotages only claim text and the
   action list, never a screenshot or the video, and it has no variant that swaps two checkpoints' claims or
   flips approval to refusal: such a change can be true of a bundle, so those are tested on a fixed bundle in
   `framework/scripts/tests/test_journey_qa_falsified.py` instead.

The report (`--report`, schema `leannative.journey-qa-report/1`, written for a failed run too) records `backend`,
`judged_by`, `judgement` (the sentence above), `images_judged`, `video_judged`, `ocr_pngs`,
`claims_supported_by_text_rules`, `unjudged`, `left_to_backend`, `allow_unjudged`, and each negative-control
variant's outcome. Run `framework/native/ci/journey-qa --help` for all options.

## Framework tests

The framework's own checks (`make check`, `cd framework/lean && lake test`) run:

- `LeanNativeTest/English.lean`: verifies `Render.lean` and `Grammar.lean` VoiceOver Objective-C output,
  `Html.allIds`, `slugify`, visible-English selectors, idempotent toggles, `Find.inside` duplicate-row
  disambiguation, `--spec` / `--spec-out` byte identity, step-prefixed failure diagnostics, `themedCheckpoint`
  (headless, light and dark simulators against a stand-in `simctl`, and no `LEANNATIVE_SIMULATOR_UDID`),
  `failNext` against a small Keychain app, and refused steps.
- `framework/scripts/tests/test_journey_qa.py`: verifies `journey-qa` pass cases, structural and claim failures,
  hollow-step rejection, and negative-control enforcement against both honest and rubber-stamp external judges.
- `framework/scripts/tests/test_journey_qa_falsified.py`: falsifies a passing three-screen bundle one way at a
  time (a quoted value or number changed, approval and refusal flipped, a fluent false sentence, two checkpoints'
  claims swapped, a step's actions emptied) and checks that the heuristic backend rejects each or reports it not
  judged and fails, and what `--allow-unjudged` records.
