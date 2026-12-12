import LeanNative.Journey
import LeanNative.Journey.Wire
import LeanNative.Journey.English
import BluetoothAuth.App

/-! # The Bluetooth and authentication example's journey, from Lean on the host

One journey, written in the words on screen (`LeanNative.Journey.English`), that runs the same headless and on a
simulator. In test mode (`BTAUTH_E2E=1`) the scripted sensor of `BluetoothAuth.Fake` answers `auth` and `ble.*`
(`BTAUTH_E2E_SENSOR` makes it one that fails), and the keychain is the simulator's (or, headless, the driver's).

    APP_DIR=examples/bluetooth-auth APP_ROOT=BluetoothAuth SCHEME=BluetoothAuth \
      UI_JOURNEY="$PWD/examples/bluetooth-auth/.lake/build/bin/journeys" framework/native/ci/ui-tests

or, with no simulator, against the app itself (LeanNative.Journey.Wire):

    APP_DIR=examples/bluetooth-auth framework/native/ci/wire-journeys journeys

`JOURNEYS_SPEC.md` beside the package is its `--spec`; CI checks it is current. The screenshots are the
website's (CI publishes them). -/

namespace BluetoothAuth.Journeys
open LeanNative LeanNative.Journey LeanNative.Journey.English

/-- Test mode, with the sensor `BTAUTH_E2E_SENSOR` names (none: the one in range). -/
def testMode (sensor : Option String := none) : List (String × String) :=
  [("BTAUTH_E2E", "1")] ++ sensor.toList.map ("BTAUTH_E2E_SENSOR", ·)

/-- Launched in test mode with this sensor, and unlocked. -/
def unlocked (sensor : Option String := none) : UI Unit := do
  launch (testMode sensor)
  see "Test mode"
  click (Find.button "Unlock")
  isEnabled (Find.button "Connect") (within := 20)

/-- What the screen shows once the sensor has gone: no sensor and no rate shown, and Connect offered again. -/
def noSensor : UI Unit := do
  see "Not connected"
  seeNo "Connected: "
  -- the rate goes back to a dash: the model's `bpm` is reset with the sensor
  see "—"
  seeNo (Find.text "^\\d+ bpm$")
  isEnabled (Find.button "Connect")
  isDisabled (Find.button "Disconnect")

/-- Unlock, connect, read and reset the sensor, lock; a new launch remembers it until forgotten; then a sensor out
of range, one that goes out of range after three readings, and one disconnected by locking the app. -/
def monitor : Journey :=
  journey "Unlocking, reading the heart rate, and what happens when the sensor fails"
    "A person unlocks the monitor with Face ID, connects to the LeanNative HR sensor, watches its readings, resets its energy expended and locks the app; on a new launch the sensor is remembered until they forget it. Then the sensor is out of range, goes out of range after three readings, and is disconnected by locking the app, and each time the screen says so."
    (slug := "monitor")
  where
    step "Launching in test mode shows the 'Locked' screen with 'Unlock'" do
      launch (testMode none)
      see "Test mode"
      see "Locked"
      isEnabled (Find.button "Unlock")
      checkpoint "bluetooth-auth-locked" "The screen reads 'Locked' and offers 'Unlock'"

    step "Unlocking and connecting shows 'Connected: LeanNative HR', its readings, and 'Last sensor: LeanNative HR'" do
      click (Find.button "Unlock")
      see "Bluetooth: on" (within := 20)
      click (Find.button "Connect")
      see s!"Connected: {Fake.peripheralName}" (within := 20)
      -- three readings at least: the sensor sends one every 0.4 s, so the count does not stay at any one number
      waitFor (.text "^([3-9]|[1-9]\\d+) readings$") 20
      let bpm ← text (.text "^\\d+ bpm$")
      expect (Fake.rates.toList.any (s!"{·} bpm" == bpm)) s!"a rate the sensor sends: {bpm}"
      see s!"Last sensor: {Fake.peripheralName}"
      checkpoint "bluetooth-auth-reading" "The monitor reads 'Connected: LeanNative HR' and offers 'Reset energy expended'"

    step "'Reset energy expended' is acknowledged, 'Disconnect' leaves it 'Not connected', and 'Lock' locks it" do
      click (Find.button "Reset energy expended")
      see "energy expended reset"
      click (Find.button "Disconnect")
      noSensor
      click (Find.button "Lock")
      see "Locked"
      isEnabled (Find.button "Unlock")

    step "A new launch, unlocked, still shows 'Last sensor: LeanNative HR' until 'Forget'" do
      unlocked
      see s!"Last sensor: {Fake.peripheralName}"
      -- on a phone the Remembered section is below the fold: the screenshot is of what the claim is about
      expect (← scrollTo (Find.button "Forget")) "Forget cannot be scrolled into view"
      checkpoint "bluetooth-auth-remembered" "The monitor reads 'Last sensor: LeanNative HR' and offers 'Forget'"
      click (Find.button "Forget")
      see "No sensor remembered"
      isDisabled (Find.button "Forget")

    step "A sensor out of range: 'not connected: failed (timeout)', and Connect is offered again" do
      unlocked "absent"
      click (Find.button "Connect")
      see "not connected: failed (timeout)" (within := 20)
      noSensor

    step "A sensor that goes out of range after '3 readings': 'readings stopped: disconnected'" do
      unlocked "drops"
      click (Find.button "Connect")
      see "readings stopped: disconnected" (within := 20)
      noSensor
      see "3 readings"

    step "Locking while it reads disconnects the sensor, and the locked screen still says 'locked'" do
      unlocked
      click (Find.button "Connect")
      waitFor (.text "^[1-9]\\d* readings?$") 20
      click (Find.button "Lock")
      see "Locked"
      -- the readings end after the lock: their end must not overwrite the status line
      pause 2
      see "locked"
      seeNo "readings stopped"

end BluetoothAuth.Journeys

open BluetoothAuth.Journeys in
def main (args : List String) : IO UInt32 :=
  LeanNative.Journey.main [monitor] args (wire := some (LeanNative.Journey.Wire.app BluetoothAuth.app))
