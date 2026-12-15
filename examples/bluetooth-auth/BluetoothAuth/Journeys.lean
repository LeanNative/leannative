import LeanNative.Journey
import BluetoothAuth.App

/-! # BluetoothAuth's Journey v2 suite

One journey driven strictly by visible labels and roles over the 10-op Journey v2 protocol
(zero `Ids.lean`, zero regexes, zero OCR, zero untrusted prose claims). In test mode
(`BTAUTH_E2E=1`) `BluetoothAuth.Fake` answers `auth` and `ble.*` (`BTAUTH_E2E_SENSOR` picks
a failing script), and the keychain is the simulator's:

    APP_DIR=examples/bluetooth-auth APP_ROOT=BluetoothAuth SCHEME=BluetoothAuth \
      UI_JOURNEY="$PWD/examples/bluetooth-auth/.lake/build/bin/journeys" framework/native/ci/ui-tests
-/

namespace BluetoothAuth.Journeys
open LeanNative LeanNative.Journey

private def testModeNoteText : String :=
  "Test mode: a scripted sensor and authentication stand in for the hardware."

/-- Test mode with an optional failing sensor script (`none` = in range). -/
def testMode (sensor : Option String := none) : List (String × String) :=
  [("BTAUTH_E2E", "1")] ++ sensor.toList.map ("BTAUTH_E2E_SENSOR", ·)

/-- Parse `<n> <suffix>` (e.g. `"3 readings"` or `"72 bpm"`) from visible `.text` nodes. -/
private def findSuffixedNat (snap : Snapshot) (suffix : String) : Option (String × Nat) :=
  snap.nodes.findSome? fun n =>
    if n.role == .text && n.label.endsWith suffix then
      let head := (n.label.dropEnd suffix.length).trimAscii.toString
      head.toNat?.map fun k => (n.label, k)
    else none

private def hasTextPrefix (snap : Snapshot) (pfx : String) : Bool :=
  snap.nodes.any fun n => n.role == .text && n.label.startsWith pfx

/-- Launched in test mode with `sensor` and unlocked. -/
def unlocked (sensor : Option String := none) : Flow Unit := do
  launch (testMode sensor)
  expect (Target.text testModeNoteText)
  tap (Target.button "Unlock")
  expectEnabled (Target.button "Connect") true (within := 20)

/-- Verify the disconnected state: no sensor, dash BPM, Connect enabled, Disconnect disabled. -/
def expectNoSensor : Flow Unit := do
  expect (Target.text "Not connected")
  expect (Target.text "—")
  let snap ← snapshot
  oracleCheck "no-connected-banner" (hasTextPrefix snap "Connected: ") false
  oracleCheck "no-bpm-reading" (findSuffixedNat snap " bpm").isSome false
  expectEnabled (Target.button "Connect") true
  expectEnabled (Target.button "Disconnect") false

/-- Unlock, connect, read and reset the sensor, lock; verify keychain recall and forget;
then test absent sensor, dropping sensor, and locking mid-stream. -/
def monitor : LeanNative.Journey :=
  { slug := "monitor"
    run := do
      phase "launch-locked" do
        launch (testMode none)
        expect (Target.text testModeNoteText)
        expect (Target.text "Locked")
        expectEnabled (Target.button "Unlock") true
        auditVisual
        discard <| capture "bluetooth-auth-locked"

      phase "unlock-and-read" do
        tap (Target.button "Unlock")
        expect (Target.text "Bluetooth: on") (within := 20)
        tap (Target.button "Connect")
        expect (Target.text s!"Connected: {Fake.peripheralName}") (within := 20)
        waitUntil 20 "at least 3 readings" do
          let snap ← snapshot
          return (findSuffixedNat snap " readings").any (·.2 ≥ 3)
        let snap ← snapshot
        let some (bpmLabel, bpm) := findSuffixedNat snap " bpm"
          | failure "no '<n> bpm' text visible while connected"
        oracleCheck "bpm-in-fake-rates" (Fake.rates.toList.contains bpm) true
        expect (Target.text bpmLabel)
        expect (Target.text s!"Last sensor: {Fake.peripheralName}")
        auditVisual
        discard <| capture "bluetooth-auth-reading"

      phase "reset-disconnect-lock" do
        tap (Target.button "Reset energy expended")
        expect (Target.text "energy expended reset")
        tap (Target.button "Disconnect")
        expectNoSensor
        tap (Target.button "Lock")
        expect (Target.text "Locked")
        expectEnabled (Target.button "Unlock") true

      phase "remember-and-forget" do
        unlocked
        expect (Target.text s!"Last sensor: {Fake.peripheralName}")
        scrollTo (Target.button "Forget")
        auditVisual
        discard <| capture "bluetooth-auth-remembered"
        tap (Target.button "Forget")
        expect (Target.text "No sensor remembered")
        expectEnabled (Target.button "Forget") false

      phase "sensor-absent" do
        unlocked (some "absent")
        tap (Target.button "Connect")
        expect (Target.text "not connected: failed (timeout)") (within := 20)
        expectNoSensor

      phase "sensor-drops" do
        unlocked (some "drops")
        tap (Target.button "Connect")
        expect (Target.text "readings stopped: disconnected") (within := 20)
        expectNoSensor
        expect (Target.text "3 readings")

      phase "lock-while-reading" do
        unlocked
        tap (Target.button "Connect")
        waitUntil 20 "at least 1 reading" do
          let snap ← snapshot
          return (findSuffixedNat snap " reading").isSome || (findSuffixedNat snap " readings").isSome
        tap (Target.button "Lock")
        expect (Target.text "Locked")
        pause 2
        expect (Target.text "locked")
        let snap ← snapshot
        oracleCheck "no-readings-stopped-after-lock" (hasTextPrefix snap "readings stopped") false }

end BluetoothAuth.Journeys

open BluetoothAuth.Journeys in
def main (args : List String) : IO UInt32 :=
  LeanNative.Journey.main [monitor] args
