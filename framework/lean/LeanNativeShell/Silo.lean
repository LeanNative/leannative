import LeanNativeShell.Manifest

/-! # LeanNativeShell.Silo: Silo EL1/EL2 capability mask & `SILO_MANIFEST` TLV descriptor

Maps `Manifest.uses` (and optional `fb.flip`) to canonical 64-bit capability mask bits matching
`framework/native/unikernel/ln_cap_abi.h`, and emits the binary/C-array `SILO_MANIFEST` TLV
descriptor (`magic = "SLMN0001"`, `version = 1`, `capMask64`, `appId`, declared `uses` flags). -/

namespace LeanNativeShell.Silo

/-- Canonical 64-bit capability bit assignments matching `LN_SILO_CAP_BIT_*` in `ln_cap_abi.h`. -/
def capBit? : String → Option Nat
  | "auth"                => some 0
  | "auth.end"            => some 0
  | "webauth"             => some 1
  | "keychain"            => some 2
  | "key"                 => some 3
  | "http.get"            => some 4
  | "http.request"        => some 5
  | "ble"                 => some 6
  | "random"              => some 7
  | "clock"               => some 8
  | "timezone"            => some 9
  | "audio"               => some 10
  | "camera"              => some 11
  | "fb.flip"             => some 12
  | "device"              => some 13
  | "conditions"          => some 14
  | "appearance"          => some 15
  | "build"               => some 16
  | "clipboard"           => some 17
  | "document"            => some 18
  | "mac"                 => some 19
  | "pick"                => some 20
  | "calendar"            => some 21
  | "documents"           => some 22
  | "paths"               => some 23
  | "exclude-from-backup" => some 24
  | "app"                 => some 25
  | "open"                => some 26
  | "bgtask"              => some 27
  | "cloudkit"            => some 28
  | "push"                => some 29
  | _                     => none

/-- Resolve the canonical bit index for a concrete capability name (exact name first, then family). -/
def bitOfCapability? (capName : String) : Option Nat :=
  capBit? capName <|> capBit? (LeanNativeShell.family capName)

/-- Every capability in `LeanNativeShell.capabilities` maps to a canonical bit in `0..63`. -/
def unmappedCapabilities : List String :=
  LeanNativeShell.capabilities.filterMap fun c =>
    match bitOfCapability? c.name with
    | some b => if b < 64 then none else some c.name
    | none => some c.name

#guard unmappedCapabilities == []

/-- Compute the canonical 64-bit capability mask for `uses` (matching `Manifest.covers`, plus `fb.flip`). -/
def capMask64 (uses : List String) (fbFlip : Bool := false) : UInt64 := Id.run do
  let mut mask : UInt64 := if fbFlip then (1 : UInt64) <<< 12 else 0
  for c in LeanNativeShell.capabilities do
    if uses.any (LeanNativeShell.covers · c.name) then
      if let some b := bitOfCapability? c.name then
        mask := mask ||| ((1 : UInt64) <<< b.toUInt64)
  if uses.contains "fb.flip" then
    mask := mask ||| ((1 : UInt64) <<< 12)
  return mask

def manifestFlagWX : UInt32 := (1 : UInt32) <<< 30
def manifestFlagNEON : UInt32 := (1 : UInt32) <<< 31

/-- Compute the 32-bit `uses_flags` summary bitmask from declared `uses` entries and segment flags. -/
def usesFamilyFlags (uses : List String) (fbFlip : Bool := false)
    (wx : Bool := false) (neon : Bool := false) : UInt32 :=
  let base := (capMask64 uses fbFlip).toUInt32
  let base := if wx then base ||| manifestFlagWX else base
  if neon then base ||| manifestFlagNEON else base

def magicBytes : ByteArray := "SLMN0001".toUTF8
def manifestVersion : UInt32 := 1
def tlvTypeAppId : UInt16 := 0x0001
def tlvTypeUsesFamily : UInt16 := 0x0002

private def pushU16LE (b : ByteArray) (v : UInt16) : ByteArray :=
  (b.push (v &&& 0xFF).toUInt8).push ((v >>> 8) &&& 0xFF).toUInt8

private def pushU32LE (b : ByteArray) (v : UInt32) : ByteArray :=
  (((b.push (v &&& 0xFF).toUInt8).push ((v >>> 8) &&& 0xFF).toUInt8).push
    ((v >>> 16) &&& 0xFF).toUInt8).push ((v >>> 24) &&& 0xFF).toUInt8

private def pushU64LE (b : ByteArray) (v : UInt64) : ByteArray :=
  Id.run do
    let mut out := b
    for i in [0:8] do
      out := out.push ((v >>> (i * 8).toUInt64) &&& 0xFF).toUInt8
    return out

private def pushTlv (b : ByteArray) (ty : UInt16) (payload : ByteArray) : ByteArray :=
  let hdr := pushU16LE (pushU16LE b ty) payload.size.toUInt16
  hdr ++ payload

/-- Decoded `SILO_MANIFEST` TLV descriptor for round-trip verification. -/
structure DecodedManifest where
  version : UInt32
  totalLen : UInt32
  capMask64 : UInt64
  usesFlags : UInt32
  appId : String
  uses : List String
  deriving Repr, BEq, Inhabited

def DecodedManifest.hasWX (d : DecodedManifest) : Bool :=
  (d.usesFlags &&& manifestFlagWX) != 0

def DecodedManifest.hasNEON (d : DecodedManifest) : Bool :=
  (d.usesFlags &&& manifestFlagNEON) != 0

