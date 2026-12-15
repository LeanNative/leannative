import LeanNative.AppSpec
import LeanNativeShell.Capabilities

/-! # LeanNativeShell.HvcTable: binary HVC capability table & Silo EL1 policy compiler

Derives a compact, fixed-width binary HVC capability opcode table directly from
`LeanNativeShell.capabilities` so Silo's EL2 kernel never parses JSON. Compiles a
`UnikernelManifest` into a least-privilege `HvcPolicy` and freestanding C header
(`LNHvcCaps.h`: zero JSON, zero heap, zero libc). -/

namespace LeanNativeShell

/-- Hardware isolation domains gated by Stage-2 / S2MPU permissions on Silo EL2. -/
inductive S2mpuDomain where
  | modem
  | wifi
  | bt
  | camera
  | ufs
  | vault
  | usb
  | display
  | none
  deriving Repr, BEq, DecidableEq, Inhabited

def S2mpuDomain.bit : S2mpuDomain → UInt32
  | .modem   => (1 : UInt32) <<< 0
  | .wifi    => (1 : UInt32) <<< 1
  | .bt      => (1 : UInt32) <<< 2
  | .camera  => (1 : UInt32) <<< 3
  | .ufs     => (1 : UInt32) <<< 4
  | .vault   => (1 : UInt32) <<< 5
  | .usb     => (1 : UInt32) <<< 6
  | .display => (1 : UInt32) <<< 7
  | .none    => 0

/-- Combine a list of `S2mpuDomain`s into a single `UInt32` bitmask. -/
def domainMask (domains : List S2mpuDomain) : UInt32 :=
  domains.foldl (fun acc d => acc ||| d.bit) 0

/-- Compact binary HVC entry corresponding 1:1 to a `LeanNativeShell.Capability`. -/
structure HvcCapEntry where
  opcode : UInt16
  name : String
  family : String
  domainMask : UInt32
  argWords : Nat
  replyWords : Nat
  deriving Repr, BEq, Inhabited

/-- First capability opcode allocated to LeanNative capabilities. -/
def hvcOpcodeBase : Nat := 0x0100

/-- Maximum capability opcodes representable in the `uint64_t` `LN_HVC_ALLOW_MASK`. -/
def hvcOpcodeLimit : Nat := 64

/-- Family prefix of a capability name or wildcard (`ble.connect` and `ble.*` -> `ble`). -/
def hvcFamily (name : String) : String :=
  (name.splitOn ".").headD name

/-- Explicit least-privilege `(domains, argWords, replyWords)` mapping for every capability in
`LeanNativeShell.capabilities`. Returning `none` forces `HvcTable.problems` to fail compilation
rather than silently granting default privileges. -/
private def capSpec? : String → Option (List S2mpuDomain × Nat × Nat)
  | "auth"                 => some ([.vault], 2, 2)
  | "auth.end"             => some ([.vault], 2, 1)
  | "webauth"              => some ([.wifi], 4, 2)
  | "keychain.get"         => some ([.vault], 4, 4)
  | "keychain.add"         => some ([.vault], 5, 2)
  | "keychain.set"         => some ([.vault], 5, 2)
  | "keychain.delete"      => some ([.vault], 3, 1)
  | "keychain.clear"       => some ([.vault], 2, 1)
  | "keychain.protect"     => some ([.vault], 3, 2)
  | "keychain.attributes"  => some ([.vault], 3, 2)
  | "timezone"             => some ([.none], 1, 2)
  | "device"               => some ([.none], 0, 1)
  | "conditions"           => some ([.none], 0, 3)
  | "appearance"           => some ([.display], 1, 1)
  | "build"                => some ([.none], 0, 1)
  | "clipboard.set"        => some ([.none], 4, 1)
  | "clipboard.get"        => some ([.none], 0, 4)
  | "documents"            => some ([.ufs], 0, 4)
  | "paths"                => some ([.ufs], 0, 6)
  | "exclude-from-backup"  => some ([.ufs], 2, 1)
  | "http.get"             => some ([.wifi], 4, 4)
  | "http.request"         => some ([.wifi], 6, 4)
  | "app.invoke"           => some ([.none], 6, 6)
  | "open"                 => some ([.none], 4, 1)
  | "ble.state"            => some ([.bt], 0, 1)
  | "ble.scan"             => some ([.bt], 3, 4)
  | "ble.connect"          => some ([.bt], 3, 4)
  | "ble.subscribe"        => some ([.bt], 3, 1)
  | "ble.write"            => some ([.bt], 4, 1)
  | "ble.read"             => some ([.bt], 3, 4)
  | "ble.close"            => some ([.bt], 1, 1)
  | "bgtask.schedule"      => some ([.none], 4, 2)
  | "bgtask.complete"      => some ([.none], 3, 1)
  | "bgtask.continue"      => some ([.none], 4, 2)
  | "bgtask.progress"      => some ([.none], 4, 1)
  | "bgtask.refreshStatus" => some ([.none], 0, 1)
  | "cloudkit.account"     => some ([.wifi], 2, 2)
  | "cloudkit.query"       => some ([.wifi], 6, 4)
  | "cloudkit.save"        => some ([.wifi, .ufs], 6, 4)
  | "cloudkit.load"        => some ([.wifi, .ufs], 4, 4)
  | "cloudkit.loadMany"    => some ([.wifi, .ufs], 6, 4)
  | "cloudkit.delete"      => some ([.wifi], 2, 1)
  | "push.register"        => some ([.wifi], 0, 4)
  | "push.unregister"      => some ([.wifi], 0, 1)
  | "push.permission"      => some ([.wifi], 0, 1)
  | "push.ask"             => some ([.wifi], 1, 1)
  | "push.complete"        => some ([.wifi], 2, 1)
  | _                      => none

