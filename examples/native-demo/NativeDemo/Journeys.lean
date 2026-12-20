import LeanNative.Journey
import LeanNative.Journey.English
import NativeDemo.App

/-! # native-demo's journeys: the test kit's driver from Lean on the host

The same app as ios/UITests/NativeDemoUITests.m (the kit's own tests, in Objective-C), driven instead by
`LeanNative.Journey.English` in the words on screen: two long journeys, one per kind of screen, on a simulator,
each check against the app's own `update`.

    APP_DIR=examples/native-demo APP_ROOT=NativeDemo SCHEME=NativeDemo \
      UI_JOURNEY="$PWD/examples/native-demo/.lake/build/bin/journeys" framework/native/ci/ui-tests

`JOURNEYS_SPEC.md` beside the package is the `SPEC.md` a passing run writes; CI checks it is current. -/

namespace NativeDemo.Journeys
open LeanNative LeanNative.Journey LeanNative.Journey.English

/-- The Demo tab: counting against the model, typing, text patterns, keys, refused steps, and the Home button. -/
def demo : Journey :=
  journey "Counting, typing, text patterns, keys, refused steps and the Home button on the Demo tab"
    "A person counts with '+1' as the Lean model does, types names into the greeting, finds the count and the caption by pattern, counts with the keyboard's keys, is refused a missing control and a disabled one, and sends the app to the background and back."
    (slug := "demo")
  where
    step "Launching shows 'Count: 0' and 'Nobody yet'" do
      launch
      see s!"Count: {app.init.count}"
      see "Nobody yet"
      checkpoint "journey-demo" "The Demo tab reads 'Count: 0' and 'Nobody yet'"

    step "Tapping '+1' twice gives the count the app's own update gives: 'Count: 2'" do
      click (Find.button "+1") (times := 2)
      let after := [Msg.inc, .inc].foldl (fun m msg => update msg m) app.init
      see s!"Count: {after.count}"
      expectEq "the model's count" after.count 2

    step "Typing replaces the name: 'Hello, Ada', then 'Hello, Grace Hopper', and an empty name is 'Nobody yet'" do
      for (name, greeting) in [("Ada", "Hello, Ada"), ("Grace Hopper", "Hello, Grace Hopper"), ("", "Nobody yet")] do
        enter name into "Name"
        see greeting

    step "Patterns: 'Count: 12' has two digits, and the caption ends in 'inside the iOS app.'" do
      let twoOrThreeDigits := Find.text "^Count: \\d{2,3}$"
      expect (!(← exists? twoOrThreeDigits)) "Count: 2 matched two or three digits"
      click (Find.button "+1") (times := 10)
      see "Count: 12"
      expectEq "the count, found by its pattern" (← text twoOrThreeDigits) "Count: 12"
      expectEq "the count's digits" (digits (← text twoOrThreeDigits)) (some 12)
      expectEq "a caption's digits" (digits (← text (.text "^This screen is Lean"))) none
      expectEq "the caption ending in a full stop" (← text (.text "inside the iOS app\\.$"))
        "This screen is Lean compiled to C, running inside the iOS app."
      expect (!(← exists? (.text "compiled to C\\."))) "an escaped full stop matched the comma after C"
      see "inside the iOS app."

    -- keys (`Html.key`): cmd-K and ↓ are '+1's, pressed on the hardware keyboard
    step "The keys 'cmd+k' and 'down' each count one: 'Count: 13', then 'Count: 14'" do
      pressKey "cmd+k"
      see "Count: 13"
      pressKey "down"
      see "Count: 14"

    -- keys over a field (`Html.keyOverField`): the command bar's field keeps the keyboard while ↑, ↓ and return
    -- are its buttons' (and ↓ is not +1's: the bar is a sheet, and a key reaches what is on top)
    step "In 'Commands', 'down', 'down' and 'up' choose 'Reply', then 'Snooze', and 'return' runs 'Snooze' while the field keeps the keyboard" do
      click "Commands"
      see "Chosen" is "Archive"
      tap (Find.field "Command")
      waitUntil 5 "the command bar's field has the keyboard" (focused (Find.field "Command"))
      let keys := [Msg.openCommands, .choiceDown, .choiceDown]
      let chosen (m : Model) := (matching m)[m.choice]?.getD "Nothing matches"
      pressKey "down"
      pressKey "down"
      see "Chosen" is chosen (keys.foldl (fun m msg => update msg m) app.init)
      expectEq "the model's choice after two downs" (chosen (keys.foldl (fun m msg => update msg m) app.init)) "Reply"
      pressKey "up"
      see "Chosen" is "Snooze"
      pressKey "return"
      let ran := (keys ++ [Msg.choiceUp, Msg.runChoice]).foldl (fun m msg => update msg m) app.init
      see "Ran" is ran.ran
      expectEq "the model's last run" ran.ran "Snooze"
      expect (← focused (Find.field "Command")) "the command bar's field lost the keyboard to ↑, ↓ or return"

    step "Typed keys stay the field's: 'r' is typed, leaves 'Reply' the one choice, and 'return' runs 'Reply'" do
      pressKey "r"
      see (Find.field "Command") is "r"
      see "Chosen" is "Reply"
      pressKey "return"
      see "Ran" is "Reply"
      expect (← focused (Find.field "Command")) "the command bar's field lost the keyboard to return"
      click "Close"
      seeNo (Find.labeled "Chosen")
      -- none of the bar's keys was +1's ↓
      see "Count: 14"

    -- each refusal is waited out for the kit's time (20 s for a control to appear, 15 s for one to be enabled)
    step "Tapping 'noSuchControl', or 'Start' while it ticks, leaves 'Count: 0' as it was" do
      launch
      let refused (body : UI Unit) : UI (Option String) := do
        try body; return none catch e => return some (toString e)
      let some why ← refused (tap (Find.id "noSuchControl")) | failure "tapping a missing control succeeded"
      log s!"missing control: {why}"
      seeNo (Find.id "noSuchControl")
      click (Find.button "Start")
      isDisabled (Find.button "Start")
      let some why ← refused (tap (Find.button "Start")) | failure "tapping the disabled Start succeeded"
      log s!"disabled control: {why}"
      see "Count: 0"

    step "The Home button and back: the log says 'went to the background' and 'back in the foreground'" do
      seeNo "went to the background"
      home
      activate
      see "went to the background"
      see "back in the foreground"

