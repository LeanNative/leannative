import LeanNative.Native
import SiloPhone.Manifest

/-! # SiloPhone: portable Silo OS phone showcase app

A modern 4-tab phone UI built exclusively with standard `LeanNative.Html` constructors
(`screen`, `tabs`, `list`, `section`, `col`, `row`, `text`, `labeled`, `button`,
`toggle`, `input`, `divider`, `spacer`, `identified`) and zero platform-specific code.
Runs identically on UIKit and on the freestanding `FramebufferShell` (`1344×2992@3`). -/

namespace SiloPhone
open LeanNative LeanNative.Native Lean

/-- A single Beeper message inside a thread. -/
structure Message where
  sender : String
  body : String
  outgoing : Bool
  deriving Repr, BEq, Inhabited

/-- A Beeper encrypted conversation thread. -/
structure Thread where
  id : String
  name : String
  unread : Nat
  messages : List Message
  deriving Repr, BEq, Inhabited

/-- Seeded Beeper inbox threads. -/
def initialThreads : List Thread :=
  [ { id := "alice"
      name := "Alice"
      unread := 2
      messages := [{ sender := "Alice", body := "Meet at 14:00?", outgoing := false }] }
  , { id := "silodev"
      name := "SiloDev"
      unread := 0
      messages := [{ sender := "SiloDev", body := "Build green", outgoing := false }] } ]

/-- Call state machine matching `SiloCallUi.lean`. -/
inductive CallState where
  | idle
  | dialing
  | ringing
  | inCall
  | incoming
  | ended
  deriving Repr, BEq, Inhabited

/-- Voice route matching `SiloCallUi.lean` (`WI-FI 7 SIP/RTP` vs `5G MODEM SIT`). -/
inductive CallRoute where
  | wifiSip
  | modemSit
  deriving Repr, BEq, Inhabited

def wifiProfiles : List String :=
  ["Silo-WiFi7-6GHz", "Studio-5G", "Offline-AP"]

def callRoutes : List String :=
  ["WI-FI 7 SIP/RTP", "5G MODEM SIT"]

/-- Full portable application state. -/
structure Model where
  locked : Bool := true
  pin : String := ""
  pinError : String := ""
  /-- Default tab after unlock is `3` ("Settings"). -/
  selectedTab : Nat := 3
  airplane : Bool := false
  wifi : Bool := true
  wifiProfileIdx : Nat := 0
  cellular : Bool := true
  lockdown : Bool := false
  modemBooted : Bool := false
  sipHost : String := "atlanta.voip.ms:5060"
  networkStatus : String := "Idle"
  dialed : String := ""
  callState : CallState := .idle
  callRoute : CallRoute := .wifiSip
  incomingCaller : String := ""
  callElapsedSec : Nat := 0
  rtpPkts : Nat := 0
  audioVu : Nat := 0
  dtmfLog : String := "None"
  muted : Bool := false
  speaker : Bool := false
  debugTrapCount : Nat := 0
  lastTrap : String := "None"
  threads : List Thread := initialThreads
  activeThread? : Option String := none
  replyDraft : String := ""
  deriving Repr, BEq, Inhabited

/-- Host responses delivered asynchronously back into `update`. -/
inductive Host where
  | webFetched (status : String)
  deriving Repr, BEq

/-- Every user and host message handled by `SiloPhone.update`. -/
inductive Msg where
  | pinDigit (d : String)
  | pinClear
  | pinUnlock
  | selectTab (idx : Nat)
  | setAirplane (on : Bool)
  | setWifi (on : Bool)
  | selectWifi (idx : Nat)
  | setCellular (on : Bool)
  | setLockdown (on : Bool)
  | bootModem
  | lockModem
  | fetchWeb
  | setCallRoute (idx : Nat)
  | dialDigit (d : String)
  | dialDelete
  | startCall
  | tickCall
  | simulateIncoming (caller : String)
  | answerCall
  | declineCall
  | sendDtmf (digit : String)
  | toggleMute
  | toggleSpeaker
  | endCall
  | simulateFault
  | clearFault
  | openThread (id : String)
  | closeThread
  | replyDraft (s : String)
  | sendReply
  | lockDevice
  | host (h : Host)
  deriving Repr, BEq

/-- Commands executed by `perform`. -/
inductive Cmd where
  /-- Deterministic offline stand-in for `http.get` inside simulator/framebuffer runs. -/
  | fetchWeb
  deriving ToJson, Repr, BEq

