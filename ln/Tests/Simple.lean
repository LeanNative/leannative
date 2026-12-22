module
prelude

public import Init.Data.ToString.Extra
public import LN.UI
meta import Init

/-! The model, the update and the view of `../examples/simple`: the first app of this tree's tests. It imports what an
app imports. -/

@[expose] public section

namespace Tests.Simple
open LN

structure Model where
  count : Int := 0
  name : String := ""
  draft : String := ""
  notes : List String := []
  /-- the last answer to `openSite`, shown under the link -/
  status : String := ""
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

def isAsciiWs (b : UInt8) : Bool :=
  match b with
  | 0x20 | 0x09 | 0x0d | 0x0a => true
  | _ => false

def trimAsciiStr (s : String) : String :=
  let b := s.toByteArray
  let l := scanL b b.size 0
  let r := scanR b l b.size
  (String.fromUTF8? (b.extract l r)).getD ""
where
  scanL (b : ByteArray) : Nat → Nat → Nat
    | 0, i => i
    | fuel + 1, i =>
      if h : i < b.size then
        if isAsciiWs b[i] then scanL b fuel (i + 1) else i
      else i
  scanR (b : ByteArray) (l : Nat) : Nat → Nat
    | 0 => l
    | j + 1 =>
      if h : l < j + 1 ∧ j < b.size then
        if isAsciiWs (b[j]'h.2) then scanR b l j else j + 1
      else l

def note (m : Model) : String := trimAsciiStr m.draft

def update : Msg → Model → Model
  | .inc, m => { m with count := m.count + 1 }
  | .dec, m => { m with count := m.count - 1 }
  | .name s, m => { m with name := s }
  | .draft s, m => { m with draft := s }
  | .addNote, m => if (note m).isEmpty then m else { m with notes := m.notes ++ [note m], draft := "" }
  | .clearNotes, m => { m with notes := [] }
  | .openSite, m => { m with status := "opening…" }
  | .opened ok, m => { m with status := if ok then s!"opened {site}" else "the host could not open it" }

def greeting (m : Model) : String := if m.name.isEmpty then "Nobody yet" else s!"Hello, {m.name}"

def view (m : Model) : Html Msg :=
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
           -- a note never moves, so its place names it
           ++ m.notes.mapIdx fun i n => .identified s!"note-{i}" (.text n .body))
      , .identified "host" <| .section "The host" "One capability: `open`, the only one this app asks for."
          [ .identified "open" <| .button "leannative.com" .plain (some .openSite)
          , .identified "status" <| .labeled "Status" m.status ] ] ]

/-- What each message of the view needs: a note is added only when there is one, and cleared only when there
are some. -/
def Fits (m : Model) : Msg → Prop
  | .addNote => note m ≠ ""
  | .clearNotes => m.notes ≠ []
  | .opened _ => False
  | _ => True

theorem view_fits (m : Model) : Tree.Sat (Fits m) (view m) := by
  ui_sat [view, Fits]

/-- So whatever an event makes of the view fits the model the view was drawn from. -/
theorem dispatch_fits {m : Model} {e : Event} {msg : Msg} (h : (view m).dispatch e = some msg) : Fits m msg :=
  (view_fits m).dispatch h

end Tests.Simple
