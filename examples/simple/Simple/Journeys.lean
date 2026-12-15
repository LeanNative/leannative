import LeanNative.Journey
import Simple.App

/-! # Simple's Journey v2 tour

Drives `Simple` strictly by visible labels and roles over the 10-op Journey v2 protocol
(zero `Ids.lean`, zero OCR, zero untrusted prose claims). Checks outcomes against
`Simple.update`, runs `auditVisual` against the `#if DEBUG` view inspector, captures
screenshots (including a dark-appearance variant of the counter/greeting state), and
emits deterministic `journeys.json`, `trace.json`, and `trace.md`:

    APP_DIR=examples/simple APP_ROOT=Simple SCHEME=Simple \
      UI_JOURNEY="$PWD/examples/simple/.lake/build/bin/journeys" framework/native/ci/ui-tests
-/

namespace Simple.Journeys
open LeanNative LeanNative.Journey

/-- Count, greet, toggle dark/light appearance, add and clear notes, and exercise `open`. -/
def tour : LeanNative.Journey :=
  { slug := "tour"
    run := do
      phase "launch" do
        launch
        expect (Target.text s!"Count: {app.init.count}")
        expectValue (Target.labeled "Greeting") (greeting app.init)
        expectEnabled (Target.button "Add") false
        expectEnabled (Target.button "Clear") false
        auditVisual
        discard <| capture "simple-launch"

      phase "counter-and-greeting" do
        tap (Target.button "+1") (times := 3)
        tap (Target.button "−1")
        let counted := [Msg.inc, .inc, .inc, .dec].foldl (fun m msg => update msg m) app.init
        oracleCheck "counted-model" counted.count 2
        expect (Target.text s!"Count: {counted.count}")
        enter (Target.field "Name") "Ada"
        let greeted := update (.name "Ada") counted
        expectValue (Target.labeled "Greeting") (greeting greeted)
        auditVisual
        discard <| capture "simple-counter"

      phase "dark-appearance" do
        configure { appearance := some "dark" }
        try
          let _ ← waitIdle
          auditVisual
          discard <| capture "simple-counter-dark"
        finally
          configure { appearance := some "light" }
          let _ ← waitIdle

      phase "notes-and-clear" do
        let items := ["Buy milk", "Prove it in Lean"]
        for item in items do
          enter (Target.field "Note") item
          tap (Target.button "Add")
        let noted := items.foldl (fun m item => update .addNote (update (.draft item) m)) app.init
        oracleCheck "notes-length" noted.notes.length 2
        for item in items do
          expect (Target.text item)
        expect (Target.text s!"{noted.notes.length} notes")
        auditVisual
        discard <| capture "simple-notes"
        tap (Target.button "Clear")
        for item in items do
          expectAbsent (Target.text item)
        expectEnabled (Target.button "Clear") false

      phase "open-site" do
        tap (Target.button "leannative.com")
        lifecycle .foreground
        let opened := update (.host (.opened true)) (update .openSite app.init)
        oracleCheck "opened-status-model" opened.status s!"opened {site}"
        expectValue (Target.labeled "Status") opened.status }

end Simple.Journeys

open Simple.Journeys in
def main (args : List String) : IO UInt32 :=
  LeanNative.Journey.main [tour] args
