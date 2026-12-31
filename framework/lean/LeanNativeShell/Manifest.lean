import Lean.Data.Json
import Std.Data.HashSet
import LeanNativeShell.Capabilities

/-! # LeanNativeShell.Manifest: an app's Xcode project, from Lean

An app describes itself once, as a `Manifest`, and LeanNative writes the XcodeGen spec of its Xcode project
from it; `framework/native/ci/build-ios` then runs XcodeGen on that spec. The app's `ios/` directory keeps
only what cannot be generated: its icon and its UI tests (Objective-C XCTest).

What every LeanNative app has comes from here, never from the app: the printed shell (`build/native-shell`),
the C shim and Lean's C as sources, the shell's scene delegate (`LNSceneDelegate`), ARC and the script
sandbox, Lean's headers and retargeted libraries, `-O3`, ad-hoc signing in the simulator. What the app's
capabilities need comes from the manifest, and is checked against the capabilities it says it uses
(`uses`): generation refuses a manifest that uses `ble.*` with no Bluetooth usage text, say, instead of
the app crashing on its first Bluetooth call (`requirements`). And `uses` is checked against the app's
code: build-ios hands generation the C that Lean wrote for the app, and a capability named there whose
family `uses` does not list is refused too (`Manifest.callProblems`).

The app keeps every escape hatch: `info`, `entitlements`, `settings` and `testSettings` set any Info.plist
key, entitlement or build setting (over the generated ones), and `spec` is merged into the whole XcodeGen
spec last. An app package runs it from an executable of its own (`[[lean_exe]] name = "ios-project"`, whose
`main` is `Manifest.main`); framework/native/README.md has the details. -/

namespace LeanNativeShell
open Lean

/-- How the app's version reaches Info.plist. -/
inductive Version where
  /-- `CFBundleShortVersionString` and `CFBundleVersion`, written into Info.plist as they are. -/
  | fixed (short build : String)
  /-- `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` build settings, which Info.plist reads: a release
  sets them from its tag with xcodebuild arguments. -/
  | settings (marketing current : String)

/-- Where the iPad app runs on a Mac. -/
inductive Mac where
  /-- not on a Mac -/
  | none
  /-- the iPad app on Apple silicon Macs ("Designed for iPad"), with no Mac Catalyst build -/
  | designedForiPad
  /-- a Mac Catalyst build too, with the same bundle id as on iOS (one app, one iCloud container), ad-hoc
  signed to run locally; the UI tests build for it as well -/
  | catalyst

inductive Orientation where
  | portrait | portraitUpsideDown | landscapeLeft | landscapeRight

def Orientation.key : Orientation → String
  | .portrait => "UIInterfaceOrientationPortrait"
  | .portraitUpsideDown => "UIInterfaceOrientationPortraitUpsideDown"
  | .landscapeLeft => "UIInterfaceOrientationLandscapeLeft"
  | .landscapeRight => "UIInterfaceOrientationLandscapeRight"

/-- A background task's kind (`bgtask.schedule`'s `kind`, or `continued` for `bgtask.continue`), which
decides its `UIBackgroundModes` entry. A continued task's identifier is a wildcard
(`<bundle id>.<context>.*`) and asks for no background mode. -/
inductive TaskKind where
  | refresh | processing | continued

def TaskKind.mode : TaskKind → Option String
  | .refresh => some "fetch"
  | .processing => some "processing"
  | .continued => none

/-- What the Mac app may do from inside its App Sandbox, which the Mac App Store and TestFlight ask of every app. Its
files are then in a container of its own, and it opens no connection this does not give it. -/
structure Sandbox where
  /-- connections it makes (`com.apple.security.network.client`) -/
  outgoing : Bool := true
  /-- connections made to it (`com.apple.security.network.server`) -/
  incoming : Bool := false

/-- The app's UI-test target (Objective-C XCUITest), which alone compiles the framework's test kit. -/
structure UITests where
  /-- its sources, relative to the app's `ios/` directory -/
  sources : List String := ["UITests"]
  /-- default: the app's bundle id + `.uitests` -/
  bundleId : Option String := none

