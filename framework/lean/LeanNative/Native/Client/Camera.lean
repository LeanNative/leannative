import LeanNative.Native.Client

/-! # Camera stream control & ping-pong frame contract (`camera.list/open/acquireFrame/releaseFrame/captureStill/close`)

Control-plane capability client for camera sensors backed by the Stage-2 ping-pong metadata
block (`ln_cap_abi.h`). -/

namespace LeanNative.Native.Client.Camera
open Lean LeanNative.Native.Client

/-- Description of a camera sensor returned by `camera.list`. -/
structure Sensor where
  sensorId : Nat
  name : String
  width : Nat
  height : Nat
  format : String
  facing : Option String := none
  deriving Repr, BEq, Inhabited

/-- Opaque stream handle and Stage-2 ping-pong buffer geometry returned by `camera.open`. -/
structure CameraHandle where
  handle : Nat
  buf0Off : Nat
  buf1Off : Nat
  stride : Nat
  bytesPerFrame : Nat
  deriving Repr, BEq, Inhabited

/-- Acquired ping-pong frame slot metadata returned by `camera.acquireFrame`. -/
structure Frame where
  bufIdx : Nat
  seq : Nat
  tsMs : Nat
  deriving Repr, BEq, Inhabited

/-- Still image capture returned by `camera.captureStill`. -/
structure StillCapture where
  width : Nat
  height : Nat
  format : String
  bytes : ByteArray
  deriving Inhabited

instance : BEq StillCapture where
  beq a b := a.width == b.width && a.height == b.height && a.format == b.format && a.bytes == b.bytes

instance : Repr StillCapture where
  reprPrec s _ := s!"\{ width := {s.width}, height := {s.height}, format := {repr s.format}, bytes := {s.bytes.size} bytes }"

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

/-- List available camera sensors. -/
def list : Request (Array Sensor) :=
  { capability := "camera.list"
    args := Json.mkObj []
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      let sensors ← match j.getObjVal? "sensors" with
        | .ok (.arr ss) => pure ss
        | _ => throw (malformed "no `sensors`")
      sensors.mapM fun s => do
        pure { sensorId := ← reqNat s "sensorId"
               name := ← reqString s "name"
               width := ← reqNat s "width"
               height := ← reqNat s "height"
               format := ← reqString s "format"
               facing := ← optString s "facing" } }

/-- Open a camera stream on `sensorId` and return its ping-pong buffer handle. -/
def openStream (sensorId width height : Nat) (format : String := "raw10") : Request CameraHandle :=
  { capability := "camera.open"
    args := Json.mkObj [("sensorId", toJson sensorId),
                        ("width", toJson width),
                        ("height", toJson height),
                        ("format", Json.str format)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      pure { handle := ← reqNat j "handle"
             buf0Off := ← reqNat j "buf0Off"
             buf1Off := ← reqNat j "buf1Off"
             stride := ← reqNat j "stride"
             bytesPerFrame := ← reqNat j "bytesPerFrame" } }

/-- Alias for `openStream`. -/
abbrev «open» := openStream

/-- Acquire the latest ready ping-pong frame buffer for `handle`. -/
def acquireFrame (handle : Nat) : Request Frame :=
  { capability := "camera.acquireFrame"
    args := Json.mkObj [("handle", toJson handle)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      let bufIdx ← reqNat j "bufIdx"
      unless bufIdx == 0 || bufIdx == 1 do
        throw (malformed s!"`bufIdx` must be 0 or 1 (got {bufIdx})")
      pure { bufIdx, seq := ← reqNat j "seq", tsMs := ← reqNat j "tsMs" } }

/-- Release a previously acquired ping-pong frame buffer (`bufIdx` 0 or 1). -/
def releaseFrame (handle bufIdx : Nat) : Request Unit :=
  { capability := "camera.releaseFrame"
    args := Json.mkObj [("handle", toJson handle), ("bufIdx", toJson bufIdx)]
    decode := decodeOk }

/-- Capture a single still image from `sensorId`. -/
def captureStill (sensorId width height : Nat) (format : String := "raw10") : Request StillCapture :=
  { capability := "camera.captureStill"
    args := Json.mkObj [("sensorId", toJson sensorId),
                        ("width", toJson width),
                        ("height", toJson height),
                        ("format", Json.str format)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      pure { width := ← reqNat j "width"
             height := ← reqNat j "height"
             format := ← reqString j "format"
             bytes := ← reqHex j "hex" } }

/-- Close an open camera stream. -/
def close (handle : Nat) : Request Unit :=
  { capability := "camera.close"
    args := Json.mkObj [("handle", toJson handle)]
    decode := decodeOk }

end LeanNative.Native.Client.Camera
