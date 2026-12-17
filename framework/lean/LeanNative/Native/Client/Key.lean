import LeanNative.Native.Client

/-! # P-256 hardware-backed keys (`key.create/public/agree/sign/delete/info`)

Typed client for P-256 asymmetric keys backed by Secure Enclave (iOS/macOS), StrongBox/KeyMint,
or Silo EL2 Vault, with optional software fallback in simulators when `hardware := .preferred`.

| request | answer | result |
|---|---|---|
| `create` | `{"ok":true,"curve":"p256","publicKey":hex65,"backed":…,"access":…}` | `Info` |
| `publicKey` | `{"ok":true,"publicKey":hex65}` | 65-byte uncompressed SEC1 (`0x04\|\|x\|\|y`) |
| `agree` | `{"ok":true,"sharedSecret":hex32}` | 32-byte raw ECDH shared secret |
| `sign` | `{"ok":true,"signature":hex64}` | 64-byte raw `r\|\|s` ECDSA-SHA256 signature |
| `delete` | `{"ok":true}` | succeeds even if absent |
| `info` | `{"ok":true,"exists":true,"curve":"p256","publicKey":hex65,"backed":…,"access":…}` or `{"ok":true,"exists":false}` | `Option Info` | -/

namespace LeanNative.Native.Client.Key
open Lean LeanNative.Native.Client

/-- Access control policy for private-key operations (`key.agree`, `key.sign`). -/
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

/-- Hardware backing requirement at key creation. -/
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

/-- Input to `key.sign`: raw message (hashed with SHA-256 by the signer) or pre-hashed 32-byte digest. -/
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
  curve : String := "p256"
  deriving Inhabited

instance : BEq Info where
  beq a b := a.publicKey == b.publicKey && a.backed == b.backed && a.access == b.access && a.curve == b.curve

instance : Repr Info where
  reprPrec i _ := s!"\{ publicKey := \"{hexOf i.publicKey}\", backed := {repr i.backed}, access := {repr i.access}, curve := {repr i.curve} }"

private def errorKind (name : String) (kindField : Option String) (code : Option Int) : Kind :=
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

private def checkErrors (j : Json) : Result Unit := do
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

private def reqPubKey65 (j : Json) : Result ByteArray := do
  let b ← reqHex j "publicKey"
  unless b.size == 65 && b.get! 0 == 0x04 do
    throw (malformed s!"`publicKey` must be 65-byte uncompressed SEC1 (got {b.size} bytes)")
  pure b

private def decodeInfo (j : Json) : Result Info := do
  let curve := (← optString j "curve").getD "p256"
  unless curve == "p256" do
    throw (malformed s!"unsupported curve `{curve}`")
  let publicKey ← reqPubKey65 j
  let backedStr ← reqString j "backed"
  let some backed := Backed.ofName? backedStr
    | throw (malformed s!"unknown `backed` `{backedStr}`")
  let accessStr ← reqString j "access"
  let some access := Access.ofName? accessStr
    | throw (malformed s!"unknown `access` `{accessStr}`")
  pure { publicKey, backed, access, curve }

/-- Create a P-256 key under `key` (and optional `service`, defaulting to the app bundle id). -/
def create (key : String) (service : Option String := none) (access : Access := .unlocked)
    (hardware : Hardware := .required) (curve : String := "p256") : Request Info :=
  { capability := "key.create"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str),
                 ("curve", some (Json.str curve)),
                 ("access", some (Json.str access.name)),
                 ("hardware", some (Json.str hardware.name))]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      decodeInfo j }

/-- Read the 65-byte uncompressed SEC1 public key (`0x04||x||y`) for `key`. -/
def publicKey (key : String) (service : Option String := none) : Request ByteArray :=
  { capability := "key.public"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      reqPubKey65 j }

/-- Compute the 32-byte raw ECDH shared secret with `peerPublicKey` (65-byte SEC1). -/
def agree (key : String) (peerPublicKey : ByteArray) (service : Option String := none)
    (context : Option String := none) : Request ByteArray :=
  { capability := "key.agree"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str),
                 ("peerPublicKey", some (Json.str (hexOf peerPublicKey))),
                 ("context", context.map Json.str)]
    decode := fun j => do
      checkErrors j
      let _ ← reqBool j "ok"
      let ss ← reqHex j "sharedSecret"
      unless ss.size == 32 do
        throw (malformed s!"`sharedSecret` must be 32 bytes (got {ss.size})")
      pure ss }

/-- Sign `input` with ECDSA-SHA256, returning a 64-byte raw `r||s` signature. -/
def sign (key : String) (input : SignInput) (service : Option String := none)
    (context : Option String := none) : Request ByteArray :=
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
      let sig ← reqHex j "signature"
      unless sig.size == 64 do
        throw (malformed s!"`signature` must be 64 bytes (got {sig.size})")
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
        pure (some (← decodeInfo j)) }

end LeanNative.Native.Client.Key
