/-! # LeanNative.AppSpec: portable application identity & capability declaration

Layer 1 of the App / Renderer / Host (Unikernel) seam. An `AppSpec` describes an
application's identity, version, and declared capabilities with zero UIKit, Xcode,
EL1, or EL2 fields. Platform manifests (`LeanNativeShell.AppleManifest` and
`LeanNativeShell.UnikernelManifest`) project from or wrap `AppSpec`. -/

namespace LeanNative

/-- How an app's version is specified, independent of any target build system. -/
inductive AppVersion where
  /-- Fixed release short version and build identifier. -/
  | fixed (short build : String)
  /-- Version values supplied externally by build settings or release tooling. -/
  | settings (marketing current : String)
  deriving Repr, BEq, DecidableEq, Inhabited

/-- Target-independent application specification (zero UIKit/Xcode/EL1/EL2 fields). -/
structure AppSpec where
  /-- Short identifier for the app (target/binary name). -/
  name : String
  /-- Human-facing name shown on the launcher / home screen. -/
  displayName : String
  /-- Reverse-DNS application identifier. -/
  bundleId : String
  version : AppVersion := .fixed "0.1.0" "1"
  /-- Capabilities the app declares: exact names (`auth`) or families (`ble.*`). -/
  uses : List String := []
  /-- Capability families intentionally called without listing requirements in `uses`. -/
  unlisted : List String := []
  deriving Repr, BEq, Inhabited

end LeanNative
