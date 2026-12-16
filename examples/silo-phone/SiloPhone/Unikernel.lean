import SiloPhone.App

/-! # SiloPhone.Unikernel: thin C ABI adapter for the LeanNative Unikernel Runtime

Keeps `SiloPhone/App.lean` 100% pure portable LeanNative (zero `@[export]` or
EL1/Silo coupling), while exporting the `ln_uk_*` entrypoints consumed by
`framework/native/unikernel`. -/

namespace SiloPhone.Unikernel
open LeanNative

private def callStateFromU32 : UInt32 → CallState
  | 1 => .dialing
  | 2 => .ringing
  | 3 => .inCall
  | 4 => .ended
  | 5 => .incoming
  | _ => .idle

private def threadIdx? (threads : List Thread) (tid : String) : Option Nat :=
  let rec go : List Thread → Nat → Option Nat
    | [], _ => none
    | t :: ts, i => if t.id == tid then some i else go ts (i + 1)
  go threads 0

@[export ln_uk_init_model]
def initModel (live : Bool) : Model :=
  if live then { locked := false, liveHw := true } else {}

@[export ln_uk_view_wire]
def viewWire (m : Model) : Html Msg × Wire :=
  let v := view m
  (v, v.toWire)

@[export ln_uk_dispatch]
def dispatch (v : Html Msg) (path : List Nat) (ev : Event) : Option Msg :=
  v.dispatch path ev

@[export ln_uk_update]
def applyUpdate (msg : Msg) (m : Model) : Model :=
  update msg m

@[export ln_uk_msg_action]
def msgAction (msg : Msg) (m : Model) : UInt32 × UInt32 :=
  match msg with
  | .setLockdown _ => (1, 0)
  | .setAirplane _ => (2, 0)
  | .setWifi _ => (3, 0)
  | .setCellular _ => (4, 0)
  | .bootModem => (5, 0)
  | .lockModem => (6, 0)
  | .fetchWeb => (7, 0)
  | .dialDigit d =>
    let dig := match d with
      | "1" => 1 | "2" => 2 | "3" => 3 | "4" => 4 | "5" => 5
      | "6" => 6 | "7" => 7 | "8" => 8 | "9" => 9 | _ => 0
    (8, dig)
  | .dialDelete => (9, 0)
  | .startCall => if m.dialed.isEmpty then (0, 0) else (10, 0)
  | .openCamera => (11, 2)
  | .lockDevice => (12, 0)
  | .openWifiPicker => if m.wifiAps.isEmpty then (13, 0) else (0, 0)
  | .scanWifi => (13, 0)
  | .pickWifiAp idx =>
    match m.wifiAps[idx]? with
    | some ap => if ap.secure then (0, 0) else (14, 0)
    | none => (0, 0)
  | .joinWifi => if !m.wifiPwDraft.isEmpty || !m.wifiSelSecure then (14, 0) else (0, 0)
  | .retryDhcp => (15, 0)
  | .syncBeeper => (16, 0)
  | .openThread tid =>
    match threadIdx? m.threads tid with
    | some idx => (17, UInt32.ofNat idx)
    | none => (0, 0)
  | .sendReply =>
    let trimmed := m.replyDraft.trimAscii.toString
    if trimmed.isEmpty then (0, 0)
    else
      match m.activeThread? >>= threadIdx? m.threads with
      | some idx => (18, UInt32.ofNat idx)
      | none => (0, 0)
  | .answerCall => (19, 0)
  | .declineCall => (20, 0)
  | .endCall => (21, 0)
  | .toggleMute => (22, 0)
  | .toggleSpeaker => (23, 0)
  | .sendDtmf d =>
    let code := if d.isEmpty then 0x35 else d.front.toNat
    (24, UInt32.ofNat code)
  | .setCallRoute idx => (25, UInt32.ofNat (idx % 2))
  | _ => (0, 0)

@[export ln_uk_model_nav_key]
def modelNavKey (m : Model) : UInt32 :=
  let sub := match m.wifiSubView with | .home => 0 | .picker => 1 | .password => 2
  let th := if m.activeThread?.isSome then 1 else 0
  let kbd := if m.beeperKbdOpen then 1 else 0
  let rt := match m.callRoute with | .wifiSip => 0 | .modemSit => 1
  UInt32.ofNat ((m.selectedTab % 8) + sub * 8 + th * 32 + kbd * 64 + rt * 128)

@[export ln_uk_wifi_creds]
def wifiCreds (m : Model) : String × String :=
  (m.wifiSelSsid, m.wifiPwDraft)

@[export ln_uk_beeper_reply]
def beeperReply (m : Model) : UInt32 × String :=
  let idx := match m.activeThread? >>= threadIdx? m.threads with
    | some i => UInt32.ofNat i
    | none => 0
  (idx, m.replyDraft.trimAscii.toString)

@[export ln_uk_apply_hw]
def applyHw (m : Model) (flags : UInt64) (cstU32 : UInt32)
    (dialed incomingCaller s2m s2w s2c s2u s2d netStatus : String)
    (elapsed rtp audioVu : UInt32) (hasCamera : Bool) : Model :=
  let bit (k : Nat) : Bool := ((flags >>> k.toUInt64) &&& 1) != 0
  let bat := ((flags >>> 24) &&& 0xFF).toNat
  update (.host (.hwSnapshot
    (bit 0) (bit 1) (bit 2) (bit 3) (bit 4) (bit 5) (bit 6) (bit 7)
    bat s2m s2w s2c s2u s2d netStatus
    dialed (callStateFromU32 cstU32) incomingCaller
    elapsed.toNat rtp.toNat audioVu.toNat (bit 16) (bit 17) hasCamera)) m

@[export ln_uk_mk_wifi_ap]
def mkWifiAp (ssid : String) (rssiNeg : Bool) (rssiAbs channel : UInt32) (secure : Bool) : WifiAp :=
  let rssi : Int := if rssiNeg then -Int.ofNat rssiAbs.toNat else Int.ofNat rssiAbs.toNat
  { ssid, rssi, channel := channel.toNat, secure }

@[export ln_uk_apply_wifi]
def applyWifi (m : Model) (curSsid ip statusMsg : String) (aps : List WifiAp) : Model :=
  update (.host (.wifiSnapshot curSsid ip statusMsg aps)) m

@[export ln_uk_mk_msg]
def mkMsg (sender body : String) (outgoing : Bool) : Message :=
  { sender, body, outgoing }

@[export ln_uk_mk_thread]
def mkThread (id name : String) (unread : UInt32) (messages : List Message) : Thread :=
  { id, name, unread := unread.toNat, messages }

@[export ln_uk_apply_beeper]
def applyBeeper (m : Model) (syncStatus : String) (unreadTotal : UInt32) (threads : List Thread) : Model :=
  update (.host (.beeperSnapshot syncStatus unreadTotal.toNat threads)) m

end SiloPhone.Unikernel
