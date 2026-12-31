import LeanNative.Native.Client
import LeanNative.Native.Client.Key

/-! # Hardware-bound blob sealing (`enclave.seal` / `enclave.unseal`)

Typed client for wrapping and unwrapping opaque application secret blobs under a non-exportable
hardware key (Apple Secure Enclave, Android StrongBox / KeyMint, or Silo EL2 Vault). This allows
applications to protect arbitrary secrets and seeds for non-hardware curves at rest without adding
curve-specific or protocol-specific primitives to LeanNative.

| request | answer | result |
|---|---|---|
| `seal` | `{"ok":true,"blob":hex,"backed":…}` | `Sealed` |
| `unseal` | `{"ok":true,"plaintext":hex,"backed":…}` | `Unsealed` |

Authenticated associated data (`aad`) is cryptographically bound to the sealed blob: `unseal` fails
closed if the ciphertext is modified or `aad` does not match. -/

namespace LeanNative.Native.Client.Enclave
open Lean LeanNative.Native.Client

/-- Maximum plaintext size (16 KiB) accepted by a single `enclave.seal` call. -/
def maxPlaintextBytes : Nat := 16384

/-- Output of `enclave.seal`: opaque ciphertext blob and the backing tier that wrapped it. -/
structure Sealed where
  blob : ByteArray
  backed : Key.Backed
  deriving Inhabited

instance : BEq Sealed where
  beq a b := a.blob == b.blob && a.backed == b.backed

instance : Repr Sealed where
  reprPrec s _ := s!"\{ blob := \"{hexOf s.blob}\", backed := {repr s.backed} }"

/-- Output of `enclave.unseal`: recovered plaintext bytes and the backing tier that unwrapped them. -/
structure Unsealed where
  plaintext : ByteArray
  backed : Key.Backed
  deriving Inhabited

instance : BEq Unsealed where
  beq a b := a.plaintext == b.plaintext && a.backed == b.backed

instance : Repr Unsealed where
  reprPrec u _ := s!"\{ plaintext := \"{hexOf u.plaintext}\", backed := {repr u.backed} }"

/-- Wrap `plaintext` under the non-exportable key named `key` (created on demand if absent). -/
def «seal» (key : String) (plaintext : ByteArray) (service : Option String := none)
    (aad : Option ByteArray := none) (access : Key.Access := .unlocked)
    (hardware : Key.Hardware := .required) (context : Option String := none) : Request Sealed :=
  { capability := "enclave.seal"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str),
                 ("plaintext", some (Json.str (hexOf plaintext))),
                 ("aad", aad.map (Json.str ∘ hexOf)),
                 ("access", some (Json.str access.name)),
                 ("hardware", some (Json.str hardware.name)),
                 ("context", context.map Json.str)]
    decode := fun j => do
      Key.checkErrors j
      let _ ← reqBool j "ok"
      let blob ← reqHex j "blob"
      if blob.isEmpty then
        throw (malformed "`blob` must be non-empty")
      let backed ← Key.reqBacked j
      pure { blob, backed } }

/-- Unwrap `blob` under the non-exportable key named `key`, verifying optional `aad`. -/
def «unseal» (key : String) (blob : ByteArray) (service : Option String := none)
    (aad : Option ByteArray := none) (context : Option String := none) : Request Unsealed :=
  { capability := "enclave.unseal"
    args := obj [("key", some (Json.str key)),
                 ("service", service.map Json.str),
                 ("blob", some (Json.str (hexOf blob))),
                 ("aad", aad.map (Json.str ∘ hexOf)),
                 ("context", context.map Json.str)]
    decode := fun j => do
      Key.checkErrors j
      let _ ← reqBool j "ok"
      let plaintext ← reqHex j "plaintext"
      let backed ← Key.reqBacked j
      pure { plaintext, backed } }

end LeanNative.Native.Client.Enclave
