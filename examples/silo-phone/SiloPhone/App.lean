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

/-- A scanned Wi-Fi access point from EL2/host radio state. -/
structure WifiAp where
  ssid : String
  rssi : Int
  channel : Nat
  secure : Bool
  deriving Repr, BEq, Inhabited

/-- Active sub-screen within Settings → Radios. -/
inductive WifiSubView where
  | home
  | picker
  | password
  deriving Repr, BEq, Inhabited

/-- On-screen keyboard layer shared by Wi-Fi join & Beeper reply compose. -/
inductive KbdMode where
  | lower
  | upper
  | sym
  deriving Repr, BEq, Inhabited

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
  liveHw : Bool := false
  batteryPct : Nat := 255
  aocReady : Bool := false
  sipRegistered : Bool := false
  wifiConnected : Bool := false
  wifiCurSsid : String := ""
  wifiIp : String := ""
  wifiStatusMsg : String := "Tap Scan Wi-Fi"
  wifiAps : List WifiAp := []
  wifiSubView : WifiSubView := .home
  wifiSelSsid : String := ""
  wifiSelSecure : Bool := true
  wifiPwDraft : String := ""
  wifiShowPw : Bool := false
  kbdMode : KbdMode := .lower
  s2Modem : String := "DENY"
  s2Wifi : String := "OPEN"
  s2Cam : String := "DENY"
  s2Usb : String := "CAGED 2MB"
  s2Disp : String := "OPEN"
  beeperSyncStatus : String := "Tap Sync to load chats"
  beeperUnreadTotal : Nat := 0
  beeperKbdOpen : Bool := false
  hasCamera : Bool := false
  deriving Repr, BEq, Inhabited

/-- Host responses delivered asynchronously back into `update`. -/
inductive Host where
  | webFetched (status : String)
  | hwSnapshot
      (lockdown airplane wifiEn cellEn cellUp wifiReady aocReady sipOk : Bool)
      (batPct : Nat)
      (s2Modem s2Wifi s2Cam s2Usb s2Disp netStatus : String)
      (dialed : String)
      (callState : CallState)
      (incomingCaller : String)
      (elapsed rtpPkts audioVu : Nat)
      (muted speaker hasCamera : Bool)
  | wifiSnapshot (curSsid ip statusMsg : String) (aps : List WifiAp)
  | beeperSnapshot (syncStatus : String) (unreadTotal : Nat) (threads : List Thread)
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
  | openWifiPicker
  | closeWifiPicker
  | scanWifi
  | retryDhcp
  | pickWifiAp (idx : Nat)
  | closeWifiPassword
  | toggleShowWifiPw
  | kbdChar (c : String)
  | kbdBackspace
  | kbdClear
  | kbdSpace
  | kbdSetMode (mode : KbdMode)
  | joinWifi
  | syncBeeper
  | toggleBeeperKbd
  | beeperKbdChar (c : String)
  | beeperKbdBackspace
  | beeperKbdClear
  | beeperKbdSpace
  | openCamera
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

private def dropLastChar (s : String) : String :=
  if s.isEmpty then "" else (s.dropEnd 1).toString

