import LeanNative.Native.Client

/-! # Hardware-backed asymmetric keys (`key.create/publicKey/agree/sign/delete/info`)

Typed client for portable, hardware-backed asymmetric keys held in Apple Secure Enclave, Android
StrongBox (Titan M2), Android Trusty TEE KeyMint, or Silo EL2 Vault, with optional software fallback
only when `hardware := .preferred` on development hosts/simulators.

| request | answer | result |
|---|---|---|
| `create` | `{"ok":true,"alg":…,"publicKey":hex,"backed":…,"access":…}` | `Info` |
| `publicKey` | `{"ok":true,"alg"?:…,"publicKey":hex}` | public key bytes (65-byte SEC1 `0x04\|\|x\|\|y` for `p256`) |
| `agree` | `{"ok":true,"alg"?:…,"sharedSecret":hex}` | raw shared secret (32 bytes for `p256`/`x25519`/`mlKem768`) |
| `sign` | `{"ok":true,"alg"?:…,"signature":hex}` | raw signature (64 bytes `r\|\|s` for `p256`, 64 bytes for `ed25519`, 3309 bytes for `mlDsa65`) |
| `delete` | `{"ok":true}` | succeeds even if absent |
| `info` | `{"ok":true,"exists":true,"alg":…,"publicKey":hex,"backed":…,"access":…}` or `{"ok":true,"exists":false}` | `Option Info` |

Cross-platform hardware baseline today: **`p256`** (ECDSA-SHA256 + ECDH). `ed25519` and `x25519`
are optional (available on TEE KeyMint ≥ 2.0, excluded from Titan M2 StrongBox and Apple Secure
Enclave). `mlKem768` (FIPS 203) and `mlDsa65` (FIPS 204) are reserved for post-quantum enclaves
(Apple Secure Enclave and future Titan M3 / Android 17+ KeyMint). -/

namespace LeanNative.Native.Client.Key
open Lean LeanNative.Native.Client

/-- Extensible asymmetric key algorithm identifier.
`p256` is the guaranteed cross-platform hardware baseline; other variants may return
`Kind.unsupported` on platforms without hardware support. -/
inductive Alg where
  /-- NIST P-256 (`secp256r1`): ECDSA-SHA256 signing and ECDH key agreement. Guaranteed baseline. -/
  | p256
  /-- Ed25519 (Curve25519 EdDSA signing). Optional (e.g. TEE KeyMint ≥ 2.0). -/
  | ed25519
  /-- X25519 (Curve25519 ECDH key agreement). Optional (e.g. TEE KeyMint ≥ 2.0). -/
  | x25519
  /-- ML-KEM-768 (FIPS 203 key encapsulation). Future/PQC enclaves (Apple SE, Titan M3 / Android 17+). -/
  | mlKem768
  /-- ML-DSA-65 (FIPS 204 signature). Future/PQC enclaves (Apple SE, Titan M3 / Android 17+). -/
  | mlDsa65
  deriving Repr, BEq, Inhabited, DecidableEq

def Alg.name : Alg → String
  | .p256 => "p256"
  | .ed25519 => "ed25519"
  | .x25519 => "x25519"
  | .mlKem768 => "mlKem768"
  | .mlDsa65 => "mlDsa65"

def Alg.ofName? : String → Option Alg
  | "p256" => some .p256
  | "ed25519" => some .ed25519
  | "x25519" => some .x25519
  | "mlKem768" => some .mlKem768
  | "mlDsa65" => some .mlDsa65
  | _ => none

/-- Expected raw public-key byte length for `alg`. -/
def Alg.publicKeySize : Alg → Nat
  | .p256 => 65
  | .ed25519 => 32
  | .x25519 => 32
  | .mlKem768 => 1184
  | .mlDsa65 => 1952

/-- Expected raw signature byte length for signing algorithms (`none` for agreement/KEM-only). -/
def Alg.signatureSize? : Alg → Option Nat
  | .p256 => some 64
  | .ed25519 => some 64
  | .x25519 => none
  | .mlKem768 => none
  | .mlDsa65 => some 3309

/-- Expected raw shared-secret byte length for agreement/KEM algorithms (`none` for signing-only). -/
def Alg.sharedSecretSize? : Alg → Option Nat
  | .p256 => some 32
  | .ed25519 => none
  | .x25519 => some 32
  | .mlKem768 => some 32
  | .mlDsa65 => none