/-- Emit the canonical `SILO_MANIFEST` TLV binary matching `struct silo_manifest_tlv` in `ln_cap_abi.h`. -/
def manifestBytes (m : Manifest) (fbFlip : Bool := false)
    (wx : Bool := false) (neon : Bool := false) : Except (List String) ByteArray := do
  let ps := m.problems
  unless ps.isEmpty do throw ps
  let appIdBytes := m.bundleId.toUTF8
  if appIdBytes.size > 0xFFFF then
    throw ["bundleId exceeds 65535 UTF-8 bytes"]
  let usesUnique := m.uses.eraseDups
  let mut tlvPayload := pushTlv ByteArray.empty tlvTypeAppId appIdBytes
  let mut tlvCount : Nat := 1
  for u in usesUnique do
    let uBytes := u.toUTF8
    if uBytes.size > 0xFFFF then
      throw [s!"uses entry `{u}` exceeds 65535 UTF-8 bytes"]
    tlvPayload := pushTlv tlvPayload tlvTypeUsesFamily uBytes
    tlvCount := tlvCount + 1
  let totalLen : UInt32 := (32 + tlvPayload.size).toUInt32
  let mask := capMask64 usesUnique fbFlip
  let flags := usesFamilyFlags usesUnique fbFlip wx neon
  let mut hdr := magicBytes
  hdr := pushU32LE hdr manifestVersion
  hdr := pushU32LE hdr totalLen
  hdr := pushU64LE hdr mask
  hdr := pushU32LE hdr flags
  hdr := pushU16LE hdr appIdBytes.size.toUInt16
  hdr := pushU16LE hdr tlvCount.toUInt16
  pure (hdr ++ tlvPayload)

private def readU16LE? (b : ByteArray) (off : Nat) : Option UInt16 :=
  if off + 2 <= b.size then
    some ((b.get! off).toUInt16 ||| ((b.get! (off + 1)).toUInt16 <<< 8))
  else none

private def readU32LE? (b : ByteArray) (off : Nat) : Option UInt32 :=
  if off + 4 <= b.size then
    some ((b.get! off).toUInt32 ||| ((b.get! (off + 1)).toUInt32 <<< 8) |||
          ((b.get! (off + 2)).toUInt32 <<< 16) ||| ((b.get! (off + 3)).toUInt32 <<< 24))
  else none

private def readU64LE? (b : ByteArray) (off : Nat) : Option UInt64 :=
  if off + 8 <= b.size then
    Id.run do
      let mut v : UInt64 := 0
      for i in [0:8] do
        v := v ||| ((b.get! (off + i)).toUInt64 <<< (i * 8).toUInt64)
      return some v
  else none

/-- Parse and validate a `SILO_MANIFEST` TLV binary descriptor. -/
def decodeManifest (b : ByteArray) : Except String DecodedManifest := do
  if b.size < 32 then throw "truncated SILO_MANIFEST header"
  if b.extract 0 8 != magicBytes then throw "bad SILO_MANIFEST magic"
  let version := (readU32LE? b 8).getD 0
  if version != manifestVersion then throw s!"unsupported SILO_MANIFEST version {version}"
  let totalLen := (readU32LE? b 12).getD 0
  if totalLen.toNat != b.size then throw s!"total_len {totalLen} != size {b.size}"
  let mask := (readU64LE? b 16).getD 0
  let flags := (readU32LE? b 24).getD 0
  let appIdLen := ((readU16LE? b 28).getD 0).toNat
  let tlvCount := ((readU16LE? b 30).getD 0).toNat
  let mut pos : Nat := 32
  let mut appId? : Option String := none
  let mut usesRev : List String := []
  for _ in [0:tlvCount] do
    let some ty := readU16LE? b pos | throw "truncated TLV header"
    let some len := readU16LE? b (pos + 2) | throw "truncated TLV header"
    pos := pos + 4
    let lenNat := len.toNat
    if pos + lenNat > b.size then throw "truncated TLV payload"
    let slice := b.extract pos (pos + lenNat)
    pos := pos + lenNat
    let some str := String.fromUTF8? slice | throw "invalid UTF-8 in TLV"
    if ty == tlvTypeAppId then
      if slice.size != appIdLen then throw "appId TLV length mismatch"
      appId? := some str
    else if ty == tlvTypeUsesFamily then
      usesRev := str :: usesRev
  if pos != b.size then throw "trailing bytes after TLV stream"
  let some appId := appId? | throw "missing SILO_TLV_APP_ID"
  pure { version, totalLen, capMask64 := mask, usesFlags := flags, appId, uses := usesRev.reverse }

private def hexByte (v : UInt8) : String :=
  let digits := #['0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f']
  s!"0x{digits[(v >>> 4).toNat]!}{digits[(v &&& 0x0F).toNat]!}"

/-- Render the `SILO_MANIFEST` TLV descriptor as a freestanding C byte array + length symbol. -/
def renderManifestC (m : Manifest) (symbol : String := "silo_manifest_data") (fbFlip : Bool := false)
    (wx : Bool := false) (neon : Bool := false) : Except (List String) String := do
  let bytes ← manifestBytes m fbFlip wx neon
  let lines : List String := Id.run do
    let mut out : Array String := #[]
    let mut i : Nat := 0
    while i < bytes.size do
      let stop := min (i + 12) bytes.size
      let mut row : Array String := #[]
      for j in [i:stop] do
        row := row.push (hexByte (bytes.get! j))
      let comma := if stop < bytes.size then "," else ""
      out := out.push ("  " ++ ", ".intercalate row.toList ++ comma)
      i := stop
    return out.toList
  let body := "\n".intercalate lines
  pure <| "\n".intercalate
    [ "/* GENERATED by LeanNativeShell.Silo. Do not edit. */"
    , "#include <stdint.h>"
    , ""
    , s!"const uint8_t {symbol}[] = \{"
    , body
    , "};"
    , s!"const uint32_t {symbol}_len = {bytes.size}u;"
    , "" ]

end LeanNativeShell.Silo