def vaultPin : String := "1337"
def maxDialLength : Nat := 15
def simulatedHttpReply : String := "HTTP 200 · 93.184.216.34"

def formatLength (n : Nat) : String :=
  s!"{if n < 10 then "0" else ""}{n}/{maxDialLength}"

def formatMmSs (sec : Nat) : String :=
  let m := sec / 60
  let s := sec % 60
  s!"{if m < 10 then "0" else ""}{m}:{if s < 10 then "0" else ""}{s}"

def routeHeadline : CallRoute → String
  | .wifiSip => "WI-FI 7 SIP/RTP · BCM4390"
  | .modemSit => "5G MODEM SIT · S2MPU"

def audioLine (m : Model) : String :=
  (if m.muted then "[MIC MUTED]" else "MIC: LIVE") ++ " · " ++
  (if m.speaker then "SPK: CS35L41" else "EAR: CS40L26")

def dtmfLabel : String → String
  | "5" => "5 (770+1336 Hz)"
  | d => d

def maskedPin (pin : String) : String :=
  let slots := (List.range 4).map fun i => if i < pin.length then "•" else "_"
  " ".intercalate slots

def shieldStatus (m : Model) : String :=
  if m.lockdown then "Shield: Lockdown OK" else "Shield: Standard"

def modemStatus (m : Model) : String :=
  if m.airplane then "DENY"
  else if m.modemBooted then "CAGED 2MB"
  else "DENY"

def wifiStatus (m : Model) : String :=
  if m.airplane || !m.wifi || m.lockdown then "DENY" else "OPEN"

def usbStatus (m : Model) : String :=
  if m.lockdown then "DENY" else "CAGED 2MB"

private def appendReply (threads : List Thread) (tid : String) (text : String) : List Thread :=
  threads.map fun t =>
    if t.id == tid then
      { t with
        unread := 0
        messages := t.messages ++ [{ sender := "You", body := text, outgoing := true }] }
    else t