private def appendKeyLimited (s c : String) (cap : Nat) : String :=
  if s.length >= cap then s else s ++ c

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
    { m with
      selectedTab := idx
      activeThread? := none
      wifiSubView := .home
      wifiPwDraft := ""
      beeperKbdOpen := false }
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
  | .openWifiPicker, m =>
    { m with wifiSubView := .picker }
  | .closeWifiPicker, m =>
    { m with wifiSubView := .home, wifiPwDraft := "" }
  | .scanWifi, m =>
    { m with wifiStatusMsg := "Scanning…" }
  | .retryDhcp, m =>
    { m with wifiStatusMsg := "DHCP…" }
  | .pickWifiAp idx, m =>
    match m.wifiAps[idx]? with
    | none => m
    | some ap =>
      if ap.secure then
        { m with
          wifiSelSsid := ap.ssid
          wifiSelSecure := true
          wifiPwDraft := ""
          wifiShowPw := false
          kbdMode := .lower
          wifiSubView := .password }
      else
        { m with
          wifiSelSsid := ap.ssid
          wifiSelSecure := false
          wifiPwDraft := ""
          wifiShowPw := false
          wifiStatusMsg := "Joining…" }
  | .closeWifiPassword, m =>
    { m with wifiSubView := .picker, wifiPwDraft := "" }
  | .toggleShowWifiPw, m =>
    { m with wifiShowPw := !m.wifiShowPw }
  | .kbdChar c, m =>
    { m with wifiPwDraft := appendKeyLimited m.wifiPwDraft c 64 }
  | .kbdBackspace, m =>
    { m with wifiPwDraft := dropLastChar m.wifiPwDraft }
  | .kbdClear, m =>
    { m with wifiPwDraft := "" }
  | .kbdSpace, m =>
    { m with wifiPwDraft := appendKeyLimited m.wifiPwDraft " " 64 }
  | .kbdSetMode mode, m =>
    { m with kbdMode := mode }
  | .joinWifi, m =>
    if !m.wifiPwDraft.isEmpty || !m.wifiSelSecure then
      { m with wifiPwDraft := "", wifiSubView := .picker, wifiStatusMsg := "Joining…" }
    else m
  | .syncBeeper, m =>
    { m with beeperSyncStatus := "Syncing…" }
  | .toggleBeeperKbd, m =>
    { m with beeperKbdOpen := !m.beeperKbdOpen }
  | .beeperKbdChar c, m =>
    { m with replyDraft := appendKeyLimited m.replyDraft c 96 }
  | .beeperKbdBackspace, m =>
    { m with replyDraft := dropLastChar m.replyDraft }
  | .beeperKbdClear, m =>
    { m with replyDraft := "" }
  | .beeperKbdSpace, m =>
    { m with replyDraft := appendKeyLimited m.replyDraft " " 96 }
  | .openCamera, m => m
  | .setCallRoute idx, m =>
    { m with callRoute := if idx == 0 then .wifiSip else .modemSit }
  | .dialDigit d, m =>
    if m.dialed.length >= maxDialLength then m
    else { m with dialed := m.dialed ++ d }
  | .dialDelete, m =>
    if m.dialed.isEmpty then m
    else { m with dialed := dropLastChar m.dialed }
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
    { m with activeThread? := some id, replyDraft := "", beeperKbdOpen := false }
  | .closeThread, m =>
    { m with activeThread? := none, replyDraft := "", beeperKbdOpen := false }
  | .replyDraft s, m =>
    { m with replyDraft := s }
  | .sendReply, m =>
    let trimmed := m.replyDraft.trimAscii.toString
    match m.activeThread? with
    | none => m
    | some tid =>
      if trimmed.isEmpty then m
      else { m with
        threads := appendReply m.threads tid trimmed
        replyDraft := ""
        beeperKbdOpen := false }
  | .lockDevice, m =>
    { m with
      locked := true
      pin := ""
      pinError := ""
      activeThread? := none
      beeperKbdOpen := false
      wifiSubView := .home
      wifiPwDraft := ""
      callState := .idle
      incomingCaller := ""
      callElapsedSec := 0
      rtpPkts := 0
      audioVu := 0
      muted := false
      speaker := false }
  | .host (.webFetched status), m =>
    { m with networkStatus := status }
  | .host (.hwSnapshot ld ap wf ce _cup wfr aoc sip bat s2m s2w s2c s2u s2d net dial cst inc el rtp vu isMuted spk cam), m =>
    { m with
      liveHw := true
      lockdown := ld
      airplane := ap
      wifi := wf
      cellular := ce
      wifiConnected := wfr
      aocReady := aoc
      sipRegistered := sip
      batteryPct := bat
      s2Modem := s2m
      s2Wifi := s2w
      s2Cam := s2c
      s2Usb := s2u
      s2Disp := s2d
      networkStatus := net
      dialed := dial
      callState := cst
      incomingCaller := inc
      callElapsedSec := el
      rtpPkts := rtp
      audioVu := vu
      muted := isMuted
      speaker := spk
      hasCamera := cam }
  | .host (.wifiSnapshot curSsid ip statusMsg aps), m =>
    { m with
      liveHw := true
      wifiCurSsid := curSsid
      wifiIp := ip
      wifiStatusMsg := statusMsg
      wifiAps := aps }
  | .host (.beeperSnapshot syncStatus unreadTotal ths), m =>
    { m with
      liveHw := true
      beeperSyncStatus := syncStatus
      beeperUnreadTotal := unreadTotal
      threads := ths }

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

