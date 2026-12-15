import LeanNative.Journey
import SiloPhone.App

/-! # SiloPhone's Journey v2 tour

Drives `SiloPhone` strictly by visible labels, roles, and the audited
`Scope.rowKey "thread" "alice"` selector over the 10-op Journey v2 protocol.
Verifies state transitions against `SiloPhone.update`, enforces strict WCAG 2.1 AA
(`4.5:1`) `auditVisual` at Pixel `1344×2992@3` across both dark and light appearances,
and emits deterministic `journeys.json`, `trace.json`, and `trace.md`:

    APP_DIR=examples/silo-phone APP_ROOT=SiloPhone \
      FB_VIEWPORT=1344x2992@3 FB_SAFE_TOP=170 framework/native/ci/fb-journeys
-/

namespace SiloPhone.Journeys
open LeanNative LeanNative.Journey

/-- Strict WCAG 2.1 AA (`4.5:1`) visual audit rules at Pixel `1344×2992@3`.
`safeTop` is in logical points (`170 / 3`); `safeBottom := 0` inherits `FB_SAFE_BOTTOM`
from the host config (`2956` when supplied, viewport height otherwise). -/
def strictRules : AuditRules :=
  { safeTop := 170.0 / 3.0
    safeBottom := 0
    minContrastX10 := 45 }

private def applyMsgs (msgs : List Msg) (m : Model := app.init) : Model :=
  msgs.foldl (fun acc msg => update msg acc) m

