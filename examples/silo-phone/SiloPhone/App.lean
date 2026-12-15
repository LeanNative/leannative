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

/-- Full portable application state. -/
structure Model where
  locked : Bool := true
  pin : String := ""
  pinError : String := ""
  /-- Default tab after unlock is `3` ("Settings"). -/
  selectedTab : Nat := 3
  airplane : Bool := false
  wifi : Bool := true
  cellular : Bool := true
  lockdown : Bool := false
  modemBooted : Bool := false
  networkStatus : String := "Idle"
  dialed : String := ""
  inCall : Bool := false
  muted : Bool := false
  speaker : Bool := false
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
  | setCellular (on : Bool)
  | setLockdown (on : Bool)
  | bootModem
  | lockModem
  | fetchWeb
  | dialDigit (d : String)
  | dialDelete
  | startCall
  | toggleMute
  | toggleSpeaker
  | endCall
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
  | .dialDigit d, m =>
    if m.dialed.length >= maxDialLength then m
    else { m with dialed := m.dialed ++ d }
  | .dialDelete, m =>
    if m.dialed.isEmpty then m
    else { m with dialed := (m.dialed.dropEnd 1).toString }
  | .startCall, m =>
    if m.dialed.isEmpty then m
    else { m with inCall := true, muted := false, speaker := false }
  | .toggleMute, m =>
    { m with muted := !m.muted }
  | .toggleSpeaker, m =>
    { m with speaker := !m.speaker }
  | .endCall, m =>
    { m with inCall := false, muted := false, speaker := false }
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
    { m with locked := true, pin := "", pinError := "", activeThread? := none, inCall := false, muted := false, speaker := false }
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
          [ .labeled "Dialed" (if m.dialed.isEmpty then "—" else m.dialed)
          , .labeled "Length" (formatLength m.dialed.length) ]
      , .section "Keypad" ""
          [ .row [ digitBtn "1", digitBtn "2", digitBtn "3" ]
          , .row [ digitBtn "4", digitBtn "5", digitBtn "6" ]
          , .row [ digitBtn "7", digitBtn "8", digitBtn "9" ]
          , .row
              [ .button "DEL" .plain (if m.dialed.isEmpty then none else some .dialDelete)
              , digitBtn "0"
              , .button "CALL" .primary (if m.dialed.isEmpty then none else some .startCall) ] ] ] ]

private def inCallView (m : Model) : Html Msg :=
  .screen "Active Call" none
    [ .list
      [ .section "Active Call" "Voice DMA caged inside EL2 audio domain"
          [ Html.centered (.text "Dialing [EL2 Secure]" .title)
          , Html.centered (Html.mono (.text m.dialed .largeTitle))
          , Html.centered (Html.tone .positive (.text "End-to-end hardware encrypted" .caption)) ]
      , .section "Audio" ""
          [ .row
              [ .button (if m.muted then "Muted" else "Mute")
                  (if m.muted then .primary else .secondary) (some .toggleMute)
              , .spacer
              , .button (if m.speaker then "Speaker: CS35L41" else "Speaker")
                  (if m.speaker then .primary else .secondary) (some .toggleSpeaker) ]
          , .divider
          , .button "End Call" .destructive (some .endCall) ] ] ]

private def phoneView (m : Model) : Html Msg :=
  if m.inCall then inCallView m else dialerView m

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

private def vaultView (_m : Model) : Html Msg :=
  .screen "Vault" none
    [ .list
      [ .section "Hardware Vault" "Compiled from SiloPhone.Manifest"
          [ .labeled "Status" "Unlocked"
          , .labeled "EL1 Blocks" s!"{siloPhoneUnikernel.el1ArenaOffsetBlocks}..{siloPhoneUnikernel.el1ArenaOffsetBlocks + siloPhoneUnikernel.el1BlockCount - 1} ({siloPhoneUnikernel.el1BlockCount * 2} MiB)"
          , .labeled "Shared Ring" s!"Block {siloPhoneUnikernel.sharedBlock} (RW/NX)"
          , .labeled "S2MPU Policy" (", ".intercalate siloPhoneSpec.uses) ]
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