private def kbdKeyRow (keys : List String) (submitMsg : Msg) (onChar : String → Msg)
    (primaryLast : Bool := false) : Html Msg :=
  let n := keys.length
  let btns := keys.mapIdx fun i k =>
    let role := if primaryLast && i + 1 == n then ButtonRole.primary else .secondary
    let act := if i + 1 == n && primaryLast then submitMsg else onChar k
    Html.button k role (some act)
  .row btns

private def qwertyRows (mode : KbdMode) (submitLabel : String)
    (onChar : String → Msg) (onSpace onClear onBack : Msg)
    (onSetMode : KbdMode → Msg) (submitMsg : Msg) : List (Html Msg) :=
  let r0 := kbdKeyRow ["1","2","3","4","5","6","7","8","9","0"] submitMsg onChar
  let mkSpecialRow (keys : List (String × ButtonRole × Msg)) : Html Msg :=
    .row (keys.map fun (lbl, role, msg) => Html.button lbl role (some msg))
  match mode with
  | .upper =>
    let r1 := kbdKeyRow ["Q","W","E","R","T","Y","U","I","O","P"] submitMsg onChar
    let r2 := kbdKeyRow ["A","S","D","F","G","H","J","K","L"] submitMsg onChar
    let r3 := mkSpecialRow
      ( [("aa", .secondary, onSetMode .lower)] ++
        (["Z","X","C","V","B","N","M"].map fun c => (c, .secondary, onChar c)) ++
        [("<=", .secondary, onBack)] )
    let r4 := mkSpecialRow
      [ ("SYM", .secondary, onSetMode .sym)
      , ("SPC", .secondary, onSpace)
      , ("CLR", .secondary, onClear)
      , (submitLabel, .primary, submitMsg) ]
    [r0, r1, r2, r3, r4]
  | .sym =>
    let r1 := kbdKeyRow ["!","@","#","$","%","^","&","*","(",")"] submitMsg onChar
    let r2 := kbdKeyRow ["-","_","=","+","[","]","{","}","\\","|"] submitMsg onChar
    let r3 := kbdKeyRow [";",":","'","\"",",",".","<",">","/","?"] submitMsg onChar
    let r4 := mkSpecialRow
      [ ("abc", .secondary, onSetMode .lower)
      , ("~", .secondary, onChar "~")
      , ("`", .secondary, onChar "`")
      , ("SPC", .secondary, onSpace)
      , ("CLR", .secondary, onClear)
      , ("<=", .secondary, onBack) ]
    let r5 := mkSpecialRow [(submitLabel, .primary, submitMsg)]
    [r0, r1, r2, r3, r4, r5]
  | .lower =>
    let r1 := kbdKeyRow ["q","w","e","r","t","y","u","i","o","p"] submitMsg onChar
    let r2 := kbdKeyRow ["a","s","d","f","g","h","j","k","l"] submitMsg onChar
    let r3 := mkSpecialRow
      ( [("Aa", .secondary, onSetMode .upper)] ++
        (["z","x","c","v","b","n","m"].map fun c => (c, .secondary, onChar c)) ++
        [("<=", .secondary, onBack)] )
    let r4 := mkSpecialRow
      [ ("SYM", .secondary, onSetMode .sym)
      , ("SPC", .secondary, onSpace)
      , ("CLR", .secondary, onClear)
      , (submitLabel, .primary, submitMsg) ]
    [r0, r1, r2, r3, r4]

private def wifiApLabel (idx : Nat) (ap : WifiAp) : String :=
  let shortSsid := if ap.ssid.length <= 18 then ap.ssid else (ap.ssid.take 18).toString ++ ".."
  let sec := if ap.secure then "WPA2" else "OPEN"
  s!"{idx + 1}. {shortSsid} ({ap.channel}/{ap.rssi} {sec})"

