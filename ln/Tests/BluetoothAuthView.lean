module

public import LN.UI

/-! The model, the update and the views of `../examples/bluetooth-auth`, ported onto `LN.UI`.
Ids are added on screens, list sections and rows as `LN.UI` requires. -/

@[expose] public section

namespace Tests.BluetoothAuthView
open LN

structure Model where
  unlocked : Bool := false
  testMode : Bool := false
  status : String := ""
  bleState : String := "not asked yet"
  /-- the connected sensor: its id (for the other requests) and name -/
  sensor : Option (String × String) := none
  connecting : Bool := false
  bpm : Option Nat := none
  readings : Nat := 0
  remembered : Option String := none
  deriving DecidableEq, Repr, Inhabited

inductive Host where
  | testMode
  | authed (ok : Bool) (detail : String)
  | bleState (state : String)
  | remembered (name : Option String)
  | connected (id name : String)
  | notConnected (why : String)
  | beat (bpm : Nat)
  /-- the readings from this sensor stopped: disconnected, or an error -/
  | ended (id why : String)
  | reset (ok : Bool)
  | forgotten
  deriving DecidableEq, Repr

inductive Msg where
  | unlock
  | lock
  | connect
  | disconnect
  | resetEnergy
  | forget
  | host (h : Host)
  deriving DecidableEq, Repr

def update : Msg → Model → Model
  | .unlock, m => { m with status := "asking for Face ID or the passcode…" }
  | .lock, m => { m with unlocked := false, sensor := none, connecting := false, bpm := none, status := "locked" }
  | .connect, m => { m with connecting := true, status := "looking for a heart-rate sensor…" }
  | .disconnect, m => { m with status := "disconnecting…" }
  | .resetEnergy, m => { m with status := "resetting the energy expended…" }
  | .forget, m => m
  | .host .testMode, m => { m with testMode := true }
  | .host (.authed ok d), m =>
    if ok then { m with unlocked := true, status := "unlocked" } else { m with status := s!"still locked: {d}" }
  | .host (.bleState s), m => { m with bleState := s }
  | .host (.remembered n), m => { m with remembered := n }
  | .host (.connected id name), m =>
    { m with sensor := some (id, name), connecting := false, remembered := some name, readings := 0
             status := s!"connected to {name}" }
  | .host (.notConnected why), m => { m with connecting := false, status := s!"not connected: {why}" }
  | .host (.beat bpm), m => { m with bpm := some bpm, readings := m.readings + 1 }
  | .host (.ended id why), m =>
    if m.sensor.map (·.1) == some id then
      { m with sensor := none, connecting := false, bpm := none, status := s!"readings stopped: {why}" }
    else m
  | .host (.reset ok), m => { m with status := if ok then "energy expended reset" else "the sensor refused the reset" }
  | .host .forgotten, m => { m with remembered := none, status := "forgotten" }

def testModeNote : Html Msg :=
  .identified "testMode" (.text "Test mode: a scripted sensor and authentication stand in for the hardware." .caption)

def locked (m : Model) : Html Msg :=
  .identified "heart-rate" <| .screen "Heart Rate" none
    [ .identified "locked-body" <| .col
        ([ .text "Locked" .title
         , .text "Your heart rate is behind Face ID or the passcode." .body
         , .identified "unlock" (.button "Unlock" .primary (some .unlock))
         , .identified "status" (.text m.status .caption) ]
         ++ (if m.testMode then [testModeNote] else [])) ]

def monitor (m : Model) : Html Msg :=
  let connected := m.sensor.isSome
  .identified "heart-rate" <| .screen "Heart Rate" none
    [ .identified "monitor-body" <| .list
        ((if m.testMode then [.identified "testModeSection" (.section "" "" [testModeNote])] else []) ++
         [ .identified "sensorSection" <| .section "Sensor" "The first sensor offering the Heart Rate service (180D)."
             [ .identified "bleState" (.text s!"Bluetooth: {m.bleState}" .body)
             , .identified "sensor" (.text (match m.sensor with
                 | some (_, n) => s!"Connected: {n}" | none => "Not connected") .body)
             , .identified "sensorButtons" <| .row
                 [ .identified "connect" (.button "Connect" .primary (if connected || m.connecting then none else some .connect))
                 , .spacer
                 , .identified "disconnect" (.button "Disconnect" .plain (if connected then some .disconnect else none)) ] ]
         , .identified "readingSection" <| .section "Reading" "Heart Rate Measurement (2A37), one notification at a time."
             [ .identified "bpm" (.text (match m.bpm with | some b => s!"{b} bpm" | none => "—") .title)
             , .identified "readings" (.text s!"{m.readings} {if m.readings == 1 then "reading" else "readings"}" .caption)
             , .identified "resetEnergy" (.button "Reset energy expended" .plain (if connected then some .resetEnergy else none)) ]
         , .identified "rememberedSection" <| .section "Remembered" "The last sensor's name, kept in the keychain."
             [ .identified "remembered" (.text (match m.remembered with
                 | some n => s!"Last sensor: {n}" | none => "No sensor remembered") .body)
             , .identified "forget" (.button "Forget" .plain (if m.remembered.isSome then some .forget else none)) ]
         , .identified "statusSection" <| .section "" ""
             [ .identified "status" (.text m.status .caption)
             , .identified "lock" (.button "Lock" .plain (some .lock)) ] ]) ]

def view (m : Model) : Html Msg := if m.unlocked then monitor m else locked m

end Tests.BluetoothAuthView