/-- Deterministic opcode table derived straight from `LeanNativeShell.capabilities`. -/
def hvcTable : List HvcCapEntry :=
  capabilities.zipIdx.map fun (c, idx) =>
    let (doms, argWords, replyWords) := (capSpec? c.name).getD ([.none], 0, 0)
    { opcode := (hvcOpcodeBase + idx).toUInt16
      name := c.name
      family := hvcFamily c.name
      domainMask := domainMask doms
      argWords
      replyWords }

namespace HvcTable

/-- Verify uniqueness, non-empty names, opcode range, explicit domain mappings,
and exact 1:1 coverage of `LeanNativeShell.capabilities`. -/
def problems : List String :=
  let emptyNames := hvcTable.filter (·.name.isEmpty) |>.map fun e =>
    s!"empty capability name at opcode {e.opcode}"
  let unmapped := capabilities.filter (fun c => (capSpec? c.name).isNone) |>.map fun c =>
    s!"capability {c.name} has no explicit S2mpuDomain mapping in capSpec?"
  let outOfRange := hvcTable.filter (fun e =>
    e.opcode.toNat < hvcOpcodeBase || e.opcode.toNat >= hvcOpcodeBase + hvcOpcodeLimit) |>.map fun e =>
    s!"opcode {e.opcode} for {e.name} outside uint64 allow-mask range"
  let dupOpcodes :=
    let ops := hvcTable.map (·.opcode)
    if ops.eraseDups.length == ops.length then []
    else ["duplicate opcodes in hvcTable"]
  let dupNames :=
    let names := hvcTable.map (·.name)
    if names.eraseDups.length == names.length then []
    else ["duplicate capability names in hvcTable"]
  let coverage :=
    if hvcTable.map (·.name) == capabilities.map (·.name) then []
    else ["hvcTable names do not match LeanNativeShell.capabilities 1:1"]
  let wordBounds := hvcTable.filter (fun e => e.argWords > 8 || e.replyWords > 8) |>.map fun e =>
    s!"capability {e.name} exceeds 8-word fixed HVC payload limit"
  emptyNames ++ unmapped ++ outOfRange ++ dupOpcodes ++ dupNames ++ coverage ++ wordBounds

end HvcTable

#guard HvcTable.problems == []

/-- Reserved Exynos 5400 modem RF config carveout (`MODEM_RFCFG_RAW_BASE` 8 MiB + `MODEM_RFCFG_GZ_BASE` 4 MiB). -/
def modemRfcfgRawBase : UInt64 := 0x86000000
def modemRfcfgRawSize : UInt64 := 0x00800000
def modemRfcfgGzBase  : UInt64 := 0x86800000
def modemRfcfgGzSize  : UInt64 := 0x00400000
def modemRfcfgEnd     : UInt64 := 0x86C00000

/-- Silo Stage-2 EL1 unikernel deployment manifest wrapping a portable `AppSpec`. -/
structure UnikernelManifest where
  app : LeanNative.AppSpec
  el1ArenaOffsetBlocks : Nat := 24
  el1BlockCount : Nat := 24
  sharedBlock : Nat := 16
  displayWidth : Nat := 1344
  displayHeight : Nat := 2992
  safeTopPx : Nat := 170
  safeBottomPx : Nat := 2732
  fixedBaseAddr? : Option UInt64 := none
  deriving Repr, BEq, Inhabited

