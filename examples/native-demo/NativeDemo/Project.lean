import LeanNativeShell.Manifest

/-! native-demo's Xcode project: `lake exe ios-project` writes its XcodeGen spec (framework/native/ci/build-ios
runs it). The app never imports this module, so none of it is in the app. -/

open LeanNativeShell

def manifest : Manifest where
  name := "NativeDemo"
  displayName := "Native Demo"
  bundleId := "art.fralex.leannative.nativedemo"
  mac := .catalyst
  uses := ["auth.*", "keychain.*", "http.get", "http.request", "ble.*", "bgtask.*", "timezone", "device", "conditions", "clipboard.get", "document.*"]
  -- the Probes tab calls cloudkit.* without an iCloud container on purpose, to show the shell's
  -- missingEntitlement answer (listing it in uses would rightly ask for iCloudContainers)
  -- and push.* without the push entitlement, for the same reason (`push := true` would ask Apple to have
  -- Push Notifications on for this App ID)
  unlisted := ["cloudkit.*", "push.*"]
  usage := [
    ("NSFaceIDUsageDescription", "Shows that a Lean app can ask for Face ID."),
    -- asked only when NATIVEDEMO_BLE_SERVICE is set at launch (the Probes tab's Bluetooth section)
    ("NSBluetoothAlwaysUsageDescription", "Shows that a Lean app can connect to a Bluetooth LE peripheral.")]
  -- the Probes tab schedules them
  backgroundTasks := [("art.fralex.leannative.nativedemo.refresh", .refresh),
                      ("art.fralex.leannative.nativedemo.processing", .processing),
                      ("art.fralex.leannative.nativedemo.work.*", .continued)]
  uiTests := some {}

-- with its argument written out: LeanCov arms an executable's `main` when it stages the package, and armed, a
-- point-free `def main := manifest.main` no longer has main's type
def main (args : List String) : IO UInt32 := manifest.main args