/-- Validate public-key byte encoding for `alg`. -/
def Alg.isValidPublicKey : Alg → ByteArray → Bool
  | .p256, b => b.size == 65 && b.get! 0 == 0x04
  | a, b => b.size == a.publicKeySize

/-- Access control policy for private-key operations (`key.agree`, `key.sign`, `enclave.*`). -/
inductive Access where
  | unlocked
  | userPresence
  deriving Repr, BEq, Inhabited, DecidableEq

def Access.name : Access → String
  | .unlocked => "unlocked"
  | .userPresence => "userPresence"

def Access.ofName? : String → Option Access
  | "unlocked" => some .unlocked
  | "userPresence" => some .userPresence
  | _ => none

/-- Hardware backing requirement at key creation or sealing. -/
inductive Hardware where
  | required
  | preferred
  deriving Repr, BEq, Inhabited, DecidableEq

def Hardware.name : Hardware → String
  | .required => "required"
  | .preferred => "preferred"

/-- Where the private key material is held. -/
inductive Backed where
  | secureEnclave
  | strongbox
  | keymint
  | el2Vault
  | software
  deriving Repr, BEq, Inhabited, DecidableEq

def Backed.name : Backed → String
  | .secureEnclave => "secureEnclave"
  | .strongbox => "strongbox"
  | .keymint => "keymint"
  | .el2Vault => "el2Vault"
  | .software => "software"

def Backed.ofName? : String → Option Backed
  | "secureEnclave" => some .secureEnclave
  | "strongbox" => some .strongbox
  | "keymint" => some .keymint
  | "el2Vault" => some .el2Vault
  | "software" => some .software
  | _ => none

/-- True when `b` represents non-exportable hardware backing (not software fallback). -/
def Backed.isHardware : Backed → Bool
  | .software => false
  | _ => true

/-- Input to `key.sign`: raw message (hashed by the signer when applicable) or pre-hashed 32-byte digest. -/
inductive SignInput where
  | message (bytes : ByteArray)
  | digest32 (digest : ByteArray)
  deriving Inhabited

instance : BEq SignInput where
  beq
    | .message a, .message b => a == b
    | .digest32 a, .digest32 b => a == b
    | _, _ => false

instance : Repr SignInput where
  reprPrec
    | .message b, _ => s!"SignInput.message \"{hexOf b}\""
    | .digest32 d, _ => s!"SignInput.digest32 \"{hexOf d}\""

/-- Metadata and public key returned by `key.create` and `key.info`. -/
structure Info where
  publicKey : ByteArray
  backed : Backed
  access : Access
  alg : Alg := .p256
  deriving Inhabited

instance : BEq Info where
  beq a b := a.publicKey == b.publicKey && a.backed == b.backed && a.access == b.access && a.alg == b.alg

instance : Repr Info where
  reprPrec i _ :=
    s!"\{ publicKey := \"{hexOf i.publicKey}\", backed := {repr i.backed}, access := {repr i.access}, alg := {repr i.alg} }"

/-- Map wire error fields and native `OSStatus` codes to `Client.Kind`. -/
def errorKind (name : String) (kindField : Option String) (code : Option Int) : Kind :=
  match kindField with
  | some "unsupported" => .unsupported
  | some "denied" => .denied
  | some "cancelled" => .cancelled
  | some "malformed" => .malformed
  | some "failed" => .failed
  | _ =>
    if name == "unsupported" || name == "missingEntitlement" || code == some (-34018) then .unsupported
    else if name == "cancelled" || name == "userCancel" || code == some (-128) then .cancelled
    else if name == "denied" || name == "authFailed" || code == some (-25293) then .denied
    else .failed

/-- Throw a typed `Client.Error` when the reply reports an error or `ok: false`. -/
def checkErrors (j : Json) : Result Unit := do
  let err? ← optString j "error"
  let ok? ← optBool j "ok"
  if let some name := err? then
    let kindField ← optString j "kind"
    let code ← optInt j "code"
    let domain ← optString j "domain"
    let detail := (← optString j "detail").getD ""
    throw { kind := errorKind name kindField code, name, code, domain, detail }
  if ok? == some false then
    throw (malformed "`ok` false without `error`")

/-- Decode a required `backed` field. -/
def reqBacked (j : Json) : Result Backed := do
  let backedStr ← reqString j "backed"
  let some backed := Backed.ofName? backedStr
    | throw (malformed s!"unknown `backed` `{backedStr}`")
  pure backed

private def decodeAlg (j : Json) (defaultAlg : Alg) : Result Alg := do
  match ← optString j "alg" with
  | none => pure defaultAlg
  | some s =>
    let some a := Alg.ofName? s
      | throw (malformed s!"unknown `alg` `{s}`")
    pure a