/-- Whether a `uses` entry matches an `HvcCapEntry` (exact name, `family.*`, or `auth` covering `auth.end`). -/
private def hvcMatches (use : String) (entry : HvcCapEntry) : Bool :=
  use == entry.name
    || (use.endsWith ".*" && hvcFamily use == entry.family)
    || (use == "auth" && entry.name == "auth.end")

/-- Whether a `uses` entry refers to a known capability or family in `hvcTable`. -/
private def hvcKnown (use : String) : Bool :=
  if use.endsWith ".*" then hvcTable.any (·.family == hvcFamily use)
  else hvcTable.any (·.name == use)

/-- List all validation errors in a `UnikernelManifest`. -/
def UnikernelManifest.problems (m : UnikernelManifest) : List String :=
  let ident (s : String) := !s.isEmpty && s.all fun c => c.isAlphanum || c == '_' || c == '-'
  let arenaEnd := m.el1ArenaOffsetBlocks + m.el1BlockCount
  (if ident m.app.name then [] else [s!"app.name {repr m.app.name}: letters, digits, _ and - only"]) ++
  (if m.el1BlockCount > 0 then [] else ["el1BlockCount must be > 0"]) ++
  (if m.el1ArenaOffsetBlocks >= 8 then [] else [s!"el1ArenaOffsetBlocks ({m.el1ArenaOffsetBlocks}) overlaps reserved blocks 0..7"]) ++
  (if m.sharedBlock >= 8 then [] else [s!"sharedBlock ({m.sharedBlock}) overlaps reserved blocks 0..7"]) ++
  (if m.sharedBlock >= m.el1ArenaOffsetBlocks && m.sharedBlock < arenaEnd
    then [s!"sharedBlock ({m.sharedBlock}) overlaps EL1 arena [{m.el1ArenaOffsetBlocks}, {arenaEnd})"]
    else []) ++
  (if m.displayWidth > 0 && m.displayHeight > 0 then [] else ["displayWidth and displayHeight must be > 0"]) ++
  (if m.safeTopPx < m.safeBottomPx && m.safeBottomPx <= m.displayHeight then []
    else [s!"invalid safe area: safeTopPx ({m.safeTopPx}) < safeBottomPx ({m.safeBottomPx}) <= displayHeight ({m.displayHeight})"]) ++
  (match m.fixedBaseAddr? with
    | some addr =>
      if addr >= modemRfcfgRawBase && addr < modemRfcfgEnd then
        [s!"fixedBaseAddr? {addr} collides with reserved modem RFCFG region 0x86000000..0x86BFFFFF"]
      else []
    | none => []) ++
  (m.app.uses.filter (!hvcKnown ·) |>.map fun u =>
    s!"unknown capability {u} (not in LeanNativeShell.hvcTable)")

/-- Validate a `UnikernelManifest`, rejecting reserved blocks, overlaps, invalid safe areas,
collisions with `0x86000000..0x86BFFFFF`, and unknown capability declarations. -/
def UnikernelManifest.validate (m : UnikernelManifest) : Except String Unit :=
  match m.problems with
  | [] => .ok ()
  | ps => .error ("; ".intercalate ps)

/-- Compiled least-privilege HVC policy for a single EL1 unikernel app. -/
structure HvcPolicy where
  appName : String
  hvcOpcodes : List UInt16
  entries : List HvcCapEntry
  s2mpuMask : UInt32
  sharedBlock : Nat
  el1StartBlock : Nat
  el1BlockCount : Nat
  deriving Repr, BEq, Inhabited

/-- Sort entries by ascending opcode and remove duplicates. -/
private def sortDedupEntries (es : List HvcCapEntry) : List HvcCapEntry :=
  let rec ins (e : HvcCapEntry) : List HvcCapEntry → List HvcCapEntry
    | [] => [e]
    | x :: xs =>
      if e.opcode == x.opcode then x :: xs
      else if e.opcode < x.opcode then e :: x :: xs
      else x :: ins e xs
  es.foldl (fun acc e => ins e acc) []

/-- Compile a `UnikernelManifest` into its least-privilege `HvcPolicy`. -/
def compilePolicy (m : UnikernelManifest) : Except String HvcPolicy := do
  m.validate
  let matched := hvcTable.filter fun e => m.app.uses.any (hvcMatches · e)
  let entries := sortDedupEntries matched
  let s2mpuMask := entries.foldl (fun acc e => acc ||| e.domainMask) 0
  pure
    { appName := m.app.name
      hvcOpcodes := entries.map (·.opcode)
      entries
      s2mpuMask
      sharedBlock := m.sharedBlock
      el1StartBlock := m.el1ArenaOffsetBlocks
      el1BlockCount := m.el1BlockCount }

