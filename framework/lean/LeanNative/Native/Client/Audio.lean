import LeanNative.Native.Client

/-! # Audio stream control & shared-memory ring handle (`audio.open/setRoute/setGain/close`)

Control-plane capability client for PCM audio streams backed by the Stage-2 SPSC ring
(`ln_cap_abi.h`). Audio samples travel through the lock-free shared-memory PCM ring; only
lifecycle, routing, and gain controls cross the JSON capability channel. -/

namespace LeanNative.Native.Client.Audio
open Lean LeanNative.Native.Client

/-- Audio stream direction. -/
inductive Direction where
  | playback
  | capture
  | duplex
  deriving Repr, BEq, Inhabited, DecidableEq

def Direction.name : Direction → String
  | .playback => "playback"
  | .capture => "capture"
  | .duplex => "duplex"

/-- Audio output/input routing target. -/
inductive Route where
  | earpiece
  | speaker
  | wiredHeadset
  | bluetooth
  | auto
  deriving Repr, BEq, Inhabited, DecidableEq

def Route.name : Route → String
  | .earpiece => "earpiece"
  | .speaker => "speaker"
  | .wiredHeadset => "wiredHeadset"
  | .bluetooth => "bluetooth"
  | .auto => "auto"

/-- Opaque stream handle and Stage-2 SPSC PCM ring geometry returned by `audio.open`. -/
structure AudioHandle where
  handle : Nat
  ringOff : Nat
  slotBytes : Nat
  slots : Nat
  deriving Repr, BEq, Inhabited

private def errorKind (name : String) (kindField : Option String) : Kind :=
  match kindField with
  | some "unsupported" => .unsupported
  | some "denied" => .denied
  | some "cancelled" => .cancelled
  | some "malformed" => .malformed
  | some "failed" => .failed
  | _ =>
    if name == "unsupported" then .unsupported
    else if name == "unauthorized" || name == "denied" then .denied
    else if name == "cancelled" then .cancelled
    else .failed

private def checkErrors (j : Json) : Result Unit := do
  let err? ← optString j "error"
  let ok? ← optBool j "ok"
  if let some name := err? then
    let kindField ← optString j "kind"
    let code ← optInt j "code"
    let domain ← optString j "domain"
    let detail := (← optString j "detail").getD ""
    throw { kind := errorKind name kindField, name, code, domain, detail }
  if ok? == some false then
    throw (malformed "`ok` false without `error`")

private def decodeOk (j : Json) : Result Unit := do
  checkErrors j
  unless ← reqBool j "ok" do
    throw (malformed "`ok` false without `error`")

/-- Open an audio stream and return its opaque handle and SPSC PCM ring geometry. -/
def openStream (direction : Direction) (sampleRate : Nat := 8000) (channels : Nat := 1)
    (frameSamples : Nat := 160) : Request AudioHandle :=
  { capability := "audio.open"
    args := Json.mkObj [("direction", Json.str direction.name),
                        ("sampleRate", toJson sampleRate),
                        ("channels", toJson channels),
                        ("frameSamples", toJson frameSamples)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      pure { handle := ← reqNat j "handle"
             ringOff := ← reqNat j "ringOff"
             slotBytes := ← reqNat j "slotBytes"
             slots := ← reqNat j "slots" } }

/-- Alias for `openStream`. -/
abbrev «open» := openStream

/-- Set the audio route (`earpiece`, `speaker`, `wiredHeadset`, `bluetooth`, `auto`) for `handle`. -/
def setRoute (handle : Nat) (route : Route) : Request Unit :=
  { capability := "audio.setRoute"
    args := Json.mkObj [("handle", toJson handle), ("route", Json.str route.name)]
    decode := decodeOk }

/-- Set the stream gain in Q8 fixed-point (`gainQ8`, where `256` = unity 1.0x) for `handle`. -/
def setGain (handle : Nat) (gainQ8 : Int) : Request Unit :=
  { capability := "audio.setGain"
    args := Json.mkObj [("handle", toJson handle), ("gainQ8", toJson gainQ8)]
    decode := decodeOk }

/-- Close an open audio stream. -/
def close (handle : Nat) : Request Unit :=
  { capability := "audio.close"
    args := Json.mkObj [("handle", toJson handle)]
    decode := decodeOk }

end LeanNative.Native.Client.Audio
