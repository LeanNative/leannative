import LeanNative.Journey
import LeanNative.Journey.Wire
import LeanNative.Journey.English
import Simple.App

/-! # Simple's journey: an inline English story driven by visible UI labels

    APP_DIR=examples/simple APP_ROOT=Simple SCHEME=Simple \
      UI_JOURNEY="$PWD/examples/simple/.lake/build/bin/journeys" framework/native/ci/ui-tests

or headless against the app's own `update` and `view` (LeanNative.Journey.Wire), emitting `SPEC.md`:

    examples/simple/.lake/build/bin/journeys --spec /tmp/simple-wire

Every step addresses only the visible English words on screen — no parallel `Ids.lean` catalog and no raw
`waitUntil` polling closures — while still checking outcomes against `Simple.update`. -/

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