private def hexDigit (n : Nat) : Char :=
  if n < 10 then Char.ofNat ('0'.toNat + n)
  else Char.ofNat ('A'.toNat + (n - 10))

private partial def toHexFixed (width : Nat) (val : Nat) : String :=
  let rec loop (k v : Nat) (acc : List Char) : String :=
    match k with
    | 0 => String.ofList acc
    | k' + 1 => loop k' (v / 16) (hexDigit (v % 16) :: acc)
  loop width val []

private def cMacroIdent (s : String) : String :=
  String.ofList <| s.toList.map fun c =>
    if c.isAlphanum then c.toUpper else '_'

/-- Emit a freestanding C header (`LNHvcCaps.h`) with zero JSON, heap, or libc dependencies. -/
def renderHvcHeader (p : HvcPolicy) : String :=
  let allowMask : UInt64 := p.hvcOpcodes.foldl (init := 0) fun acc op =>
    let bit := op.toNat - hvcOpcodeBase
    if bit < hvcOpcodeLimit then acc ||| ((1 : UInt64) <<< bit.toUInt64) else acc
  let maxArgs := p.entries.foldl (fun acc e => max acc (max e.argWords e.replyWords)) 1
  let opDefines := p.entries.map fun e =>
    s!"#define LN_HVC_OP_{cMacroIdent e.name} 0x{toHexFixed 4 e.opcode.toNat}U"
  let lines : List String :=
    [ "/* GENERATED by LeanNativeShell.HvcTable. Do not edit. */"
    , s!"/* App: {p.appName} */"
    , "#ifndef LN_HVC_CAPS_H"
    , "#define LN_HVC_CAPS_H"
    , ""
    , "#include <stdint.h>"
    , ""
    , s!"#define LN_HVC_OP_BASE 0x{toHexFixed 4 hvcOpcodeBase}U"
    , s!"#define LN_HVC_SHARED_BLOCK {p.sharedBlock}U"
    , s!"#define LN_HVC_EL1_START_BLOCK {p.el1StartBlock}U"
    , s!"#define LN_HVC_EL1_BLOCK_COUNT {p.el1BlockCount}U"
    , s!"#define LN_HVC_MAX_WORDS {maxArgs}U"
    , ""
    , "#define LN_S2MPU_DOM_MODEM   (1U << 0)"
    , "#define LN_S2MPU_DOM_WIFI    (1U << 1)"
    , "#define LN_S2MPU_DOM_BT      (1U << 2)"
    , "#define LN_S2MPU_DOM_CAMERA  (1U << 3)"
    , "#define LN_S2MPU_DOM_UFS     (1U << 4)"
    , "#define LN_S2MPU_DOM_VAULT   (1U << 5)"
    , "#define LN_S2MPU_DOM_USB     (1U << 6)"
    , "#define LN_S2MPU_DOM_DISPLAY (1U << 7)"
    , ""
    , s!"#define LN_S2MPU_ALLOW_MASK 0x{toHexFixed 8 p.s2mpuMask.toNat}U"
    , s!"#define LN_HVC_ALLOW_MASK   0x{toHexFixed 16 allowMask.toNat}ULL"
    , "" ] ++
    opDefines ++
    [ ""
    , "typedef struct {"
    , "  uint16_t opcode;"
    , "  uint16_t argc;"
    , "  uint32_t args[LN_HVC_MAX_WORDS];"
    , "} ln_hvc_req_t;"
    , ""
    , "typedef struct {"
    , "  int32_t status;"
    , "  uint32_t retc;"
    , "  uint32_t rets[LN_HVC_MAX_WORDS];"
    , "} ln_hvc_rsp_t;"
    , ""
    , "static inline int ln_hvc_allowed(uint16_t op) {"
    , "  uint32_t uop = (uint32_t)op;"
    , "  if (uop < LN_HVC_OP_BASE) return 0;"
    , "  uint32_t bit = uop - LN_HVC_OP_BASE;"
    , s!"  if (bit >= {hvcOpcodeLimit}U) return 0;"
    , "  return (int)((LN_HVC_ALLOW_MASK >> bit) & 1ULL);"
    , "}"
    , ""
    , "#endif /* LN_HVC_CAPS_H */"
    , "" ]
  "\n".intercalate lines

end LeanNativeShell