structure Manifest where
  /-- the Xcode project, target, scheme and product name -/
  name : String
  /-- `CFBundleDisplayName`, the name under the icon -/
  displayName : String
  bundleId : String
  /-- `DEVELOPMENT_TEAM`, signed automatically; none: ad-hoc in the simulator and on a Mac, unsigned for a
  device unless xcodebuild arguments sign it -/
  team : Option String := none
  version : Version := .fixed "0.1.0" "1"
  deploymentTarget : String := "17.0"
  xcodeVersion : String := "27.1"
  mac : Mac := .none
  /-- `UISupportedInterfaceOrientations` on iPhone, then `~ipad`; none: the system's default -/
  orientations : Option (List Orientation × List Orientation) := none
  /-- an asset catalog holding `AppIcon`, relative to `ios/` -/
  icon : Option String := none
  /-- files bundled as resources, relative to `ios/` -/
  resources : List String := []
  /-- App-owned native source files, relative to `ios/`. Useful for a staged port of an existing
  library; the generated Lean C and shared shell remain in the target. -/
  nativeSources : List String := []
  /-- App-owned Swift source files, relative to `ios/`: the app's bridge to a framework that has no
  Objective-C interface (docs/BRIDGES.md). They are compiled like `nativeSources`, and named in Info.plist
  (`LNSwiftSources`), which is how `ci/check-no-swift` and `leannative-release verify-app` know the Swift
  the app means to have: these files and the system's Swift libraries pass, any other Swift is refused. -/
  swiftSources : List String := []
  /-- the shell capabilities the app calls: names (`auth`) or families (`ble.*`) of `LeanNativeShell.capabilities` -/
  uses : List String := []
  /-- capability families the app calls without listing them in `uses`, on purpose: their requirements are
  not checked (native-demo calls `cloudkit.*` with no iCloud container, to show the shell's
  `missingEntitlement` answer) -/
  unlisted : List String := []
  /-- Info.plist usage texts, by key (`NSFaceIDUsageDescription`, …): what the system shows when it asks -/
  usage : List (String × String) := []
  /-- the identifiers the shell registers launch handlers for (`BGTaskSchedulerPermittedIdentifiers`), each
  with its kind; `UIBackgroundModes` follows from the kinds -/
  backgroundTasks : List (String × TaskKind) := []
  /-- Apple's push notifications (`push.*`): the `aps-environment` entitlement (`development` here; a
  distribution signing makes it `production`) and `remote-notification` among `UIBackgroundModes`, so a
  notice that carries `content-available` wakes the app. The App ID needs Push Notifications turned on at
  Apple, which automatic signing does not do. -/
  push : Bool := false
  /-- An app that keeps working on a Mac with its window closed (`mac.*`): a menu bar icon, start at login, and one
  window that closes and opens again. It puts the framework's AppKit bundle (framework/native/mac) into the Mac
  build's PlugIns, and needs `mac := .catalyst`. -/
  menuBar : Bool := false
  /-- The Mac build's App Sandbox; none: it has none, and neither TestFlight nor the App Store takes it. An iOS app is
  always in one, and none of this reaches it: the Mac build is signed with entitlements of its own
  (`macEntitlementsPlist`). -/
  macSandbox : Option Sandbox := none
  /-- `LSApplicationCategoryType` (`public.app-category.…`), which App Store Connect asks of a Mac app -/
  macCategory : Option String := none
  /-- iCloud containers for CloudKit (`com.apple.developer.icloud-container-identifiers`) -/
  iCloudContainers : List String := []
  /-- `keychain-access-groups`; none: the app's default group -/
  keychainGroups : List String := []
  uiTests : Option UITests := none
  /-- any other Info.plist keys, over the generated ones -/
  info : List (String × Json) := []
  /-- any other entitlements, over the generated ones -/
  entitlements : List (String × Json) := []
  /-- the Mac build's own entitlements, over the ones it shares with iOS; `null` takes one away (a Mac runs no app
  that claims, without Apple's signature, what only Apple's signature gives) -/
  macEntitlements : List (String × Json) := []
  /-- any other build settings of the app target, over the generated ones -/
  settings : List (String × Json) := []
  /-- any other build settings of the UI-test target, over the generated ones -/
  testSettings : List (String × Json) := []
  /-- merged into the whole XcodeGen spec last (objects key by key, anything else replaced) -/
  spec : Json := Json.mkObj []

/-- Where the generated spec points, all relative to the project root (the app's `ios/` directory) except
Lean's headers: build-ios passes them. -/
structure Paths where
  /-- framework/native -/
  native : String
  /-- the build directory: the printed shell, Lean's C, the retargeted libraries, Info.plist -/
  build : String := "build"
  /-- Lean's `include` directory -/
  leanInclude : String
  /-- whether the app links LeanCov's runtime (adds `-lleancpp` for Lean's `DoSyntax` specializations) -/
  leancov : Bool := false
  /-- whether Lean 4.38+ `libcadical.a` is present in `build/lib` (adds `-lcadical`) -/
  cadical : Bool := false
  /-- whether Lean 4.38+ `libcrypto.a` is present in `build/lib` (adds `-lcrypto`) -/
  crypto : Bool := false

/-- Objects merged key by key; anything else, the second wins. -/
partial def deepMerge (a b : Json) : Json :=
  match a.getObj?, b.getObj? with
  | .ok oa, .ok ob => ob.foldl (init := a) fun acc k v =>
      acc.setObjVal! k (match oa.get? k with | some w => deepMerge w v | none => v)
  | _, _ => b

def strs (xs : List String) : Json := Json.arr (xs.map Json.str).toArray

/-- `YES`/`NO`, as Xcode writes build settings. -/
def yes (b : Bool) : Json := if b then "YES" else "NO"

/-- The Info.plist key `swiftSources` are written under. -/
def swiftSourcesKey : String := "LNSwiftSources"

def Manifest.testBundleId (m : Manifest) (t : UITests) : String := t.bundleId.getD (m.bundleId ++ ".uitests")

