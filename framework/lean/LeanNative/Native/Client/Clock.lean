import LeanNative.Native.Client

/-! # Monotonic & wall clocks and time zone (`clock.now`, `clock.timezone`)

`clock.now` reads the monotonic clock (`monoMs`) plus optional wall-clock time (`wallMs`, `wallSource`)
and local UTC offset (`tzOffsetMin`). `clock.timezone` queries a time zone (compatible with the
existing `"timezone"` capability). -/

namespace LeanNative.Native.Client.Clock
open Lean LeanNative.Native.Client

/-- Source of the host's wall clock reading. -/
inductive WallSource where
  | rtc
  | http
  | nitz
  | none
  deriving Repr, BEq, Inhabited, DecidableEq

def WallSource.name : WallSource → String
  | .rtc => "rtc"
  | .http => "http"
  | .nitz => "nitz"
  | .none => "none"

def WallSource.ofName? : String → Option WallSource
  | "rtc" => some .rtc
  | "http" => some .http
  | "nitz" => some .nitz
  | "none" => some .none
  | _ => Option.none

/-- Monotonic and optional wall clock snapshot returned by `clock.now`. -/
structure Now where
  monoMs : Nat
  wallMs : Option Int := Option.none
  wallSource : WallSource := .none
  tzOffsetMin : Option Int := Option.none
  deriving Repr, BEq, Inhabited

/-- Time zone identifier and UTC offset returned by `clock.timezone` / `timezone`. -/
structure Timezone where
  id : String
  /-- Seconds east of UTC (matches the existing `"timezone"` capability). -/
  offset : Int
  deriving Repr, BEq, Inhabited

private def errorKind (name : String) (kindField : Option String) : Kind :=
  match kindField with
  | some "unsupported" => .unsupported
  | some "denied" => .denied
  | some "cancelled" => .cancelled
  | some "malformed" => .malformed
  | some "failed" => .failed
  | _ => if name == "unsupported" then .unsupported else .failed

private def checkErrors (j : Json) : Result Unit := do
  if let some name ← optString j "error" then
    let kindField ← optString j "kind"
    let code ← optInt j "code"
    let domain ← optString j "domain"
    let detail := (← optString j "detail").getD ""
    throw { kind := errorKind name kindField, name, code, domain, detail }

/-- Read the host's monotonic and wall clocks. -/
def now : Request Now :=
  { capability := "clock.now"
    args := Json.mkObj []
    decode := fun j => do
      checkErrors j
      let monoMs ← reqNat j "monoMs"
      let wallMs ← optInt j "wallMs"
      let wallSourceStr ← reqString j "wallSource"
      let some wallSource := WallSource.ofName? wallSourceStr
        | throw (malformed s!"unknown `wallSource` `{wallSourceStr}`")
      let tzOffsetMin ← optInt j "tzOffsetMin"
      pure { monoMs, wallMs, wallSource, tzOffsetMin } }

private def decodeTimezone (j : Json) : Result Timezone := do
  checkErrors j
  pure { id := ← reqString j "id", offset := ← reqInt j "offset" }

/-- Query the local time zone or a named IANA `zone`, optionally at Unix timestamp `atSeconds`. -/
def timezone (atSeconds : Option Int := Option.none) (zone : Option String := Option.none) : Request Timezone :=
  { capability := "clock.timezone"
    args := obj [("at", atSeconds.map toJson), ("zone", zone.map Json.str)]
    decode := decodeTimezone }

/-- Wrapper targeting the legacy `"timezone"` capability name with the same typed response. -/
def legacyTimezone (atSeconds : Option Int := Option.none) (zone : Option String := Option.none) : Request Timezone :=
  { capability := "timezone"
    args := obj [("at", atSeconds.map toJson), ("zone", zone.map Json.str)]
    decode := decodeTimezone }

end LeanNative.Native.Client.Clock