def update : Msg → Model → Model
  | .pinDigit d, m =>
    if m.pin.length >= 4 then m
    else { m with pin := m.pin ++ d, pinError := "" }
  | .pinClear, m =>
    { m with pin := "", pinError := "" }
  | .pinUnlock, m =>
    if m.pin == vaultPin then
      { m with locked := false, pin := "", pinError := "", selectedTab := 3 }
    else
      { m with pinError := "Invalid PIN" }
  | .selectTab idx, m =>
    { m with selectedTab := idx, activeThread? := none }
  | .setAirplane on, m =>
    -- Underlying `wifi` and `cellular` booleans are preserved when Airplane Mode toggles.
    { m with airplane := on, modemBooted := if on then false else m.modemBooted }
  | .setWifi on, m =>
    if m.airplane then m else { m with wifi := on }
  | .selectWifi idx, m =>
    { m with wifiProfileIdx := idx % wifiProfiles.length }
  | .setCellular on, m =>
    if m.airplane then m else { m with cellular := on }
  | .setLockdown on, m =>
    { m with lockdown := on }
  | .bootModem, m =>
    if m.airplane then m else { m with modemBooted := true }
  | .lockModem, m =>
    { m with modemBooted := false }
  | .fetchWeb, m =>
    { m with networkStatus := "Fetching…" }
  | .setCallRoute idx, m =>
    { m with callRoute := if idx == 0 then .wifiSip else .modemSit }
  | .dialDigit d, m =>
    if m.dialed.length >= maxDialLength then m
    else { m with dialed := m.dialed ++ d }
  | .dialDelete, m =>
    if m.dialed.isEmpty then m
    else { m with dialed := (m.dialed.dropEnd 1).toString }
  | .startCall, m =>
    if m.dialed.isEmpty then m
    else
      { m with
        callState := .dialing
        incomingCaller := ""
        callElapsedSec := 0
        rtpPkts := 0
        audioVu := 0
        dtmfLog := "None"
        muted := false
        speaker := false }
  | .tickCall, m =>
    if m.callState == .dialing || m.callState == .ringing then
      { m with
        callState := .inCall
        callElapsedSec := 1
        rtpPkts := 50
        audioVu := if m.muted then 0 else 11 }
    else if m.callState == .inCall then
      { m with
        callElapsedSec := m.callElapsedSec + 1
        rtpPkts := m.rtpPkts + 50
        audioVu := if m.muted then 0 else (if m.callElapsedSec % 2 == 0 then 9 else 12) }
    else m
  | .simulateIncoming caller, m =>
    { m with
      callState := .incoming
      incomingCaller := caller
      callElapsedSec := 0
      rtpPkts := 0
      audioVu := 9
      muted := false
      speaker := false
      dtmfLog := "None" }
  | .answerCall, m =>
    if m.callState == .incoming then
      { m with
        callState := .inCall
        callElapsedSec := 1
        rtpPkts := 50
        audioVu := 11 }
    else m
  | .declineCall, m =>
    { m with
      callState := .idle
      incomingCaller := ""
      callElapsedSec := 0
      rtpPkts := 0
      audioVu := 0
      dtmfLog := "603 Decline" }
  | .sendDtmf digit, m =>
    { m with dtmfLog := dtmfLabel digit }
  | .toggleMute, m =>
    let nextMuted := !m.muted
    { m with
      muted := nextMuted
      audioVu := if nextMuted then 0 else (if m.callState == .inCall then 11 else m.audioVu) }
  | .toggleSpeaker, m =>
    { m with speaker := !m.speaker }
  | .endCall, m =>
    { m with
      callState := .idle
      incomingCaller := ""
      callElapsedSec := 0
      rtpPkts := 0
      audioVu := 0
      muted := false
      speaker := false }
  | .simulateFault, m =>
    { m with
      debugTrapCount := m.debugTrapCount + 1
      lastTrap := "EL1 fault trapped (Stage-2 / guard)" }
  | .clearFault, m =>
    { m with lastTrap := "None" }
  | .openThread id, m =>
    { m with activeThread? := some id, replyDraft := "" }
  | .closeThread, m =>
    { m with activeThread? := none, replyDraft := "" }
  | .replyDraft s, m =>
    { m with replyDraft := s }
  | .sendReply, m =>
    let trimmed := m.replyDraft.trimAscii.toString
    match m.activeThread? with
    | none => m
    | some tid =>
      if trimmed.isEmpty then m
      else { m with threads := appendReply m.threads tid trimmed, replyDraft := "" }
  | .lockDevice, m =>
    { m with
      locked := true
      pin := ""
      pinError := ""
      activeThread? := none
      callState := .idle
      incomingCaller := ""
      callElapsedSec := 0
      rtpPkts := 0
      audioVu := 0
      muted := false
      speaker := false }
  | .host (.webFetched status), m =>
    { m with networkStatus := status }

def cmds : Msg → Model → List Cmd
  | .fetchWeb, _ => [.fetchWeb]
  | _, _ => []

/-- Simulator-safe `perform`: avoids live network sockets while preserving async `Effects.post` flow. -/
def perform (c : Cmd) (fx : Effects Host) : IO Unit :=
  match c with
  | .fetchWeb => fx.post (.webFetched simulatedHttpReply)

private def lockView (m : Model) : Html Msg :=
  let statusText := if m.pinError.isEmpty then "Device locked" else m.pinError
  let statusTone := if m.pinError.isEmpty then Tone.secondary else Tone.negative
  let digitBtn (d : String) : Html Msg :=
    .button d .secondary (some (.pinDigit d))
  .screen "Silo OS" none
    [ .list
      [ .section "Vault Lock" "Stage-2 isolated EL1 unikernel"
          [ Html.centered (.text "Enter Vault PIN" .title)
          , Html.centered (Html.mono (.text (maskedPin m.pin) .largeTitle))
          , Html.centered (Html.tone statusTone (.text statusText .callout)) ]
      , .section "Keypad" "PIN required before EL1 vault keys unseal"
          [ .row [ digitBtn "1", digitBtn "2", digitBtn "3" ]
          , .row [ digitBtn "4", digitBtn "5", digitBtn "6" ]
          , .row [ digitBtn "7", digitBtn "8", digitBtn "9" ]
          , .row
              [ .button "Clear" .plain (some .pinClear)
              , digitBtn "0"
              , .button "Unlock" .primary (some .pinUnlock) ] ] ] ]