def Manifest.infoPlist (m : Manifest) : Json :=
  let version := match m.version with
    | .fixed short build => [("CFBundleShortVersionString", Json.str short), ("CFBundleVersion", Json.str build)]
    | .settings _ _ => [("CFBundleShortVersionString", "$(MARKETING_VERSION)"), ("CFBundleVersion", "$(CURRENT_PROJECT_VERSION)")]
  let orientations := match m.orientations with
    | some (phone, pad) => [("UISupportedInterfaceOrientations", strs (phone.map (·.key))),
                            ("UISupportedInterfaceOrientations~ipad", strs (pad.map (·.key)))]
    | none => []
  let modes := m.backgroundTasks.foldl (fun acc (_, k) => match k.mode with
    | some mode => if acc.contains mode then acc else acc ++ [mode]
    | none => acc) []
  -- a notice wakes the app behind only with this mode, beside whatever the tasks ask for
  let modes := if m.push then modes ++ ["remote-notification"] else modes
  let tasks := (if modes.isEmpty then [] else [("UIBackgroundModes", strs modes)]) ++
    (if m.backgroundTasks.isEmpty then [] else [("BGTaskSchedulerPermittedIdentifiers", strs (m.backgroundTasks.map (·.1)))])
  let generated := Json.mkObj <|
    [("CFBundleDisplayName", Json.str m.displayName)] ++ version ++ [("UILaunchScreen", Json.mkObj [])] ++
    -- the shell's scene delegate (LeanNativeShell.h)
    [("UIApplicationSceneManifest", Json.mkObj [
        -- without it the system neither closes the app's window for it nor opens one
        ("UIApplicationSupportsMultipleScenes", Json.bool m.menuBar),
        ("UISceneConfigurations", Json.mkObj [("UIWindowSceneSessionRoleApplication", Json.arr #[Json.mkObj [
            ("UISceneConfigurationName", "Default"), ("UISceneDelegateClassName", "LNSceneDelegate")]])])])] ++
    orientations ++ m.usage.map (fun (k, v) => (k, Json.str v)) ++ tasks ++
    -- the Swift the app means to have, for the checks that otherwise refuse any (check-no-swift, verify-app)
    (if m.swiftSources.isEmpty then [] else [(swiftSourcesKey, strs m.swiftSources)]) ++
    (m.macCategory.toList.map fun c => ("LSApplicationCategoryType", Json.str c))
  deepMerge generated (Json.mkObj m.info)

def Manifest.entitlementsPlist (m : Manifest) : Json :=
  let icloud := if m.iCloudContainers.isEmpty then [] else
    [("com.apple.developer.icloud-container-identifiers", strs m.iCloudContainers),
     ("com.apple.developer.icloud-services", strs ["CloudKit"])]
  let keychain := if m.keychainGroups.isEmpty then [] else [("keychain-access-groups", strs m.keychainGroups)]
  let push := if m.push then [("aps-environment", Json.str "development")] else []
  deepMerge (Json.mkObj (icloud ++ keychain ++ push)) (Json.mkObj m.entitlements)

/-- Apple's push entitlement: its name on iOS, and on a Mac. -/
def apsKey : String := "aps-environment"
def macApsKey : String := "com.apple.developer.aps-environment"

/-- The Mac build's entitlements: the app's, push under the name it has on a Mac, the sandbox, and the manifest's own
for the Mac over them. -/
def Manifest.macEntitlementsPlist (m : Manifest) : Json :=
  let shared := match m.entitlementsPlist with
    | .obj o => o.toList.map fun (k, v) => (if k == apsKey then macApsKey else k, v)
    | _ => []
  let sandbox := match m.macSandbox with
    | some s => [("com.apple.security.app-sandbox", Json.bool true)] ++
        (if s.outgoing then [("com.apple.security.network.client", Json.bool true)] else []) ++
        (if s.incoming then [("com.apple.security.network.server", Json.bool true)] else [])
    | none => []
  let all := deepMerge (Json.mkObj (shared ++ sandbox)) (Json.mkObj m.macEntitlements)
  match all with
  | .obj o => Json.mkObj (o.toList.filter (!·.2.isNull))
  | j => j

/-- The Mac build is signed with a file of its own only when it says something else than iOS's. -/
def Manifest.ownMacEntitlements (m : Manifest) : Bool :=
  (m.mac matches .catalyst) && m.macEntitlementsPlist != m.entitlementsPlist

/-- The Mac build's entitlements file, in the build directory. XcodeGen writes one file for a target, iOS's, so
`Manifest.main` writes this one. -/
def Manifest.macEntitlementsFile (m : Manifest) : String := s!"{m.name}-mac.entitlements"

/-- Ad-hoc signed in the simulator: an unsigned app has no Keychain entitlement (errSecMissingEntitlement);
and arm64 only there, as Lean's retargeted libraries are. -/
def simulatorSettings : List (String × Json) :=
  [("CODE_SIGN_IDENTITY[sdk=iphonesimulator*]", "-"), ("CODE_SIGNING_REQUIRED[sdk=iphonesimulator*]", "NO"),
   ("EXCLUDED_ARCHS[sdk=iphonesimulator*]", "x86_64")]

/-- The hardened runtime, for a Mac app signed by a team that is to be shipped. Not ad hoc: that runtime loads only a
bundle of the app's own team, and an ad-hoc signature has none, so the menu bar's bundle would be refused. -/
def hardened (m : Manifest) : List (String × Json) :=
  if m.macSandbox.isSome && m.team.isSome then [("ENABLE_HARDENED_RUNTIME[sdk=macosx*]", yes true)] else []