private def wifiPickerView (m : Model) : Html Msg :=
  let topBtns :=
    if m.wifiConnected then
      [ .button "< Back" .plain (some .closeWifiPicker)
      , .button "Scan Wi-Fi" .primary (some .scanWifi)
      , .button "DHCP" .secondary (some .retryDhcp) ]
    else
      [ .button "< Back" .plain (some .closeWifiPicker)
      , .button "Scan Wi-Fi" .primary (some .scanWifi) ]
  let netRows : List (Html Msg) :=
    if !m.wifiIp.isEmpty then
      [ .labeled "Status" m.wifiStatusMsg
      , .labeled "Network" m.wifiCurSsid
      , .labeled "IP" m.wifiIp ]
    else
      [ .labeled "Status" m.wifiStatusMsg ]
  let apRows : List (Html Msg) :=
    if m.wifiAps.isEmpty then
      [ .labeled "Networks" "Tap Scan Wi-Fi to search" ]
    else
      m.wifiAps.mapIdx fun i ap =>
        .button (wifiApLabel i ap) .secondary (some (.pickWifiAp i))
  .screen "Wi-Fi" none
    [ .list
      [ .section "Wi-Fi Networks" "Auto-boots BCM4383 on first scan"
          ([ .row topBtns ] ++ netRows)
      , .section "Available Networks" "Tap a network to enter password or join"
          apRows ] ]
    (largeTitle := false) (depth := 1)

private def wifiPasswordView (m : Model) : Html Msg :=
  let pwDisp :=
    if m.wifiPwDraft.isEmpty then "Tap keys below"
    else
      let vis :=
        if m.wifiShowPw then m.wifiPwDraft
        else String.ofList (List.replicate m.wifiPwDraft.length '*')
      vis ++ "_"
  let canJoin := !m.wifiPwDraft.isEmpty || !m.wifiSelSecure
  .screen "Join Wi-Fi" none
    [ .list
      [ .section "Credentials" "Password is zeroized immediately after join"
          [ .labeled "Network" m.wifiSelSsid
          , .labeled "Password" pwDisp
          , .row
              [ .button "< Back" .plain (some .closeWifiPassword)
              , .button (if m.wifiShowPw then "Hide" else "Show") .secondary (some .toggleShowWifiPw)
              , .button "Connect" .primary (if canJoin then some .joinWifi else none) ] ]
      , .section "Keyboard" "Aa/aa: case | SYM/abc: symbols | <=: del"
          (qwertyRows m.kbdMode "JOIN" Msg.kbdChar Msg.kbdSpace Msg.kbdClear Msg.kbdBackspace Msg.kbdSetMode .joinWifi) ] ]
    (largeTitle := false) (depth := 2)

private def settingsView (m : Model) : Html Msg :=
  if m.liveHw && m.wifiSubView == .picker then
    wifiPickerView m
  else if m.liveHw && m.wifiSubView == .password then
    wifiPasswordView m
  else
    let shieldTone := if m.lockdown then Tone.positive else Tone.standard
    let radioRows : List (Html Msg) :=
      if m.airplane then
        [ .toggle "Airplane Mode" m.airplane Msg.setAirplane
        , .labeled "Wi-Fi Radio" "Disabled (Airplane)"
        , .labeled "Cellular Radio" "Disabled (Airplane)" ]
      else if m.liveHw then
        let stText := if m.wifiConnected then "Connected" else if m.wifi then "Searching" else "Off"
        let connRows :=
          if !m.wifiIp.isEmpty then
            [ .labeled "Wi-Fi Network" m.wifiCurSsid
            , .labeled "Wi-Fi IP" m.wifiIp ]
          else []
        [ .toggle "Airplane Mode" m.airplane Msg.setAirplane
        , .toggle "Wi-Fi" m.wifi Msg.setWifi
        , .labeled "Wi-Fi Status" stText ] ++
        connRows ++
        [ .button "Wi-Fi Networks >" .primary (some .openWifiPicker)
        , .toggle "Cellular" m.cellular Msg.setCellular ]
      else
        [ .toggle "Airplane Mode" m.airplane Msg.setAirplane
        , .toggle "Wi-Fi" m.wifi Msg.setWifi
        , .picker "Wi-Fi Profile" wifiProfiles m.wifiProfileIdx Msg.selectWifi
        , .toggle "Cellular" m.cellular Msg.setCellular ]
    let sysRows : List (Html Msg) :=
      if m.liveHw then
        let sipText := if m.sipRegistered then "SIP REG OK" else if m.wifiConnected then "Standby" else "Offline"
        let aocText := if m.aocReady then "Ready" else "Muted / Init"
        let batText := if m.batteryPct <= 100 then s!"{m.batteryPct}%" else "--"
        [ .labeled "MODEM" m.s2Modem
        , .labeled "WIFI" m.s2Wifi
        , .labeled "CAM" m.s2Cam
        , .labeled "USB" m.s2Usb
        , .labeled "DISP" m.s2Disp
        , .labeled "SIP Trunk" sipText
        , .labeled "AoC Audio" aocText
        , .labeled "Battery" batText
        , .divider
        , .row
            [ .button "Boot 5G Modem" .primary (if m.airplane then none else some .bootModem)
            , .spacer
            , .button "Lock Modem" .plain (some .lockModem) ]
        , .labeled "Network" m.networkStatus
        , .button "Fetch Web" .secondary (some .fetchWeb) ]
      else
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
        , .button "Fetch Web" .secondary (some .fetchWeb) ]
    .screen "Settings" none
      [ .list
        [ .section "Security" "Hardware-enforced Silo Shield controls"
            [ Html.tone shieldTone (.text (shieldStatus m) .title3)
            , .toggle "Lockdown (Shield)" m.lockdown Msg.setLockdown ]
        , .section "Radios" "Airplane Mode disables radio toggles while preserving preferences"
            radioRows
        , .section "Radio & S2MPU" "Live Stage-2 peripheral isolation status"
            sysRows ] ]

