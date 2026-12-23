module

public import LN.Core.Cap
public import LN.Core.RtProofs
public import LN.Test.Journey
public import LN.UI

/-!
`bluetooth-auth` as a whole `ln/` app: Face ID / passcode authentication, CoreBluetooth Heart Rate
Service (`180D`), Heart Rate Measurement (`2A37`) standing subscription via `Caps.bleMeasurements`,
Control Point (`2A39`) energy-expended reset via `Caps.bleWrite`, and Keychain/KV sensor persistence
via `Caps.{kvGet,kvSet,kvDelete}`.

Includes `parseHeartRate`, `Spec` proven with `ui_sat`, and pure headless `MemHost` journeys
covering normal monitoring, persistence/forget, absent sensor timeout, mid-stream drop after 3
readings, and locking while reading.
-/

@[expose] public section

namespace Examples.BluetoothAuth

open LN LN.Test

def heartRateService : String := "180D"
def measurementChar : String := "2A37"
def controlPointChar : String := "2A39"
def lastSensorKey : String := "lastSensor"
def fakeSensorId : String := "fake-heart-rate-sensor"
def fakeSensorName : String := "LeanNative HR"
def fakeRates : List Nat := [72, 74, 77, 79, 76, 73, 71, 70]

/-- Parse a Bluetooth SIG Heart Rate Measurement (`2A37`) payload:
flags byte, then uint8 BPM if bit 0 is clear, or little-endian uint16 BPM if bit 0 is set. -/
def parseHeartRate (b : ByteArray) : Option Nat :=
  if h2 : b.size < 2 then none
  else
    let flags := b[0]'(by omega)
    if (flags &&& 1) == 0 then
      some (b[1]'(by omega)).toNat
    else if h3 : b.size < 3 then none
    else
      some ((b[1]'(by omega)).toNat + 256 * (b[2]'(by omega)).toNat)

/-- Format a Bluetooth central state string into a user-facing label. -/
def formatBleState : String → String
  | "poweredOn" => "on"
  | "poweredOff" => "off"
  | "unauthorized" => "not allowed"
  | "unsupported" => "unavailable"
  | "resetting" => "resetting"
  | "unknown" => "unknown"
  | other => other

structure Model where
  unlocked : Bool := false
  authenticating : Bool := false
  testMode : Bool := false
  status : String := ""
  bleState : String := "not asked yet"
  /-- Connected sensor `(id, name)`. -/
  sensor : Option (String × String) := none
  connecting : Bool := false
  bpm : Option Nat := none
  readings : Nat := 0
  remembered : Option String := none
  deriving DecidableEq, Repr, Inhabited

inductive Msg where
  | unlock
  | lock
  | connect
  | disconnect
  | resetEnergy
  | forget
  | enableTestMode
  | authed (ok : Bool) (detail : String)
  | bleStateGot (state : String)
  | rememberedGot (name : Option String)
  | connected (id name : String)
  | notConnected (why : String)
  | disconnected
  | beat (bpm : Nat)
  | ended (id why : String)
  | resetDone (ok : Bool)
  | forgotten
  | saved
  deriving DecidableEq, Repr

def update : Msg → Model → Model × Cmd Msg
  | .unlock, m =>
    if m.unlocked || m.authenticating then (m, .none)
    else
      ({ m with authenticating := true, status := "asking for Face ID or the passcode…" },
       Caps.auth.call "Unlock your heart-rate monitor" fun
         | .ok (true, _) => .authed true ""
         | .ok (false, d) => .authed false (if d.isEmpty then "cancelled" else d)
         | .error _ => .authed false "authentication unavailable")
  | .lock, m =>
    let closeCmd := match m.sensor with
      | some (id, _) => Caps.bleClose.call id (fun _ => .disconnected)
      | none => .none
    ({ m with
        unlocked := false
        authenticating := false
        sensor := none
        connecting := false
        bpm := none
        status := "locked" }, closeCmd)
  | .connect, m =>
    if !m.unlocked || m.sensor.isSome || m.connecting then (m, .none)
    else
      ({ m with connecting := true, status := "looking for a heart-rate sensor…" },
       Caps.bleConnect.call heartRateService fun
         | .ok (true, (id, name)) => .connected id (if name.isEmpty then id else name)
         | .ok (false, (why, _)) => .notConnected (if why.isEmpty then "failed (timeout)" else why)
         | .error _ => .notConnected "failed (unavailable)")
  | .disconnect, m =>
    match m.sensor with
    | none => (m, .none)
    | some (id, _) =>
      ({ m with status := "disconnecting…" },
       Caps.bleClose.call id (fun _ => .ended id "disconnected"))
  | .resetEnergy, m =>
    match m.sensor with
    | none => (m, .none)
    | some (id, _) =>
      ({ m with status := "resetting the energy expended…" },
       Caps.bleWrite.call (id, (controlPointChar, ByteArray.mk #[1])) fun
         | .ok true => .resetDone true
         | _ => .resetDone false)
  | .forget, m =>
    if m.remembered.isNone then (m, .none)
    else
      (m, Caps.kvDelete.call lastSensorKey (fun _ => .forgotten))
  | .enableTestMode, m => ({ m with testMode := true }, .none)
  | .authed ok d, m =>
    if ok then
      ({ m with unlocked := true, authenticating := false, status := "unlocked" },
       Cmd.batch
         [ Caps.bleState.call () fun
             | .ok s => .bleStateGot (formatBleState s)
             | .error _ => .bleStateGot "unavailable"
         , Caps.kvGet.call lastSensorKey fun
             | .ok v => .rememberedGot v
             | .error _ => .rememberedGot none ])
    else
      ({ m with authenticating := false, status := s!"still locked: {d}" }, .none)
  | .bleStateGot s, m => ({ m with bleState := s }, .none)
  | .rememberedGot n, m => ({ m with remembered := n }, .none)
  | .connected id name, m =>
    if !m.unlocked then
      (m, Caps.bleClose.call id (fun _ => .disconnected))
    else
      ({ m with
          sensor := some (id, name)
          connecting := false
          remembered := some name
          bpm := none
          readings := 0
          status := s!"connected to {name}" },
       Caps.kvSet.call (lastSensorKey, name) (fun _ => .saved))
  | .notConnected why, m =>
    ({ m with connecting := false, status := s!"not connected: {why}" }, .none)
  | .disconnected, m => (m, .none)
  | .beat b, m =>
    if m.unlocked && m.sensor.isSome then
      ({ m with bpm := some b, readings := m.readings + 1 }, .none)
    else (m, .none)
  | .ended id why, m =>
    -- Only update if still showing this sensor: locking has already cleared `sensor` and set "locked".
    if m.sensor.map (·.1) == some id then
      ({ m with sensor := none, connecting := false, bpm := none, status := s!"readings stopped: {why}" }, .none)
    else (m, .none)
  | .resetDone ok, m =>
    ({ m with status := if ok then "energy expended reset" else "the sensor refused the reset" }, .none)
  | .forgotten, m =>
    ({ m with remembered := none, status := "forgotten" }, .none)
  | .saved, m => (m, .none)

/-- Standing subscription for Heart Rate Measurement (`2A37`) while a sensor is connected. -/
def subs (m : Model) : List (LN.Sub Msg) :=
  match m.unlocked, m.sensor with
  | true, some (id, _) =>
    [ Caps.bleMeasurements.sub id fun
        | .ok (true, (bpm, _)) => Msg.beat bpm
        | .ok (false, (_, why)) => Msg.ended id (if why.isEmpty then "disconnected" else why)
        | .error _ => Msg.ended id "decode error" ]
  | _, _ => []

def testModeNote : Html Msg :=
  .identified "testMode" (.text "Test mode: a scripted sensor and authentication stand in for the hardware." .caption)

def locked (m : Model) : Html Msg :=
  .identified "heart-rate" <| .screen "Heart Rate" none
    [ .identified "locked-body" <| .col
        ([ .text "Locked" .title
         , .text "Your heart rate is behind Face ID or the passcode." .body
         , .identified "unlock" (.button "Unlock" .primary (if !m.unlocked && !m.authenticating then some .unlock else none))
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
                 [ .identified "connect" (.button "Connect" .primary (if m.unlocked && !connected && !m.connecting then some .connect else none))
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

def view (_env : Env) (m : Model) : Html Msg :=
  if m.unlocked then monitor m else locked m

def app : App UI Model Msg where
  init := ({}, .none)
  update := update
  view := view
  subs := subs

/-- Guard conditions proven for every message that `view` can emit. -/
def Fits (m : Model) : Msg → Prop
  | .unlock => m.unlocked = false ∧ m.authenticating = false
  | .connect => m.unlocked = true ∧ m.sensor = none ∧ m.connecting = false
  | .disconnect => m.sensor.isSome = true
  | .resetEnergy => m.sensor.isSome = true
  | .forget => m.remembered.isSome = true
  | .lock => m.unlocked = true
  | _ => False

theorem view_fits (env : Env) (m : Model) : Tree.Sat (Fits m) (view env m) := by
  ui_sat [view, locked, monitor, testModeNote, Fits]

def spec : Spec app where
  Inv _ := True
  Target := Fits
  init_inv := trivial
  update_inv _ _ _ := trivial
  view_sat env m _ := view_fits env m

/-- Helper: encode a `ble.measurements` beat payload. -/
def beatPayload (bpm : Nat) : ByteArray :=
  Caps.bleMeasurements.encodeResp (true, (bpm, ""))

/-- Helper: encode a `ble.measurements` disconnect payload. -/
def endedPayload (why : String) : ByteArray :=
  Caps.bleMeasurements.encodeResp (false, (0, why))

/-- Default fakes for happy-path `MemHost` execution (optionally pre-populated remembered sensor). -/
def happyFakes (remembered : Option String := none) : List CapFake :=
  [ Caps.auth.defaultFake
  , Caps.bleState.defaultFake
  , Caps.bleConnect.defaultFake
  , Caps.bleClose.defaultFake
  , Caps.bleWrite.defaultFake
  , Caps.kvGet.fakeWith (fun _ => .ok remembered)
  , Caps.kvSet.defaultFake
  , Caps.kvDelete.defaultFake ]

/-- Fakes for an out-of-range sensor (`absent`). -/
def absentFakes : List CapFake :=
  [ Caps.auth.defaultFake
  , Caps.bleState.defaultFake
  , Caps.bleConnect.fakeWith (fun _ => .ok (false, ("failed (timeout)", "")))
  , Caps.bleClose.defaultFake
  , Caps.bleWrite.defaultFake
  , Caps.kvGet.defaultFake
  , Caps.kvSet.defaultFake
  , Caps.kvDelete.defaultFake ]

/-- Full happy-path journey mirroring `examples/bluetooth-auth/BluetoothAuth/Journeys.lean`:
unlock -> connect -> receive 3 BPM readings -> reset energy expended -> disconnect -> lock. -/
def tour : UIJourney Model Msg where
  name := "Unlock, connect, read heart rate, reset energy, disconnect, and lock"
  fakes := happyFakes none
  steps :=
    [ .base .expectValid
    , .see "Locked"
    , .click "Unlock"
    , .isDisabled "Unlock"
    , .base .drainCalls
    , .base .expectValid
    , .see "Bluetooth: on"
    , .see "Not connected"
    , .see "No sensor remembered"
    , .isDisabled "Disconnect"
    , .isDisabled "Reset energy expended"
    , .isDisabled "Forget"
    , .click "Connect"
    , .isDisabled "Connect"
    , .base .drainCalls
    , .see s!"Connected: {fakeSensorName}"
    , .see s!"Last sensor: {fakeSensorName}"
    , .base (.check "ble.measurements subscription active" fun h =>
        if h.subs.any (·.cap == Caps.bleMeasurements.id) then .ok ()
        else .error "expected ble.measurements subscription")
    , .base (.emitSub Caps.bleMeasurements.id (beatPayload 72))
    , .see "72 bpm"
    , .see "1 reading"
    , .base (.emitSub Caps.bleMeasurements.id (beatPayload 74))
    , .base (.emitSub Caps.bleMeasurements.id (beatPayload 77))
    , .see "77 bpm"
    , .see "3 readings"
    , .click "Reset energy expended"
    , .base .drainCalls
    , .see "energy expended reset"
    , .click "Disconnect"
    , .base .drainCalls
    , .see "Not connected"
    , .see "—"
    , .isDisabled "Disconnect"
    , .base (.check "subscription stopped on disconnect" fun h =>
        if h.subs.isEmpty then .ok () else .error "expected ble.measurements subscription stopped")
    , .click "Forget"
    , .base .drainCalls
    , .see "No sensor remembered"
    , .isDisabled "Forget"
    , .click "Lock"
    , .see "Locked"
    , .base .expectValid ]

/-- Journey covering an out-of-range (`absent`) sensor returning timeout. -/
def tourAbsent : UIJourney Model Msg where
  name := "Absent sensor times out and re-enables Connect"
  fakes := absentFakes
  steps :=
    [ .click "Unlock"
    , .base .drainCalls
    , .click "Connect"
    , .base .drainCalls
    , .see "not connected: failed (timeout)"
    , .see "Not connected"
    , .see "—"
    , .isDisabled "Disconnect"
    , .base .expectValid ]

/-- Journey covering a sensor that drops after 3 readings and a late disconnect after Lock. -/
def tourDropsAndLock : UIJourney Model Msg where
  name := "Sensor drops after 3 readings; Lock stops subscription and keeps locked status"
  fakes := happyFakes (some fakeSensorName)
  steps :=
    [ .click "Unlock"
    , .base .drainCalls
    , .see s!"Last sensor: {fakeSensorName}"
    , .click "Connect"
    , .base .drainCalls
    , .base (.emitSub Caps.bleMeasurements.id (beatPayload 72))
    , .base (.emitSub Caps.bleMeasurements.id (beatPayload 74))
    , .base (.emitSub Caps.bleMeasurements.id (beatPayload 77))
    , .base (.emitSub Caps.bleMeasurements.id (endedPayload "disconnected"))
    , .see "readings stopped: disconnected"
    , .see "Not connected"
    , .see "—"
    , .see "3 readings"
    -- Reconnect, receive 1 beat, then Lock while connected
    , .click "Connect"
    , .base .drainCalls
    , .base (.emitSub Caps.bleMeasurements.id (beatPayload 79))
    , .see "79 bpm"
    , .click "Lock"
    , .base .drainCalls
    , .see "Locked"
    , .see "locked"
    , .seeNo "readings stopped"
    , .base (.check "no active subs after lock" fun h =>
        if h.subs.isEmpty then .ok () else .error "expected subs cleared after lock")
    , .base .expectValid ]

end Examples.BluetoothAuth