def Manifest.appSettings (m : Manifest) (p : Paths) : Json :=
  let mac : List (String × Json) := match m.mac with
    | .none => [("SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD", yes false)]
    | .designedForiPad => [("SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD", yes true)]
    | .catalyst => [("SUPPORTS_MACCATALYST", yes true), ("DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER", yes false),
                    ("SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD", yes false)] ++
                   (if m.team.isNone then [("CODE_SIGN_IDENTITY[sdk=macosx*]", Json.str "-")] else []) ++
                   hardened m ++
                   (if m.ownMacEntitlements then [("CODE_SIGN_ENTITLEMENTS[sdk=macosx*]", Json.str s!"{p.build}/{m.macEntitlementsFile}")] else [])
  let team := match m.team with
    | some t => [("DEVELOPMENT_TEAM", Json.str t), ("CODE_SIGN_STYLE", "Automatic")]
    | none => []
  let version := match m.version with
    | .settings marketing current => [("MARKETING_VERSION", Json.str marketing), ("CURRENT_PROJECT_VERSION", Json.str current)]
    | .fixed _ _ => []
  let icon := if m.icon.isSome then [("ASSETCATALOG_COMPILER_APPICON_NAME", Json.str "AppIcon"),
    -- Xcode's constants for the catalog's names, which nothing here uses: in an app with a Swift source they are a
    -- Swift file of Xcode's own, compiled and not declared (check-no-swift)
    ("ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS", yes false)] else []
  let entitlements := if m.entitlementsPlist == Json.mkObj [] then []
    else [("CODE_SIGN_ENTITLEMENTS", Json.str s!"{p.build}/{m.name}.entitlements")]
  let ldflags :=
    ["-lLean", "-lStd", "-lInit"] ++
    (if p.leancov then ["-lleancpp"] else []) ++
    ["-lleanrt"] ++
    (if p.cadical then ["-lcadical"] else []) ++
    ["-luv", "-lgmp"] ++
    (if p.crypto then ["-lcrypto"] else []) ++
    ["-lc++"]
  deepMerge (Json.mkObj <|
    [("PRODUCT_BUNDLE_IDENTIFIER", Json.str m.bundleId), ("PRODUCT_NAME", Json.str m.name),
     ("GENERATE_INFOPLIST_FILE", yes false),
     ("HEADER_SEARCH_PATHS", strs [p.leanInclude, s!"$(PROJECT_DIR)/{p.native}/c"]),
     ("LIBRARY_SEARCH_PATHS", strs [s!"$(PROJECT_DIR)/{p.build}/lib"]),
     ("OTHER_LDFLAGS", strs ldflags),
     -- Lean's generated C at -O3 in every configuration, as Lean builds it
     ("GCC_OPTIMIZATION_LEVEL", "3"), ("DEAD_CODE_STRIPPING", yes true)] ++
    simulatorSettings ++ mac ++ team ++ version ++ icon ++ entitlements) (Json.mkObj m.settings)

