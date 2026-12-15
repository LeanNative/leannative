import LeanNative.AppSpec
import LeanNativeShell.HvcTable

/-! # SiloPhone manifest & least-privilege HVC policy

Declares the portable `AppSpec` and Silo Stage-2 `UnikernelManifest` for the Silo OS
phone showcase app, validating layout/arena bounds and compiling the freestanding
`HvcPolicy` at elaboration time. -/

namespace SiloPhone
open LeanNative LeanNativeShell

/-- Portable application specification (zero UIKit, Xcode, EL1, or EL2 fields). -/
def siloPhoneSpec : AppSpec where
  name := "SiloPhone"
  displayName := "Silo OS"
  bundleId := "art.fralex.silo.phone"
  uses := ["auth", "keychain.*", "http.get"]

/-- Silo Stage-2 EL1 unikernel deployment manifest for the Pixel 9 Pro XL (1344×2992). -/
def siloPhoneUnikernel : UnikernelManifest where
  app := siloPhoneSpec
  el1ArenaOffsetBlocks := 24
  el1BlockCount := 24
  sharedBlock := 16
  displayWidth := 1344
  displayHeight := 2992
  safeTopPx := 170
  safeBottomPx := 2732
  fixedBaseAddr? := none

#guard siloPhoneUnikernel.validate.isOk
#guard (compilePolicy siloPhoneUnikernel).isOk

/-- Compiled least-privilege HVC policy for `SiloPhone`. -/
def siloPhonePolicy : HvcPolicy :=
  match compilePolicy siloPhoneUnikernel with
  | .ok p => p
  | .error _ => default

/-- Whether `p` grants capability `name`. -/
def policyAllows (p : HvcPolicy) (name : String) : Bool :=
  p.entries.any (·.name == name)

-- Declared capabilities allowed (plus `auth.end` implied by `auth`).
#guard policyAllows siloPhonePolicy "auth"
#guard policyAllows siloPhonePolicy "auth.end"
#guard policyAllows siloPhonePolicy "keychain.get"
#guard policyAllows siloPhonePolicy "http.get"

-- Undeclared capabilities strictly denied.
#guard !policyAllows siloPhonePolicy "ble.connect"
#guard !policyAllows siloPhonePolicy "cloudkit.save"
#guard !policyAllows siloPhonePolicy "push.register"

-- Hardware S2MPU mask strictly equals `vault | wifi`.
#guard siloPhonePolicy.s2mpuMask == domainMask [.vault, .wifi]

end SiloPhone
