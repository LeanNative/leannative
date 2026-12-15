import LeanNative.Journey
import NativeDemo.App

/-! # NativeDemo's Journey v2 suite

Drives `NativeDemo` strictly by visible labels and roles over the 10-op Journey v2 protocol
(zero `Ids.lean`, zero regexes, zero OCR, zero untrusted prose claims), checking outcomes
against `NativeDemo.update`, running `auditVisual`, and capturing screenshots (including
both light and dark appearances of the Widgets tab):

    APP_DIR=examples/native-demo APP_ROOT=NativeDemo SCHEME=NativeDemo \
      UI_JOURNEY="$PWD/examples/native-demo/.lake/build/bin/journeys" framework/native/ci/ui-tests
-/

namespace NativeDemo.Journeys
open LeanNative LeanNative.Journey

private def captionText : String :=
  "This screen is Lean compiled to C, running inside the iOS app."

private def hasTextPrefix (snap : Snapshot) (pfx : String) : Bool :=
  snap.nodes.any fun n => n.role == .text && n.label.startsWith pfx

/-- Demo tab: counting against `update`, typing, `digits`, keys, refused actions, and background/foreground. -/
def demo : LeanNative.Journey :=
  { slug := "demo"
    run := do
      phase "launch" do
        launch
        expect (Target.text s!"Count: {app.init.count}")
        expect (Target.text "Nobody yet")
        auditVisual
        discard <| capture "journey-demo"

      phase "count-and-greet" do
        tap (Target.button "+1") (times := 2)
        let after := [Msg.inc, .inc].foldl (fun m msg => update msg m) app.init
        oracleCheck "count-after-2" after.count 2
        expect (Target.text s!"Count: {after.count}")
        for (name, greeting) in [("Ada", "Hello, Ada"), ("Grace Hopper", "Hello, Grace Hopper"), ("", "Nobody yet")] do
          enter (Target.field "Name") name
          expect (Target.text greeting)

      phase "count-digits-and-caption" do
        tap (Target.button "+1") (times := 10)
        expect (Target.text "Count: 12")
        let countLabel ← readValue (Target.text "Count: 12")
        oracleCheck "count-digits" (digits countLabel) (some 12)
        expect (Target.text captionText)
        let capLabel ← readValue (Target.text captionText)
        oracleCheck "caption-no-digits" (digits capLabel) none
        auditVisual

      phase "hardware-keys" do
        pressKey "cmd+k"
        expect (Target.text "Count: 13")
        pressKey "down"
        expect (Target.text "Count: 14")

      phase "refused-actions" do
        launch
        let refused (body : Flow Unit) : Flow (Option String) := do
          try body; return none catch e => return some (toString e)
        let some whyMissing ← refused (tap (Target.button "noSuchControl") (timeoutMs := 1500))
          | failure "tapping a missing control succeeded"
        log s!"missing control: {whyMissing}"
        expectAbsent (Target.button "noSuchControl")
        tap (Target.button "Start")
        expectEnabled (Target.button "Start") false
        let some whyDisabled ← refused (tap (Target.button "Start") (timeoutMs := 1500))
          | failure "tapping the disabled Start succeeded"
        log s!"disabled control: {whyDisabled}"
        expect (Target.text "Count: 0")

      phase "background-foreground" do
        expectAbsent (Target.text "went to the background")
        lifecycle .background
        lifecycle .foreground
        expect (Target.text "went to the background")
        expect (Target.text "back in the foreground") }

/-- Widgets tab: light/dark appearance, sheet button + drag dismiss, alert, Copies stepper
held on each half via visible `Target.stepper "Copies"`, and Probes tab scroll + invoke. -/
def widgets : LeanNative.Journey :=
  { slug := "widgets"
    run := do
      phase "widgets-open" do
        launch
        tap (Target.tab "Widgets")
        expectValue (Target.labeled "Fee priority") (["Low", "Medium", "High"][app.init.fee]!)
        expectValue (Target.labeled "Copies") s!"{app.init.copies}"
        auditVisual
        discard <| capture "journey-widgets"

      phase "widgets-dark" do
        configure { appearance := some "dark" }
        try
          let _ ← waitIdle
          auditVisual
          discard <| capture "journey-widgets-dark"
        finally
          configure { appearance := some "light" }
          let _ ← waitIdle

      phase "sheet-button" do
        tap (Target.button "Open sheet")
        expect (Target.text "Swipe down or tap Close.")
        tap (Target.button "Close")
        expectAbsent (Target.text "Swipe down or tap Close.")

      phase "sheet-drag" do
        tap (Target.button "Open sheet")
        expect (Target.text "Swipe down or tap Close.")
        drag (Target.text "Swipe down or tap Close.") 0 600
        expectAbsent (Target.text "Swipe down or tap Close.")
        expectValue (Target.labeled "Copies") s!"{app.init.copies}"

      phase "alert" do
        tap (Target.button "Alert")
        expect (Target.text "An alert")
        tap (Target.button "OK" (.inAlert "An alert"))
        expectAbsent (Target.button "OK" (.inAlert "An alert"))

      phase "stepper-hold" do
        let st := Target.stepper "Copies"
        scrollTo st
        let some stFrame ← frame st
          | failure "Copies stepper frame unavailable"
        press st 3 (offset := some { x := stFrame.width * 0.75, y := stFrame.height * 0.5 })
        expectValue (Target.labeled "Copies") "5"
        press st 3 (offset := some { x := stFrame.width * 0.25, y := stFrame.height * 0.5 })
        expectValue (Target.labeled "Copies") "1"

      phase "probes" do
        tap (Target.tab "Probes")
        scrollTo (Target.button "Push complete (the first notice)")
        expect (Target.button "Complete (none pending)")
        tap (Target.button "Push complete (the first notice)")
        waitUntil 20 "probe asking log line" do
          let snap ← snapshot
          return hasTextPrefix snap "asking: Push complete (the first notice)"
        waitUntil 20 "probe answer log line" do
          let snap ← snapshot
          return hasTextPrefix snap "Push complete (the first notice): "
        let snap ← snapshot
        oracleCheck "probe-asked-logged" (hasTextPrefix snap "asking: Push complete (the first notice)") true
        oracleCheck "probe-answer-logged" (hasTextPrefix snap "Push complete (the first notice): ") true }

end NativeDemo.Journeys

open NativeDemo.Journeys in
def main (args : List String) : IO UInt32 :=
  LeanNative.Journey.main [demo, widgets] args