def Manifest.testTarget (m : Manifest) (p : Paths) (t : UITests) : Json :=
  let mac : List (String × Json) := match m.mac with
    | .catalyst => [("SUPPORTS_MACCATALYST", yes true), ("SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD", yes false)] ++
                   (if m.team.isNone then [("CODE_SIGN_IDENTITY[sdk=macosx*]", Json.str "-")] else [])
    | _ => []
  let team : List (String × Json) := match m.team with
    | some tm => [("DEVELOPMENT_TEAM", Json.str tm), ("CODE_SIGN_STYLE", "Automatic")]
    | none => []
  Json.mkObj [
    ("type", "bundle.ui-testing"), ("platform", "iOS"),
    -- the framework's XCTest kit, in this target only: the app never links XCTest
    ("sources", Json.arr ((t.sources.map Json.str) ++
       [Json.mkObj [("path", Json.str s!"{p.native}/testkit"), ("name", "LeanNativeTestKit")]]).toArray),
    ("dependencies", Json.arr #[Json.mkObj [("target", Json.str m.name)]]),
    ("settings", Json.mkObj [("base", deepMerge (Json.mkObj <|
       [("PRODUCT_BUNDLE_IDENTIFIER", Json.str (m.testBundleId t)), ("GENERATE_INFOPLIST_FILE", yes true),
        ("TEST_TARGET_NAME", Json.str m.name)] ++ simulatorSettings ++ mac ++ team) (Json.mkObj m.testSettings))])]

/-- The XcodeGen spec. XcodeGen writes Info.plist and the entitlements into the build directory from it. -/
def Manifest.project (m : Manifest) (p : Paths) : Json :=
  let tests := m.uiTests.map fun t => (m.name ++ "UITests", t)
  let sources : List Json :=
    [Json.mkObj [("path", Json.str s!"{p.build}/native-shell"), ("name", "LeanNativeShell")],
     Json.mkObj [("path", Json.str s!"{p.native}/c"), ("name", "LeanNativeShim")],
     Json.mkObj [("path", Json.str s!"{p.build}/lean-c"), ("name", "LeanC"), ("compilerFlags", strs ["-w"])]] ++
    (m.nativeSources ++ m.swiftSources).map (fun s => Json.mkObj [("path", Json.str s)]) ++
    m.resources.map (fun r => Json.mkObj [("path", Json.str r), ("buildPhase", "resources")]) ++
    m.icon.toList.map (fun i => Json.mkObj [("path", Json.str i)])
  let entitlements := m.entitlementsPlist
  let app := Json.mkObj <|
    ([("type", "application"), ("platform", "iOS"), ("sources", Json.arr sources.toArray),
     ("info", Json.mkObj [("path", Json.str s!"{p.build}/Info.plist"), ("properties", m.infoPlist)]),
     ("settings", Json.mkObj [("base", m.appSettings p)])] : List (String × Json)) ++
    (if m.menuBar then
      -- XcodeGen's `macOS` filter of an iOS target is its Mac Catalyst build
      [("dependencies", Json.arr #[Json.mkObj [("target", "LNMenuBar"), ("platformFilter", "macOS"), ("embed", true), ("link", false),
        ("codeSign", true), ("copy", Json.mkObj [("destination", "plugins")])]])] else []) ++
    (if entitlements == Json.mkObj [] then [] else
      [("entitlements", Json.mkObj [("path", Json.str s!"{p.build}/{m.name}.entitlements"), ("properties", entitlements)])])
  let team : List (String × Json) := match m.team with
    | some t => [("DEVELOPMENT_TEAM", Json.str t), ("CODE_SIGN_STYLE", "Automatic")]
    | none => [("CODE_SIGN_IDENTITY", Json.str "-")]
  -- the bundle's version is the app's
  let (short, build) : Json × Json := match m.version with
    | .fixed short build => (short, build)
    | .settings _ _ => ("$(MARKETING_VERSION)", "$(CURRENT_PROJECT_VERSION)")
  let version : List (String × Json) := match m.version with
    | .fixed _ _ => []
    | .settings marketing current => [("MARKETING_VERSION", marketing), ("CURRENT_PROJECT_VERSION", current)]
  let menuBar := if !m.menuBar then [] else [("LNMenuBar", Json.mkObj [
    ("type", "bundle"), ("platform", "macOS"), ("deploymentTarget", "14.0"),
    ("sources", Json.arr #[Json.mkObj [("path", Json.str s!"{p.native}/mac"), ("name", "LNMenuBar")]]),
    ("info", Json.mkObj [("path", Json.str s!"{p.build}/LNMenuBar-Info.plist"), ("properties", Json.mkObj [("NSPrincipalClass", "LNMenuBar"),
      -- XcodeGen names no executable in a bundle's Info.plist, and who checks an app for a release looks there
      ("CFBundleExecutable", "$(EXECUTABLE_NAME)"), ("CFBundleShortVersionString", short), ("CFBundleVersion", build)])]),
    ("settings", Json.mkObj [("base", Json.mkObj ([("PRODUCT_BUNDLE_IDENTIFIER", Json.str (m.bundleId ++ ".menubar")), ("PRODUCT_NAME", "LNMenuBar"),
      ("SKIP_INSTALL", yes true), ("GENERATE_INFOPLIST_FILE", yes false)] ++ team ++ version ++ hardened m))])])]
  let targets := [(m.name, app)] ++ menuBar ++ tests.toList.map fun (n, t) => (n, m.testTarget p t)
  let scheme := Json.mkObj <|
    [("build", Json.mkObj [("targets", Json.mkObj <|
        [(m.name, Json.str "all")] ++ tests.toList.map fun (n, _) => (n, strs ["test"]))])] ++
    tests.toList.map fun (n, _) => ("test", Json.mkObj [("config", "Debug"), ("targets", strs [n])])
  deepMerge (Json.mkObj [
    ("name", Json.str m.name),
    ("options", Json.mkObj [("deploymentTarget", Json.mkObj [("iOS", Json.str m.deploymentTarget)]),
                            ("xcodeVersion", Json.str m.xcodeVersion)]),
    ("settings", Json.mkObj [("base", Json.mkObj [
        ("IPHONEOS_DEPLOYMENT_TARGET", Json.str m.deploymentTarget),
        ("CLANG_ENABLE_OBJC_ARC", yes true), ("ENABLE_USER_SCRIPT_SANDBOXING", yes true)])]),
    ("targets", Json.mkObj targets),
    ("schemes", Json.mkObj [(m.name, scheme)])]) m.spec

/-! ## What the capabilities need -/

def nonEmptyStr (j : Json) (key : String) : Bool :=
  match j.getObjValAs? String key with
  | .ok s => !s.trimAscii.isEmpty
  | .error _ => false

def strList (j : Json) (key : String) : List String :=
  match j.getObjValAs? (Array String) key with
  | .ok a => a.toList
  | .error _ => []

/-- What each capability family needs before the app may call it, read from the Info.plist and entitlements
the manifest generates (so a key set through `info` or `entitlements` counts): the problems, each naming
the missing key. A family not listed (`keychain.*`, `http.get`, …) needs nothing. -/
def requirements : List (String × (Json → Json → List String)) := [
  -- LocalAuthentication ends the app at its first Face ID prompt without it
  ("auth", fun info _ =>
    if nonEmptyStr info "NSFaceIDUsageDescription" then []
    else ["uses auth, but Info.plist has no NSFaceIDUsageDescription (a usage text)"]),
  -- CoreBluetooth ends the app at its first use without it
  ("ble", fun info _ =>
    if nonEmptyStr info "NSBluetoothAlwaysUsageDescription" then []
    else ["uses ble.*, but Info.plist has no NSBluetoothAlwaysUsageDescription (a usage text)"]),
  -- the shell registers a launch handler per identifier; BGTaskScheduler refuses any other one, and a
  -- task kind without its background mode
  ("bgtask", fun info _ =>
    let ids := strList info "BGTaskSchedulerPermittedIdentifiers"
    let modes := strList info "UIBackgroundModes"
    (if ids.isEmpty then ["uses bgtask.*, but Info.plist has no BGTaskSchedulerPermittedIdentifiers (backgroundTasks)"] else []) ++
    -- a wildcard identifier is a continued task's, which needs no background mode
    (if modes.contains "fetch" || modes.contains "processing" || ids.all (·.endsWith ".*") then []
     else ["uses bgtask.*, but Info.plist's UIBackgroundModes has neither fetch nor processing (backgroundTasks)"])),
  -- CloudKit traps on a missing entitlement (the shell answers missingEntitlement instead, at run time)
  ("cloudkit", fun _ ent =>
    (if (strList ent "com.apple.developer.icloud-services").contains "CloudKit" then []
     else ["uses cloudkit.*, but the entitlements' com.apple.developer.icloud-services has no CloudKit (iCloudContainers)"]) ++
    (if (strList ent "com.apple.developer.icloud-container-identifiers").isEmpty
     then ["uses cloudkit.*, but the entitlements have no com.apple.developer.icloud-container-identifiers (iCloudContainers)"]
     else [])),
  -- Apple refuses a token to an app without the entitlement (the shell answers missingEntitlement), and a
  -- notice wakes no app that lacks the mode
  ("push", fun info ent =>
    (if nonEmptyStr ent "aps-environment" || nonEmptyStr ent "com.apple.developer.aps-environment" then []
     else ["uses push.*, but the entitlements have no aps-environment (push := true)"]) ++
    (if (strList info "UIBackgroundModes").contains "remote-notification" then []
     else ["uses push.*, but Info.plist's UIBackgroundModes has no remote-notification (push := true)"])),
  ("mac", fun info _ =>
    if ((info.getObjValD "UIApplicationSceneManifest").getObjValAs? Bool "UIApplicationSupportsMultipleScenes").toOption == some true then []
    else ["uses mac.*, but the app has no menu bar bundle and cannot open its window again (menuBar := true)"])]

/-- `ble.connect` and `ble.*` are both family `ble`. -/
def family (use : String) : String := (use.splitOn ".").headD use

/-- A use names a capability of the shell, or a family (`ble.*`) that has one. -/
def known (use : String) : Bool :=
  if use.endsWith ".*" then capabilities.any (family ·.name == family use)
  else capabilities.any (·.name == use)

/-- What a capability needs of the Mac build's sandbox, when it has one: the sandbox refuses it at run time, with an
error that does not say so. -/
def sandboxProblems (families : List String) (mac : Json) : List String :=
  let has (k : String) : Bool := (mac.getObjValAs? Bool k).toOption == some true
  if !has "com.apple.security.app-sandbox" then [] else
  (["http", "cloudkit"].filter families.contains).flatMap (fun f =>
    if has "com.apple.security.network.client" then [] else
    [s!"uses {f}.*, but the Mac's sandbox lets nothing out: com.apple.security.network.client (macSandbox's outgoing)"]) ++
  (if families.contains "ble" && !has "com.apple.security.device.bluetooth"
    then ["uses ble.*, but the Mac's sandbox has no com.apple.security.device.bluetooth (macEntitlements)"] else [])

def Manifest.problems (m : Manifest) : List String :=
  let ident (s : String) := !s.isEmpty && s.all fun c => c.isAlphanum || c == '_' || c == '-'
  let info := m.infoPlist
  let ent := m.entitlementsPlist
  let families := m.uses.map family |>.eraseDups
  (if ident m.name then [] else [s!"name {repr m.name}: letters, digits, _ and - only"]) ++
  (if m.bundleId.contains '.' then [] else [s!"bundleId {repr m.bundleId}: a reverse-DNS identifier"]) ++
  (m.uses.filter (!known ·) |>.map fun u => s!"uses {u}: the shell has no such capability (LeanNativeShell.capabilities)") ++
  (m.unlisted.filter (!known ·) |>.map fun u => s!"unlisted {u}: the shell has no such capability (LeanNativeShell.capabilities)") ++
  (m.backgroundTasks.filter (·.1.isEmpty) |>.map fun _ => "backgroundTasks: an empty identifier") ++
  (if m.menuBar && !(m.mac matches .catalyst) then ["menuBar: only a Mac Catalyst app has one (mac := .catalyst)"] else []) ++
  (if m.macSandbox.isSome && !(m.mac matches .catalyst) then ["macSandbox: only a Mac Catalyst app has one (mac := .catalyst)"] else []) ++
  (match m.macCategory with
    | some c => if c.startsWith "public.app-category." then [] else [s!"macCategory {repr c}: one of Apple's, public.app-category.…"]
    | none => []) ++
  sandboxProblems families m.macEntitlementsPlist ++
  -- Swift is declared, a file at a time: a directory or a `.swift` among the other sources would be Swift
  -- the checks were not told of
  (m.nativeSources.filter (·.endsWith ".swift") |>.map fun s =>
    s!"nativeSources {s}: a Swift file is listed in swiftSources, which declares it to the no-Swift checks") ++
  (m.swiftSources.filter (!·.endsWith ".swift") |>.map fun s => s!"swiftSources {s}: a .swift file, by name") ++
  (requirements.filter (families.contains ·.1) |>.flatMap fun (_, need) => need info ent)

/-! ## What the app's code calls

`uses` is checked against the capabilities the app's code names. Every call to the shell names its
capability as a string (`{ capability := "ble.connect", … }` in the typed clients, the name passed to a
command in an app's own code), and Lean writes a string literal into the C as it is, in quotes: so the C
that Lean generated for the app's import closure (build-ios's `build/lean-c`, the C the app is built from)
names every capability the app can call. A capability the app imports but never calls is found too: that
asks for one entry too many in `uses`, never one too few. -/

/-- A use covers a capability: its name, or its family (`ble.*`). `auth` covers `auth.end`, as it selects
it (`selects`): the typed client that asks for an authentication is the one that ends a kept one, so every
app that imports it names both, and one that lists `auth` alone is not refused for that. -/
def covers (use cap : String) : Bool :=
  use == cap || (use.endsWith ".*" && family use == family cap) || (use == "auth" && cap == "auth.end")

/-- Unquoted exact C string literals in `src`, ignoring `//` and `/* */` comments and char literals. -/
private def cStringLiterals (src : String) : Std.HashSet String := Id.run do
  let bytes := src.toUTF8
  let n := bytes.size
  let mut out : Std.HashSet String := {}
  let mut i : Nat := 0
  let readEscaped (start : Nat) (quote : UInt8) : Option String × Nat := Id.run do
    let mut k := start
    let mut buf := ByteArray.empty
    let mut esc := false
    let mut unescaped := true
    while k < n do
      let b := bytes.get! k
      k := k + 1
      if esc then
        esc := false
        unescaped := false
      else if b == 92 then -- '\\'
        esc := true
        unescaped := false
      else if b == quote then
        if unescaped && quote == 34 then
          return (String.fromUTF8? buf, k)
        else
          return (none, k)
      else if b == 10 then -- '\n'
        return (none, k)
      else if quote == 34 && unescaped then
        buf := buf.push b
    return (none, k)
  while i < n do
    let b := bytes.get! i
    if b == 47 && i + 1 < n && bytes.get! (i + 1) == 47 then -- "//"
      i := i + 2
      while i < n && bytes.get! i != 10 do i := i + 1
    else if b == 47 && i + 1 < n && bytes.get! (i + 1) == 42 then -- "/*"
      i := i + 2
      while i + 1 < n && !(bytes.get! i == 42 && bytes.get! (i + 1) == 47) do i := i + 1
      i := min n (i + 2)
    else if b == 34 || b == 39 then -- '"' or '\''
      let (lit?, next) := readEscaped (i + 1) b
      if let some lit := lit? then
        if !lit.isEmpty then out := out.insert lit
      i := next
    else
      i := i + 1
  return out

/-- The shell's capabilities named, as string literals, in the C of `sources` (file name, text): each with
the first file that names it. -/
def calledIn (sources : List (String × String)) : List (String × String) :=
  let parsed := sources.map fun (file, text) => (file, cStringLiterals text)
  capabilities.filterMap fun c =>
    (parsed.find? (·.2.contains c.name)).map fun (file, _) => (c.name, file)

/-- The calls that `uses` (or `unlisted`) does not cover, one problem per family, naming a capability and
the file it is in. -/
def Manifest.callProblems (m : Manifest) (calls : List (String × String)) : List String :=
  let missing := calls.filter fun (c, _) => !(m.uses ++ m.unlisted).any (covers · c)
  let fams := missing.foldl (fun acc (c, f) => if acc.any (family ·.1 == family c) then acc else acc ++ [(c, f)]) []
  fams.map fun (c, f) =>
    s!"the app calls {c} ({f}), but uses lists neither {c} nor {family c}.* (or unlisted, to call it on purpose without its requirements)"

/-- The entries of `uses` that no call covers: warnings, as a family the code reaches only in a way the C
does not show (a name built at run time) is still needed. -/
def Manifest.unusedUses (m : Manifest) (calls : List (String × String)) : List String :=
  m.uses.filter fun u => !calls.any fun (c, _) => covers u c

/-- The `.c` files of a directory (build-ios's `build/lean-c`), as (file name, text). -/
def readC (dir : System.FilePath) : IO (List (String × String)) := do
  let entries ← dir.readDir
  let cs := entries.toList.filter (·.path.extension == some "c") |>.map (·.path)
  cs.mapM fun f => return ((f.fileName.getD f.toString), ← IO.FS.readFile f)

/-- JSON with every object's keys in ascending order, one entry per line: XcodeGen keeps the spec's order
(targets, so the project's target list), and Lean's own printer writes keys in descending order. -/
partial def render (indent : String := "") : Json → String
  | .obj o =>
    let inner := indent ++ "  "
    if o.isEmpty then "{}" else
    "{\n" ++ ",\n".intercalate (o.toList.map fun (k, v) => inner ++ (Json.str k).compress ++ ": " ++ render inner v) ++
      "\n" ++ indent ++ "}"
  | .arr a =>
    let inner := indent ++ "  "
    if a.isEmpty then "[]" else
    "[\n" ++ ",\n".intercalate (a.toList.map fun v => inner ++ render inner v) ++ "\n" ++ indent ++ "]"
  | j => j.compress

/-- JSON as a property list's XML: strings, booleans, whole numbers, arrays and dictionaries, which is what an
entitlement is. -/
partial def plistValue (indent : String) : Json → Except String String
  | .str s => .ok s!"{indent}<string>{escape s}</string>"
  | .bool b => .ok s!"{indent}<{if b then "true" else "false"}/>"
  | .num n => if n.exponent == 0 then .ok s!"{indent}<integer>{n.mantissa}</integer>" else .error s!"{n} is not a whole number"
  | .null => .error "a property list has no null"
  | .arr a => do
    let inner ← a.toList.mapM (plistValue (indent ++ "  "))
    return "\n".intercalate ([indent ++ "<array>"] ++ inner ++ [indent ++ "</array>"])
  | .obj o => do
    let inner ← o.toList.mapM fun (k, v) => do return s!"{indent}  <key>{escape k}</key>\n{← plistValue (indent ++ "  ") v}"
    return "\n".intercalate ([indent ++ "<dict>"] ++ inner ++ [indent ++ "</dict>"])
where
  escape (s : String) : String := ((s.replace "&" "&amp;").replace "<" "&lt;").replace ">" "&gt;"

def plist (j : Json) : Except String String := do
  return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n" ++
    "<plist version=\"1.0\">\n" ++ (← plistValue "" j) ++ "\n</plist>\n"

/-- The spec as XcodeGen reads it (JSON), or the manifest's problems. -/
def Manifest.generate (m : Manifest) (p : Paths) : Except (List String) String :=
  match m.problems with
  | [] => .ok (render "" (m.project p) ++ "\n")
  | ps => .error ps

/-- An app's `ios-project` executable:
`lake exe ios-project <spec> --native <dir> --build <dir> --lean-include <dir> [--lean-c <dir>]` writes the
spec (build-ios runs it), or prints the manifest's problems and fails. With `--lean-c` (the app's generated C;
build-ios passes it) it also fails on a capability the C names that `uses` does not cover, and warns about an
entry of `uses` that nothing in the C covers. The file is left alone when its text is unchanged. -/
def Manifest.main (m : Manifest) (args : List String) : IO UInt32 := do
  let usage := "usage: ios-project <spec.json> --native <dir> --build <dir> --lean-include <dir> [--lean-c <dir>]"
  let rec flags : List String → Except String (List (String × String))
    | [] => .ok []
    | f :: v :: rest => if f.startsWith "--" then (((f.drop 2).toString, v) :: ·) <$> flags rest else .error usage
    | _ => .error usage
  let (out :: rest) := args | IO.eprintln usage; return 2
  let .ok fs := flags rest | IO.eprintln usage; return 2
  let get k := (fs.lookup k)
  let (some native, some leanInclude) := (get "native", get "lean-include") | IO.eprintln usage; return 2
  let cSources? ← match get "lean-c" with
    | some dir => some <$> readC dir
    | none => pure none
  let hasLeancov := match cSources? with
    | some cs => cs.any (·.1 == "leancov_rt.c")
    | none => false
  let outDir := (System.FilePath.mk out).parent.getD "."
  let buildDir := (get "build").getD "build"
  let hasLib (libName : String) : IO Bool := do
    if ← (outDir / "lib" / libName).pathExists then return true
    return ← (System.FilePath.mk buildDir / "lib" / libName).pathExists
  let hasCadical ← hasLib "libcadical.a"
  let hasCrypto ← hasLib "libcrypto.a"
  match m.generate {
      native, leanInclude, build := buildDir,
      leancov := hasLeancov, cadical := hasCadical, crypto := hasCrypto } with
  | .error ps =>
    for p in ps do IO.eprintln s!"{m.name} manifest: {p}"
    return 1
  | .ok text =>
    -- with the app's C (build-ios passes it), `uses` is checked against what the code calls
    if let some cs := cSources? then
      let calls := calledIn cs
      let ps := m.callProblems calls
      for p in ps do IO.eprintln s!"{m.name} manifest: {p}"
      if !ps.isEmpty then return 1
      for u in m.unusedUses calls do
        IO.eprintln s!"{m.name} manifest: warning: uses lists {u}, but the app's C names no such capability"
    let dir := (System.FilePath.mk out).parent.getD "."
    IO.FS.createDirAll dir
    let put (path : System.FilePath) (text : String) : IO Unit := do
      let old ← (try IO.FS.readFile path catch _ => pure "")
      if old != text then IO.FS.writeFile path text
    put out text
    if m.ownMacEntitlements then
      match plist m.macEntitlementsPlist with
      | .ok text => put (dir / m.macEntitlementsFile) text
      | .error e => IO.eprintln s!"{m.name} manifest: the Mac's entitlements: {e}"; return 1
    -- leannative-shell printed every capability into native-shell/ beside the spec (or under --build); strip
    -- LNCapabilities.m to only `uses` ++ `unlisted` (none at all when both are empty) so pure-UI apps do not
    -- link unused system frameworks.
    let buildDir := (get "build").getD "build"
    let caps? ← do
      let beside := (System.FilePath.mk out).parent.map (· / "native-shell" / "LNCapabilities.m")
      let underBuild := System.FilePath.mk buildDir / "native-shell" / "LNCapabilities.m"
      match beside with
      | some p => if ← p.pathExists then pure (some p) else if ← underBuild.pathExists then pure (some underBuild) else pure (some p)
      | none => pure (some underBuild)
    if let some caps := caps? then
      unless ← caps.pathExists do
        IO.eprintln s!"{m.name} manifest: no {caps}: run `lake exe leannative-shell {caps.parent.getD "."}` first (ios_lean_sources.sh does), so the shell has only the capabilities `uses` lists"
        return 1
      let text := file (shellHeader "LNCapabilities.m") (capsFileFor (some (m.uses ++ m.unlisted)))
      let old ← (try IO.FS.readFile caps catch _ => pure "")
      if old != text then IO.FS.writeFile caps text
    return 0

end LeanNativeShell