private def dialerView (m : Model) : Html Msg :=
  let digitBtn (d : String) : Html Msg :=
    .button d .secondary (some (.dialDigit d))
  let infoRows : List (Html Msg) :=
    if m.liveHw then
      [ .picker "Call Route" callRoutes (if m.callRoute == .wifiSip then 0 else 1) Msg.setCallRoute
      , .labeled "Dialed" (if m.dialed.isEmpty then "-" else m.dialed)
      , .labeled "Length" (formatLength m.dialed.length)
      , .labeled "SIP Status" (if m.sipRegistered then "SIP REG OK" else "Standby") ]
    else
      [ .picker "Call Route" callRoutes (if m.callRoute == .wifiSip then 0 else 1) Msg.setCallRoute
      , .labeled "Dialed" (if m.dialed.isEmpty then "—" else m.dialed)
      , .labeled "Length" (formatLength m.dialed.length)
      , .labeled "Last Event" m.dtmfLog ]
  let dialerFooter :=
    if m.liveHw && m.aocReady then "AoC PCMU 8K voice channel ready"
    else "Hardware-isolated voice channel"
  let baseSections :=
    [ .section "Dialer" dialerFooter infoRows
    , .section "Keypad" ""
        [ .row [ digitBtn "1", digitBtn "2", digitBtn "3" ]
        , .row [ digitBtn "4", digitBtn "5", digitBtn "6" ]
        , .row [ digitBtn "7", digitBtn "8", digitBtn "9" ]
        , .row
            [ .button "DEL" .plain (if m.dialed.isEmpty then none else some .dialDelete)
            , digitBtn "0"
            , .button "CALL" .primary (if m.dialed.isEmpty then none else some .startCall) ] ] ]
  let sections :=
    if m.liveHw then baseSections
    else
      baseSections ++
      [ .section "Incoming" "Simulate inbound SIP INVITE for verification"
          [ .button "Incoming Demo" .secondary (some (.simulateIncoming "5558675309")) ] ]
  .screen "Phone" none [ .list sections ]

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
          ([ .row
              [ .button (if m.muted then "Muted" else "Mute")
                  (if m.muted then .primary else .secondary) (some .toggleMute)
              , .button (if m.speaker then "Speaker: CS35L41" else "Speaker")
                  (if m.speaker then .primary else .secondary) (some .toggleSpeaker) ] ] ++
           (if m.liveHw then
              [ .row
                  [ .button "DTMF 1" .secondary (some (.sendDtmf "1"))
                  , .button "DTMF 5" .secondary (some (.sendDtmf "5"))
                  , .button "DTMF #" .secondary (some (.sendDtmf "#")) ] ]
            else
              [ .row
                  [ .button "DTMF 5" .secondary (some (.sendDtmf "5"))
                  , .button "Connect / +1s" .secondary (some .tickCall) ] ]) ++
           [ .divider
           , .button "End Call" .destructive (some .endCall) ]) ] ]

private def phoneView (m : Model) : Html Msg :=
  match m.callState with
  | .incoming => incomingCallView m
  | .dialing | .ringing | .inCall => inCallView m
  | _ => dialerView m

