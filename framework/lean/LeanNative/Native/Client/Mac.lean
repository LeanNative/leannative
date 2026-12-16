import LeanNative.Native.Client

/-! # An app that keeps working with its window closed (`mac.*`)

Only for an app whose manifest says `menuBar := true` and lists `mac.*` in `uses`, and only in its Mac Catalyst build:
elsewhere every request is `unsupported`. `LeanNativeShell.Mac` says what the shell does with the window and the Dock.

| request | result |
|---|---|
| `menu symbol label items` | the menu bar icon with this menu, made or changed |
| `window shown` | the app's one window, opened and brought to the front, or closed |
| `dock always` | in the Dock always, or only while there is a window |
| `login`, `startAtLogin on` | what the system says about starting the app at login, after the change if one is asked |
| `quit` | ends the app |

**Event** (`App.system`, read with `chosen?`): the `id` of the menu's item that was chosen. -/

namespace LeanNative.Native.Client.Mac
open Lean LeanNative.Native.Client

def withErrors (decode : Json → Result α) (j : Json) : Result α := do
  if let some name ← optString j "error" then
    throw { kind := if name == "unsupported" then .unsupported else .failed, name, code := ← optInt j "code", detail := (← optString j "detail").getD "" }
  decode j

private def decodeOk : Json → Result Unit := withErrors fun j => do
  unless ← reqBool j "ok" do throw (failed "refused")

/-- An item of the menu; `line` between two of them. -/
structure Item where
  id : String
  title : String
  enabled : Bool := true
  checked : Bool := false

def line : Item := { id := "", title := "" }

def menu (symbol label : String) (items : List Item) : Request Unit :=
  { capability := "mac.menu"
    args := Json.mkObj [("symbol", symbol), ("label", label), ("items", Json.arr (items.map fun i =>
      Json.mkObj [("id", Json.str i.id), ("title", Json.str i.title), ("enabled", Json.bool i.enabled), ("checked", Json.bool i.checked)]).toArray)]
    decode := decodeOk }

def window (shown : Bool) : Request Unit := { capability := "mac.window", args := Json.mkObj [("shown", shown)], decode := decodeOk }
def dock (always : Bool) : Request Unit := { capability := "mac.dock", args := Json.mkObj [("always", always)], decode := decodeOk }
def quit : Request Unit := { capability := "mac.quit", args := Json.mkObj [], decode := decodeOk }

inductive Login where
  | enabled
  | notRegistered
  /-- the person has to allow it, in System Settings, General, Login Items -/
  | requiresApproval
  | notFound
  deriving Repr, BEq, Inhabited

structure LoginState where
  status : Login
  /-- the login opened the app this time -/
  started : Bool
  deriving Repr, BEq, Inhabited

private def decodeLogin : Json → Result LoginState := withErrors fun j => do
  let status ← match ← reqString j "status" with
    | "enabled" => pure .enabled | "notRegistered" => pure .notRegistered
    | "requiresApproval" => pure .requiresApproval | "notFound" => pure .notFound
    | s => throw (malformed s!"`status` is {s}")
  return { status, started := ← reqBool j "started" }

def login : Request LoginState := { capability := "mac.login", args := Json.mkObj [], decode := decodeLogin }
def startAtLogin (on : Bool) : Request LoginState := { capability := "mac.login", args := Json.mkObj [("enable", on)], decode := decodeLogin }

/-- The item chosen, when a system event is one. -/
def chosen? (event : Json) : Option String := (event.getObjValAs? String "menu").toOption

end LeanNative.Native.Client.Mac
