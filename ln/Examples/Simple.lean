module

public import LN.Core.Cap
public import LN.Core.RtProofs
public import LN.Test.Journey
public import LN.UI

/-!
`simple` as a whole `ln/` app (not just its view): model, typed `Caps.openUrl` command, `App`,
`Spec` proof via `ui_sat`, and a headless `UIJourney` matching `examples/simple/Simple/Journeys.lean`.
-/

@[expose] public section

namespace Examples.Simple

open LN LN.Test

structure Model where
  count : Int := 0
  name : String := ""
  draft : String := ""
  notes : List String := []
  /-- Last answer from `Caps.openUrl`, shown under the link. -/
  status : String := ""
  /-- Busy flag guarding the in-flight `openUrl` call against next-frame double taps. -/
  opening : Bool := false
  deriving DecidableEq, Repr, Inhabited

inductive Msg where
  | inc
  | dec
  | name (s : String)
  | draft (s : String)
  | addNote
  | clearNotes
  | openSite
  | opened (ok : Bool)
  deriving DecidableEq, Repr

def site : String := "https://leannative.com"

def note (m : Model) : String := m.draft.trimAscii.toString

def greeting (m : Model) : String := if m.name.isEmpty then "Nobody yet" else s!"Hello, {m.name}"

def update : Msg → Model → Model × Cmd Msg
  | .inc, m => ({ m with count := m.count + 1 }, .none)
  | .dec, m => ({ m with count := m.count - 1 }, .none)
  | .name s, m => ({ m with name := s }, .none)
  | .draft s, m => ({ m with draft := s }, .none)
  | .addNote, m =>
    if (note m).isEmpty then (m, .none)
    else ({ m with notes := m.notes ++ [note m], draft := "" }, .none)
  | .clearNotes, m => ({ m with notes := [] }, .none)
  | .openSite, m =>
    if m.opening then (m, .none)
    else ({ m with status := "opening…", opening := true },
      Caps.openUrl.call site (fun r => .opened (r.toOption == some true)))
  | .opened ok, m =>
    ({ m with
       opening := false
       status := if ok then s!"opened {site}" else "the host could not open it" }, .none)

def view (_env : Env) (m : Model) : Html Msg :=
  .identified "simple" <| .screen "Simple" none
    [ .identified "body" <| .list
      [ .identified "counter" <| .section "Counter"
          "The count lives in the Lean model; the buttons send messages to `update`."
          [ .identified "count" <| .text s!"Count: {m.count}" .title
          , .identified "count-buttons" <| .row
              [ .button "−1" .plain (some .dec), .spacer, .button "+1" .primary (some .inc) ] ]
      , .identified "greeting" <| .section "Greeting" ""
          [ .identified "name" <| .input .plain "Name" "Who is here" m.name Msg.name none
          , .identified "hello" <| .labeled "Greeting" (greeting m) ]
      , .identified "notes" <| .section "Notes" s!"{m.notes.length} {if m.notes.length == 1 then "note" else "notes"}"
          ([ .identified "draft" <| .input .plain "Note" "Something to remember" m.draft Msg.draft none
           , .identified "note-buttons" <| .row
              [ .button "Add" .primary (if (note m).isEmpty then none else some .addNote), .spacer
              , .button "Clear" .plain (if m.notes.isEmpty then none else some .clearNotes) ] ]
           ++ m.notes.mapIdx fun i n => .identified s!"note-{i}" (.text n .body))
      , .identified "host" <| .section "The host" "One capability: `open`, the only one this app asks for."
          [ .identified "open" <| .button "leannative.com" .plain (if m.opening then none else some .openSite)
          , .identified "status" <| .labeled "Status" m.status ] ] ]

def app : App UI Model Msg where
  init := ({}, .none)
  update := update
  view := view

/-- What each message emitted by the view guarantees for the model it was drawn from. -/
def Fits (m : Model) : Msg → Prop
  | .addNote => note m ≠ ""
  | .clearNotes => m.notes ≠ []
  | .openSite => m.opening = false
  | .opened _ => False
  | _ => True

theorem view_fits (env : Env) (m : Model) : Tree.Sat (Fits m) (view env m) := by
  ui_sat [view, Fits]

def spec : Spec app where
  Inv _ := True
  Target := Fits
  init_inv := trivial
  update_inv _ _ _ := trivial
  view_sat env m _ := view_fits env m

/-- Mirrors `examples/simple/Simple/Journeys.lean`, running purely on `MemHost`. -/
def tour : UIJourney Model Msg where
  name := "Counting, greeting, notes, and opening the site"
  description := "Launches Simple, counts up and down, greets Ada, manages two notes, and invokes the `open` capability fake."
  fakes := [Caps.openUrl.defaultFake]
  steps :=
    [ .base (.note "Launch starts at Count: 0 with nobody greeted and note actions disabled")
    , .base .expectValid
    , .see "Count: 0"
    , .seeLabeled "Greeting" "Nobody yet"
    , .isDisabled "Add"
    , .isDisabled "Clear"
    , .base (.note "Tap +1 three times and −1 once, then type Ada")
    , .click "+1"
    , .click "+1"
    , .click "+1"
    , .click "−1"
    , .see s!"Count: {([Msg.inc, .inc, .inc, .dec].foldl (fun m msg => (update msg m).1) app.init.1).count}"
    , .enter "Ada" "Name"
    , .seeLabeled "Greeting" "Hello, Ada"
    , .base (.note "Add Buy milk and Prove it in Lean, verify count, then Clear")
    , .enter "Buy milk" "Note"
    , .click "Add"
    , .enter "Prove it in Lean" "Note"
    , .click "Add"
    , .see "Buy milk"
    , .see "Prove it in Lean"
    , .see "2 notes"
    , .click "Clear"
    , .seeNo "Buy milk"
    , .seeNo "Prove it in Lean"
    , .isDisabled "Clear"
    , .base (.note "Open leannative.com through the typed `open` capability fake")
    , .click "leannative.com"
    , .seeLabeled "Status" "opening…"
    , .isDisabled "leannative.com"
    , .base (.drainCalls)
    , .seeLabeled "Status" s!"opened {site}"
    , .base .expectValid ]

end Examples.Simple