/-- Full Silo OS phone tour: BFU lock/unlock, Airplane/Lockdown/S2MPU/http.get,
light appearance, dialer/in-call, Beeper thread reply via `Scope.rowKey`, and vault relock. -/
def siloPhoneTour : LeanNative.Journey :=
  { slug := "silo-phone-tour"
    run := do
      phase "bfu-lock-and-unlock" do
        launch
        configure { appearance := some "dark" }
        let _ ← waitIdle
        expect (Target.text "Enter Vault PIN")
        expect (Target.text "Device locked")
        auditVisual strictRules
        discard <| capture "01-silo-lock"

        -- Wrong PIN must stay locked and report "Invalid PIN".
        tap (Target.button "0") (times := 4)
        tap (Target.button "Unlock")
        let badPinModel := applyMsgs [.pinDigit "0", .pinDigit "0", .pinDigit "0", .pinDigit "0", .pinUnlock]
        oracleCheck "wrong-pin-locked" badPinModel.locked true
        expect (Target.text "Invalid PIN")

        -- Clear and enter valid PIN "1337".
        tap (Target.button "Clear")
        tap (Target.button "1")
        tap (Target.button "3") (times := 2)
        tap (Target.button "7")
        tap (Target.button "Unlock")
        let unlocked := applyMsgs [.pinClear, .pinDigit "1", .pinDigit "3", .pinDigit "3", .pinDigit "7", .pinUnlock] badPinModel
        oracleCheck "unlocked-tab-settings" unlocked.selectedTab 3
        expect (Target.text (shieldStatus unlocked))
        auditVisual strictRules
        discard <| capture "02-silo-settings"

      phase "airplane-lockdown-radio" do
        let base := applyMsgs [.pinDigit "1", .pinDigit "3", .pinDigit "3", .pinDigit "7", .pinUnlock]

        setToggle (Target.toggle "Airplane Mode") true
        let airOn := update (.setAirplane true) base
        expectValue (Target.labeled "MODEM") (modemStatus airOn)
        expectValue (Target.labeled "WIFI") (wifiStatus airOn)
        expectValue (Target.labeled "Wi-Fi Radio") "Disabled (Airplane)"

        setToggle (Target.toggle "Lockdown (Shield)") true
        let lockedDown := update (.setLockdown true) airOn
        expect (Target.text (shieldStatus lockedDown))
        auditVisual strictRules
        discard <| capture "03-silo-airplane-lockdown"

        -- Turn Airplane Mode OFF: Wi-Fi, Cellular, and Lockdown must remain preserved ON.
        setToggle (Target.toggle "Airplane Mode") false
        let airOff := update (.setAirplane false) lockedDown
        oracleCheck "wifi-preserved" airOff.wifi true
        oracleCheck "cellular-preserved" airOff.cellular true
        oracleCheck "lockdown-preserved" airOff.lockdown true
        expectValue (Target.toggle "Wi-Fi") "1"
        expectValue (Target.toggle "Cellular") "1"
        expectValue (Target.toggle "Lockdown (Shield)") "1"

        tap (Target.button "Boot 5G Modem")
        let modemOn := update .bootModem airOff
        oracleCheck "modem-caged" (modemStatus modemOn) "CAGED 2MB"
        expectValue (Target.labeled "MODEM") "CAGED 2MB"

        tap (Target.button "Lock Modem")
        let modemOff := update .lockModem modemOn
        expectValue (Target.labeled "MODEM") (modemStatus modemOff)

        tap (Target.button "Fetch Web")
        let fetched := update (.host (.webFetched simulatedHttpReply)) (update .fetchWeb modemOff)
        expectValue (Target.labeled "Network") fetched.networkStatus

      phase "light-appearance" do
        configure { appearance := some "light" }
        try
          let _ ← waitIdle
          auditVisual strictRules
          discard <| capture "04-silo-settings-light"
        finally
          configure { appearance := some "dark" }
          let _ ← waitIdle

      phase "dialer-and-incall" do
        tap (Target.tab "Phone")
        for d in ["5", "5", "5", "1", "2", "3", "4"] do
          tap (Target.button d)
        tap (Target.button "DEL")
        let dialed := applyMsgs ([.dialDigit "5", .dialDigit "5", .dialDigit "5", .dialDigit "1",
          .dialDigit "2", .dialDigit "3", .dialDigit "4", .dialDelete])
        oracleCheck "dialed-digits" dialed.dialed "555123"
        oracleCheck "dialed-length" (formatLength dialed.dialed.length) "06/15"
        expectValue (Target.labeled "Dialed") "555123"
        expectValue (Target.labeled "Length") "06/15"
        auditVisual strictRules
        discard <| capture "05-silo-dialer"

        tap (Target.button "4")
        tap (Target.button "CALL")
        expect (Target.text "Dialing [EL2 Secure]")
        tap (Target.button "Connect / +1s")
        expect (Target.text "IN CALL 00:01")
        expectValue (Target.labeled "RTP / Codec") "50 pkts · PCMU 8K"
        tap (Target.button "Mute")
        expect (Target.button "Muted")
        tap (Target.button "Speaker")
        expect (Target.button "Speaker: CS35L41")
        tap (Target.button "DTMF 5")
        expectValue (Target.labeled "DTMF") "5 (770+1336 Hz)"
        auditVisual strictRules
        discard <| capture "06-silo-incall"

        tap (Target.button "End Call")
        expect (Target.labeled "Length")

      phase "incoming-call-flow" do
        tap (Target.button "Incoming Demo")
        expect (Target.text "INCOMING CALL")
        expect (Target.text "5558675309")
        auditVisual strictRules
        discard <| capture "08-silo-incoming"

        tap (Target.button "Answer")
        expect (Target.text "IN CALL 00:01")
        expect (Target.text "5558675309")
        tap (Target.button "End Call")
        expect (Target.labeled "Length")

        tap (Target.button "Incoming Demo")
        tap (Target.button "Decline")
        expectValue (Target.labeled "Last Event") "603 Decline"

      phase "beeper-thread-reply" do
        tap (Target.tab "Beeper")
        -- Audited dynamic row selector disambiguates colliding "Open" buttons across threads.
        tap (Target.button "Open" (Scope.rowKey "thread" "alice"))
        expect (Target.text "Meet at 14:00?")
        enter (Target.field "Reply") "OK"
        tap (Target.button "Send")
        expect { role := .statusBadge, label := "OK" }
        auditVisual strictRules

        tap (Target.button "< Back")
        expect { role := .statusBadge, label := "0", scope := Scope.rowKey "thread" "alice" }
        auditVisual strictRules
        discard <| capture "07-silo-beeper"

      phase "vault-and-relock" do
        tap (Target.tab "Vault")
        expectValue (Target.labeled "EL1 Blocks") "24..47 (48 MiB)"
        expectValue (Target.labeled "Shared Ring") "Block 16 (RW/NX)"
        tap (Target.button "Test Fault Trap")
        expectValue (Target.labeled "Fault Traps") "1 · EL1 fault trapped (Stage-2 / guard)"
        auditVisual strictRules
        tap (Target.button "Lock Device")
        expect (Target.text "Enter Vault PIN") }

end SiloPhone.Journeys

open SiloPhone.Journeys in
def main (args : List String) : IO UInt32 :=
  LeanNative.Journey.main [siloPhoneTour] args