private def settingsView (m : Model) : Html Msg :=
  let shieldTone := if m.lockdown then Tone.positive else Tone.standard
  let radioRows : List (Html Msg) :=
    if m.airplane then
      [ .toggle "Airplane Mode" m.airplane Msg.setAirplane
      , .labeled "Wi-Fi Radio" "Disabled (Airplane)"
      , .labeled "Cellular Radio" "Disabled (Airplane)" ]
    else
      [ .toggle "Airplane Mode" m.airplane Msg.setAirplane
      , .toggle "Wi-Fi" m.wifi Msg.setWifi
      , .picker "Wi-Fi Profile" wifiProfiles m.wifiProfileIdx Msg.selectWifi
      , .toggle "Cellular" m.cellular Msg.setCellular ]
  .screen "Settings" none
    [ .list
      [ .section "Security" "Hardware-enforced Silo Shield controls"
          [ Html.tone shieldTone (.text (shieldStatus m) .title3)
          , .toggle "Lockdown (Shield)" m.lockdown Msg.setLockdown ]
      , .section "Radios" "Airplane Mode disables radio toggles while preserving preferences"
          radioRows
      , .section "Radio & S2MPU" "Live Stage-2 peripheral isolation status"
          [ .labeled "MODEM" (modemStatus m)
          , .labeled "WIFI" (wifiStatus m)
          , .labeled "CAM" "DENY"
          , .labeled "USB" (usbStatus m)
          , .labeled "DISP" "OPEN"
          , .labeled "SIP Trunk" m.sipHost
          , .divider
          , .row
              [ .button "Boot 5G Modem" .primary (if m.airplane then none else some .bootModem)
              , .spacer
              , .button "Lock Modem" .plain (some .lockModem) ]
          , .labeled "Network" m.networkStatus
          , .button "Fetch Web" .secondary (some .fetchWeb) ] ] ]

private def dialerView (m : Model) : Html Msg :=
  let digitBtn (d : String) : Html Msg :=
    .button d .secondary (some (.dialDigit d))
  .screen "Phone" none
    [ .list
      [ .section "Dialer" "Hardware-isolated voice channel"
          [ .picker "Call Route" callRoutes (if m.callRoute == .wifiSip then 0 else 1) Msg.setCallRoute
          , .labeled "Dialed" (if m.dialed.isEmpty then "—" else m.dialed)
          , .labeled "Length" (formatLength m.dialed.length)
          , .labeled "Last Event" m.dtmfLog ]
      , .section "Keypad" ""
          [ .row [ digitBtn "1", digitBtn "2", digitBtn "3" ]
          , .row [ digitBtn "4", digitBtn "5", digitBtn "6" ]
          , .row [ digitBtn "7", digitBtn "8", digitBtn "9" ]
          , .row
              [ .button "DEL" .plain (if m.dialed.isEmpty then none else some .dialDelete)
              , digitBtn "0"
              , .button "CALL" .primary (if m.dialed.isEmpty then none else some .startCall) ] ]
      , .section "Incoming" "Simulate inbound SIP INVITE for verification"
          [ .button "Incoming Demo" .secondary (some (.simulateIncoming "5558675309")) ] ] ]

private def incomingCallView (m : Model) : Html Msg :=
  .screen "Incoming Call" none
    [ .list
      [ .section "Incoming" "RFC 3261 SIP INVITE over isolated voice path"
          [ Html.centered (Html.tone .positive (.text "INCOMING CALL" .title))
          , Html.centered (.text (routeHeadline m.callRoute) .caption)
          , Html.centered (Html.mono (.text m.incomingCaller .largeTitle))
          , .labeled "Codec" "PCMU 8K · AoC 160-sample" ]
      , .section "Respond" ""
          [ .row
              [ .button "Decline" .destructive (some .declineCall)
              , .spacer
              , .button "Answer" .primary (some .answerCall) ] ] ] ]

private def inCallView (m : Model) : Html Msg :=
  let headline :=
    if m.callState == .inCall then s!"IN CALL {formatMmSs m.callElapsedSec}"
    else "Dialing [EL2 Secure]"
  let peer := if m.incomingCaller.isEmpty then m.dialed else m.incomingCaller
  .screen "Active Call" none
    [ .list
      [ .section "Call Status" "Voice DMA caged inside EL2 audio domain"
          [ Html.centered (.text headline .title)
          , Html.centered (Html.mono (.text peer .largeTitle))
          , Html.centered (Html.tone .positive (.text (routeHeadline m.callRoute) .caption))
          , .labeled "Audio" (audioLine m)
          , .labeled "RTP / Codec" s!"{m.rtpPkts} pkts · PCMU 8K"
          , .labeled "Audio VU" s!"{m.audioVu}/15"
          , .labeled "DTMF" m.dtmfLog ]
      , .section "Controls" ""
          [ .row
              [ .button (if m.muted then "Muted" else "Mute")
                  (if m.muted then .primary else .secondary) (some .toggleMute)
              , .button (if m.speaker then "Speaker: CS35L41" else "Speaker")
                  (if m.speaker then .primary else .secondary) (some .toggleSpeaker) ]
          , .row
              [ .button "DTMF 5" .secondary (some (.sendDtmf "5"))
              , .button "Connect / +1s" .secondary (some .tickCall) ]
          , .divider
          , .button "End Call" .destructive (some .endCall) ] ] ]