/-- The Widgets tab by its buttons' labels: the sheet opened and closed, by its button and by a drag, the alert shown and answered, and the
Copies stepper held down (held, a half repeats to the stepper's end, so one press takes Copies from 1 to 5 and one
from 5 back to 1; a tap would take one step). Then the Probes tab: a probe below the fold, tapped and answered. -/
def widgets : Journey :=
  journey "The sheet, the alert, the Copies stepper, and a probe below the fold"
    "A person opens and closes the sheet, pulls it down to close it, answers the alert, holds the Copies stepper up to 5 and back to 1, then scrolls the Probes tab to its last probe and asks it."
    (slug := "widgets")
  where
    step "The Widgets tab shows 'Fee priority' and 'Copies'" do
      launch
      click (Find.tab "Widgets")
      see (Find.labeled "Fee priority") is (["Low", "Medium", "High"][app.init.fee]!)
      see (Find.labeled "Copies") is s!"{app.init.copies}"
      themedCheckpoint "journey-widgets" "The Widgets tab shows 'Fee priority' and 'Copies'"

    step "'Open sheet' shows 'Swipe down or tap Close.' until 'Close'" do
      click (Find.button "Open sheet")
      see "Swipe down or tap Close."
      click (Find.button "Close")
      seeNo "Swipe down or tap Close."

    step "'Open sheet' again, and a drag of 'Swipe down or tap Close.' downwards closes the sheet" do
      click (Find.button "Open sheet")
      see "Swipe down or tap Close."
      drag (.text (escapeRegex "Swipe down or tap Close.")) 0 600
      seeNo "Swipe down or tap Close."
      see (Find.labeled "Copies") is s!"{app.init.copies}"

    step "'Alert' shows 'An alert' until its 'OK'" do
      click (Find.button "Alert")
      see "An alert"
      click (Find.alert "OK")
      seeNo (Find.alert "OK")

    step "Holding the stepper's halves takes 'Copies' to '5' and back to '1'" do
      expect (← scrollTo (Find.id "copies")) "the Copies stepper cannot be scrolled into view"
      press (.id "copies-Increment") 3
      see (Find.labeled "Copies") is "5"
      press (.id "copies-Decrement") 3
      see (Find.labeled "Copies") is "1"

    step "The last probe, 'Push complete (the first notice)', is scrolled to, tapped and answered" do
      click (Find.tab "Probes")
      expectEq "the probe its label begins" (← text (Find.beginning "Complete (none pending)")) "Complete (none pending)"
      expect (!(← exists? (.text "^Complete (none pending)"))) "the label matched with its parentheses read as a group"
      click (Find.button "Push complete (the first notice)")
      see "asking: Push complete (the first notice)"
      see "Push complete (the first notice): "

end NativeDemo.Journeys

open NativeDemo.Journeys in
def main (args : List String) : IO UInt32 :=
  LeanNative.Journey.main [demo, widgets] args
