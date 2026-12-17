import LeanNative.Native.Client

/-! # An event for the person's calendar (`calendar.add`)

The system's own event editor with the event in it. The person chooses the calendar and saves it, or closes it; the app is
told which, sees no calendar, and needs no permission.

| request | answer | result |
|---|---|---|
| `add event` | `{"saved"}` | `saved` |
| a `rule` the editor cannot say | `{"saved","ruleLeftOut":true}` | `ruleLeftOut`: the event is there once |
| an end before its start; an editor is open | `{"error":…}` (`bad-time`, `busy`) | `failed` |

Availability: iOS and Mac Catalyst. -/

namespace LeanNative.Native.Client.Calendar
open Lean

structure Event where
  title : String
  /-- Unix seconds. -/
  start : Int
  finish : Int
  allDay : Bool := false
  /-- The zone its times are in, by its identifier. -/
  zone : Option String := none
  place : Option String := none
  notes : Option String := none
  url : Option String := none
  /-- The value of an RRULE (RFC 5545). -/
  rule : Option String := none
  deriving Repr, Inhabited

structure Added where
  saved : Bool
  ruleLeftOut : Bool := false
  deriving Repr, BEq, Inhabited

def add (e : Event) : Request Added :=
  let more := [("zone", e.zone), ("place", e.place), ("notes", e.notes), ("url", e.url), ("rule", e.rule)].filterMap fun (k, v) => v.map fun v => (k, Json.str v)
  { capability := "calendar.add"
    args := Json.mkObj ([("title", Json.str e.title), ("start", toJson e.start), ("end", toJson e.finish), ("allDay", Json.bool e.allDay)] ++ more)
    decode := fun j => do
      if let some error ← optString j "error" then throw (failed error)
      return { saved := ← reqBool j "saved", ruleLeftOut := (← optBool j "ruleLeftOut").getD false } }

end LeanNative.Native.Client.Calendar