private def phoneView (m : Model) : Html Msg :=
  match m.callState with
  | .incoming => incomingCallView m
  | .dialing | .ringing | .inCall => inCallView m
  | _ => dialerView m

private def beeperInboxView (m : Model) : Html Msg :=
  let rows := m.threads.map fun t =>
    let preview := match t.messages.getLast? with
      | some msg => msg.body
      | none => ""
    Html.identified s!"rowKey:thread:{t.id}"
      (.row
        [ .col
            [ .text t.name .headline
            , .text preview .caption ]
        , .spacer
        , Html.badge (.text s!"{t.unread}" .caption)
        , .button "Open" .plain (some (.openThread t.id)) ])
  .screen "Beeper" none
    [ .list
      [ .section "Inbox" "Encrypted messaging threads" rows ] ]

private def beeperThreadView (m : Model) (t : Thread) : Html Msg :=
  let bubbles := t.messages.map fun msg =>
    if msg.outgoing then
      .row [ .spacer, Html.badge (.text msg.body .body) ]
    else
      .row [ .text msg.body .body, .spacer ]
  .screen t.name none
    [ .list
      [ .section "" ""
          [ .row [ .button "< Back" .plain (some .closeThread), .spacer, .text "Encrypted thread" .caption ] ]
      , .section "Messages" s!"{t.messages.length} message(s)" bubbles
      , .section "Reply" ""
          [ .input .plain "Reply" "Reply..." m.replyDraft Msg.replyDraft (some .sendReply)
          , .button "Send" .primary (if m.replyDraft.trimAscii.isEmpty then none else some .sendReply) ] ] ]
    (largeTitle := false) (depth := 1)

private def beeperView (m : Model) : Html Msg :=
  match m.activeThread? with
  | none => beeperInboxView m
  | some tid =>
    match m.threads.find? (·.id == tid) with
    | some t => beeperThreadView m t
    | none => beeperInboxView m

private def vaultView (m : Model) : Html Msg :=
  .screen "Vault" none
    [ .list
      [ .section "Hardware Vault" "Compiled from SiloPhone.Manifest"
          [ .labeled "Status" "Unlocked"
          , .labeled "EL1 Blocks" s!"{siloPhoneUnikernel.el1ArenaOffsetBlocks}..{siloPhoneUnikernel.el1ArenaOffsetBlocks + siloPhoneUnikernel.el1BlockCount - 1} ({siloPhoneUnikernel.el1BlockCount * 2} MiB)"
          , .labeled "Shared Ring" s!"Block {siloPhoneUnikernel.sharedBlock} (RW/NX)"
          , .labeled "S2MPU Policy" (", ".intercalate siloPhoneSpec.uses) ]
      , .section "Debug Crash Guard" "Non-fatal EL1 exception telemetry"
          [ .labeled "Fault Traps" s!"{m.debugTrapCount} · {m.lastTrap}"
          , .row
              [ .button "Test Fault Trap" .secondary (some .simulateFault)
              , .spacer
              , .button "Clear Trap" .plain (some .clearFault) ] ]
      , .section "Session" "Immediately zero vault session state and return to BFU Lock"
          [ .button "Lock Device" .destructive (some .lockDevice) ] ] ]

def view (m : Model) : Html Msg :=
  if m.locked then
    lockView m
  else
    let body := match m.selectedTab with
      | 0 => phoneView m
      | 1 => beeperView m
      | 2 => vaultView m
      | _ => settingsView m
    .tabs
      ["Phone", "Beeper", "Vault", "Settings"]
      ["phone", "bubble.left.and.bubble.right", "lock.shield", "gear"]
      m.selectedTab
      Msg.selectTab
      [body]

def app : Native.App Model Msg Cmd Host :=
  { init := {}, update, view, cmds, host := Msg.host, perform }

initialize Native.register app

end SiloPhone
