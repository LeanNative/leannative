import LeanNative.Native.Client

/-! # Cryptographic random bytes (`random.bytes`)

Requests up to `4096` bytes from the host CSPRNG (`SecRandomCopyBytes` on Apple, hardware TRNG /
BLAKE3-DRBG on Silo EL2). -/

namespace LeanNative.Native.Client.Random
open Lean LeanNative.Native.Client

/-- Maximum number of bytes accepted by a single `random.bytes` call. -/
def maxBytes : Nat := 4096

private def errorKind (name : String) (kindField : Option String) : Kind :=
  match kindField with
  | some "unsupported" => .unsupported
  | some "denied" => .denied
  | some "cancelled" => .cancelled
  | some "malformed" => .malformed
  | some "failed" => .failed
  | _ => if name == "unsupported" then .unsupported else .failed

/-- Request `count` cryptographically random bytes (`0 ≤ count ≤ 4096`). -/
def bytes (count : Nat) : Request ByteArray :=
  { capability := "random.bytes"
    args := Json.mkObj [("count", toJson count)]
    decode := fun j => do
      if let some name ← optString j "error" then
        let kindField ← optString j "kind"
        let code ← optInt j "code"
        let domain ← optString j "domain"
        let detail := (← optString j "detail").getD ""
        throw { kind := errorKind name kindField, name, code, domain, detail }
      if (← optBool j "ok") == some false then
        throw (malformed "`ok` false without `error`")
      let data ← reqHex j "hex"
      unless data.size == count do
        throw (malformed s!"expected {count} random bytes, got {data.size}")
      pure data }

end LeanNative.Native.Client.Random