private def beeperInboxView (m : Model) : Html Msg :=
  let rows :=
    if m.threads.isEmpty then
      [ .labeled "Messages" "Tap Sync Beeper to load chats" ]
    else
      m.threads.map fun t =>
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
  let sections :=
    if m.liveHw then
      [ .section "Sync" "Live Beeper Direct / Proxy sync over EL2 Wi-Fi"
          [ .row
              [ .text m.beeperSyncStatus .subheadline
              , .spacer
              , .button "Sync Beeper" .primary (some .syncBeeper) ]
          , .labeled "Unread" s!"{m.beeperUnreadTotal}"
          , .labeled "Network" m.networkStatus ]
      , .section "Inbox" "Encrypted messaging threads" rows ]
    else
      [ .section "Inbox" "Encrypted messaging threads" rows ]
  .screen "Beeper" none [ .list sections ]

private def beeperThreadView (m : Model) (t : Thread) : Html Msg :=
  let bubbles := t.messages.map fun msg =>
    if msg.outgoing then
      .row [ .spacer, Html.badge (.text msg.body .body) ]
    else
      .row [ .text msg.body .body, .spacer ]
  let navRow :=
    if m.liveHw then
      .row
        [ .button "< Back" .plain (some .closeThread)
        , .spacer
        , .button "Sync" .secondary (some (.openThread t.id)) ]
    else
      .row [ .button "< Back" .plain (some .closeThread), .spacer, .text "Encrypted thread" .caption ]
  let replySection :=
    if m.liveHw then
      let draftDisp := if m.replyDraft.isEmpty then "Tap Type Reply..." else m.replyDraft ++ "_"
      let canSend := !m.replyDraft.trimAscii.isEmpty
      .section "Reply" ""
        [ .labeled "Draft" draftDisp
        , .row
            [ .button (if m.beeperKbdOpen then "Hide Keyboard" else "Type Reply") .secondary (some .toggleBeeperKbd)
            , .spacer
            , .button "Send" .primary (if canSend then some .sendReply else none) ] ]
    else
      .section "Reply" ""
        [ .input .plain "Reply" "Reply..." m.replyDraft Msg.replyDraft (some .sendReply)
        , .button "Send" .primary (if m.replyDraft.trimAscii.isEmpty then none else some .sendReply) ]
  let kbdSection :=
    if m.liveHw && m.beeperKbdOpen then
      [ .section "Keyboard" "Aa/aa: case | SYM/abc: symbols | <=: del"
          (qwertyRows m.kbdMode "SEND" Msg.beeperKbdChar Msg.beeperKbdSpace Msg.beeperKbdClear Msg.beeperKbdBackspace Msg.kbdSetMode .sendReply) ]
    else []
  .screen t.name none
    [ .list
      ([ .section "" "" [ navRow ]
       , .section "Messages" s!"{t.messages.length} message(s)" bubbles
       , replySection ] ++ kbdSection) ]
    (largeTitle := false) (depth := 1)

private def beeperView (m : Model) : Html Msg :=
  match m.activeThread? with
  | none => beeperInboxView m
  | some tid =>
    match m.threads.find? (·.id == tid) with
    | some t => beeperThreadView m t
    | none => beeperInboxView m

private def vaultView (m : Model) : Html Msg :=
  if m.liveHw then
    let shieldText := if m.lockdown then "Lockdown OK" else "Standard"
    let aocText := if m.aocReady then "Ready" else "Muted / Init"
    let batText := if m.batteryPct <= 100 then s!"{m.batteryPct}%" else "--"
    let camSection :=
      if m.hasCamera then
        [ .section "Device Apps" "Launch Rear UW Camera view"
            [ .button "Open Live Camera" .secondary (some .openCamera) ] ]
      else []
    .screen "Vault" none
      [ .list
        ([ .section "Hardware Vault" "Hardware-enforced Stage-2 isolation summary"
            [ .labeled "Shield" shieldText
            , .labeled "EL1 Cage" "32 MiB (Disjoint)"
            , .labeled "AoC Audio" aocText
            , .labeled "Battery" batText
            , .labeled "MODEM" m.s2Modem
            , .labeled "WIFI" m.s2Wifi
            , .labeled "CAM" m.s2Cam
            , .labeled "USB" m.s2Usb ] ] ++
         camSection ++
         [ .section "Session" "Zero active session and return to BFU Lock"
            [ .button "Lock Device" .destructive (some .lockDevice) ] ]) ]
  else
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

end SiloPhone