private def reqPubKey (j : Json) (alg : Alg) : Result ByteArray := do
  let b ← reqHex j "publicKey"
  unless alg.isValidPublicKey b do
    throw (malformed s!"invalid `{alg.name}` `publicKey` (got {b.size} bytes)")
  pure b

private def decodeInfo (j : Json) (expectedAlg : Option Alg) : Result Info := do
  let alg ← decodeAlg j (expectedAlg.getD .p256)
  if let some exp := expectedAlg then
    unless alg == exp do
      throw (malformed s!"expected `alg` `{exp.name}`, got `{alg.name}`")
  let publicKey ← reqPubKey j alg
  let backed ← reqBacked j
  let accessStr ← reqString j "access"
  let some access := Access.ofName? accessStr
    | throw (malformed s!"unknown `access` `{accessStr}`")
  pure { publicKey, backed, access, alg }

/-- Create a key under `key` (and optional `service`, defaulting to the app bundle id). -/
def create (key : String) (service : Option String := none) (access : Access := .unlocked)
    (hardware : Hardware := .required) (alg : Alg := .p256) : Request Info :=
  { capability := "key.create"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str),
                 ("alg", some (Json.str alg.name)),
                 ("access", some (Json.str access.name)),
                 ("hardware", some (Json.str hardware.name))]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      decodeInfo j (some alg) }

/-- Read the public key bytes for `key`. -/
def publicKey (key : String) (service : Option String := none) (alg : Alg := .p256) : Request ByteArray :=
  { capability := "key.publicKey"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      let respAlg ← decodeAlg j alg
      unless respAlg == alg do
        throw (malformed s!"expected `alg` `{alg.name}`, got `{respAlg.name}`")
      reqPubKey j respAlg }

/-- Compute the raw shared secret with `peerPublicKey` (ECDH for `p256`/`x25519`, KEM for `mlKem768`). -/
def agree (key : String) (peerPublicKey : ByteArray) (service : Option String := none)
    (context : Option String := none) (alg : Alg := .p256) : Request ByteArray :=
  { capability := "key.agree"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str),
                 ("peerPublicKey", some (Json.str (hexOf peerPublicKey))),
                 ("context", context.map Json.str)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      let respAlg ← decodeAlg j alg
      unless respAlg == alg do
        throw (malformed s!"expected `alg` `{alg.name}`, got `{respAlg.name}`")
      let some expectedSize := respAlg.sharedSecretSize?
        | throw (malformed s!"`{respAlg.name}` does not support key agreement")
      let ss ← reqHex j "sharedSecret"
      unless ss.size == expectedSize do
        throw (malformed s!"`sharedSecret` must be {expectedSize} bytes (got {ss.size})")
      pure ss }

/-- Sign `input`, returning a raw signature (`64` bytes `r||s` for `p256`, `64` bytes for `ed25519`,
`3309` bytes for `mlDsa65`). -/
def sign (key : String) (input : SignInput) (service : Option String := none)
    (context : Option String := none) (alg : Alg := .p256) : Request ByteArray :=
  let inputField := match input with
    | .message bytes => ("message", some (Json.str (hexOf bytes)))
    | .digest32 digest => ("digest32", some (Json.str (hexOf digest)))
  { capability := "key.sign"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str),
                 inputField,
                 ("context", context.map Json.str)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      let respAlg ← decodeAlg j alg
      unless respAlg == alg do
        throw (malformed s!"expected `alg` `{alg.name}`, got `{respAlg.name}`")
      let some expectedSize := respAlg.signatureSize?
        | throw (malformed s!"`{respAlg.name}` does not support signing")
      let sig ← reqHex j "signature"
      unless sig.size == expectedSize do
        throw (malformed s!"`signature` must be {expectedSize} bytes (got {sig.size})")
      pure sig }

/-- Delete `key` (succeeds when absent). -/
def delete (key : String) (service : Option String := none) : Request Unit :=
  { capability := "key.delete"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str)]
    decode := fun j => do
      checkErrors j
      unless ← reqBool j "ok" do
        throw (malformed "`ok` false without `error`") }

/-- Inspect key metadata (`none` when no such key exists). -/
def info (key : String) (service : Option String := none) : Request (Option Info) :=
  { capability := "key.info"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      if (← optBool j "exists") == some false then
        pure none
      else
        pure (some (← decodeInfo j none)) }

end LeanNative.Native.Client.Key
