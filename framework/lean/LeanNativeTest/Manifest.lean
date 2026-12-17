import LeanNativeShell.Manifest
import LeanNativeShell.Silo
import LeanNativeShell.App

/-! # The app manifest: what generation refuses, and what it writes

Each capability family that needs an Info.plist key or an entitlement (`LeanNativeShell.requirements`) is refused
without it, with the key named, and accepted with it, whether it comes from the manifest's own field or
from the `info` / `entitlements` escape hatches; a family that needs nothing is accepted bare. Then the
spec: the shell's wiring, the derived background modes, the Mac variants, and the escape hatches over the
generated values. -/

open Lean LeanNativeShell

initialize failures : IO.Ref Nat ← IO.mkRef 0

def check (name : String) (ok : Bool) (why : String := "") : IO Unit := do
  if ok then IO.println s!"ok   {name}"
  else IO.println s!"FAIL {name}{if why.isEmpty then "" else s!": {why}"}"; failures.modify (· + 1)

def base : Manifest := { name := "App", displayName := "App", bundleId := "com.example.app" }

def paths : Paths := { native := "../fw/native", leanInclude := "/lean/include" }

/-- Refused, with every problem naming `key`. -/
def refused (name : String) (m : Manifest) (key : String) : IO Unit :=
  match m.generate paths with
  | .ok _ => check name false s!"generated, but {key} is missing"
  | .error ps => check name (ps.any (·.contains key)) s!"no problem names {key}: {ps}"

def accepted (name : String) (m : Manifest) : IO Unit :=
  match m.generate paths with
  | .ok _ => check name true
  | .error ps => check name false s!"{ps}"

def at? (j : Json) (keys : List String) : Option Json :=
  keys.foldlM (fun j k => (j.getObjVal? k).toOption) j

def is (j : Json) (keys : List String) (v : Json) : Bool := at? j keys == some v

def main : IO UInt32 := do
  -- auth
  refused "auth without a Face ID text" { base with uses := ["auth"] } "NSFaceIDUsageDescription"
  accepted "auth with one" { base with uses := ["auth"], usage := [("NSFaceIDUsageDescription", "Pay.")] }
  refused "auth with a blank one" { base with uses := ["auth"], usage := [("NSFaceIDUsageDescription", "  ")] }
    "NSFaceIDUsageDescription"
  -- ble
  refused "ble.* without a Bluetooth text" { base with uses := ["ble.*"] } "NSBluetoothAlwaysUsageDescription"
  refused "ble.connect alone without one" { base with uses := ["ble.connect"] } "NSBluetoothAlwaysUsageDescription"
  accepted "ble.* with one, through info" { base with
    uses := ["ble.*"], info := [("NSBluetoothAlwaysUsageDescription", "Talks to your signer.")] }
  -- bgtask
  refused "bgtask.* without identifiers" { base with uses := ["bgtask.*"] } "BGTaskSchedulerPermittedIdentifiers"
  refused "bgtask.* without background modes" { base with
    uses := ["bgtask.*"], info := [("BGTaskSchedulerPermittedIdentifiers", toJson ["com.example.app.refresh"])] } "UIBackgroundModes"
  refused "bgtask.* with its modes taken away" { base with
    uses := ["bgtask.*"], backgroundTasks := [("com.example.app.refresh", .refresh)], info := [("UIBackgroundModes", toJson ([] : List String))] }
    "UIBackgroundModes"
  accepted "bgtask.* with tasks" { base with uses := ["bgtask.*"], backgroundTasks := [("com.example.app.refresh", .refresh)] }
  -- a continued task: a wildcard identifier, and no background mode of its own
  accepted "bgtask.* with a continued task alone" { base with uses := ["bgtask.*"], backgroundTasks := [("com.example.app.work.*", .continued)] }
  accepted "bgtask.* with a refresh and a continued task" { base with
    uses := ["bgtask.*"], backgroundTasks := [("com.example.app.refresh", .refresh), ("com.example.app.work.*", .continued)] }
  refused "bgtask.* with a plain identifier and no mode beside a continued task" { base with
    uses := ["bgtask.*"], info := [("BGTaskSchedulerPermittedIdentifiers", toJson ["com.example.app.refresh", "com.example.app.work.*"])] } "UIBackgroundModes"
  -- cloudkit
  refused "cloudkit.* without a container" { base with uses := ["cloudkit.*"] } "com.apple.developer.icloud-container-identifiers"
  refused "cloudkit.* without the CloudKit service" { base with
    uses := ["cloudkit.*"], entitlements := [("com.apple.developer.icloud-container-identifiers", toJson ["iCloud.com.example.app"])] }
    "com.apple.developer.icloud-services"
  accepted "cloudkit.* with a container" { base with uses := ["cloudkit.*"], iCloudContainers := ["iCloud.com.example.app"] }
  -- push: the entitlement and the background mode, both from the one field
  refused "push.* without the field" { base with uses := ["push.*"] } "aps-environment"
  refused "push.* with the entitlement by hand and no mode" { base with uses := ["push.*"], entitlements := [("aps-environment", "development")] }
    "remote-notification"
  accepted "push.* with the field" { base with uses := ["push.*"], push := true }
  let pushed : Manifest := { base with uses := ["push.*", "bgtask.*"], push := true, backgroundTasks := [("com.example.app.refresh", .refresh)] }
  check "push: the entitlement, and its mode beside the tasks'" (
    (pushed.entitlementsPlist.getObjValAs? String "aps-environment").toOption == some "development" &&
    strList pushed.infoPlist "UIBackgroundModes" == ["fetch", "remote-notification"])
  let pushAlone : Manifest := { base with uses := ["push.*"], push := true }
  check "push alone: its mode, and no task identifiers" (strList pushAlone.infoPlist "UIBackgroundModes" == ["remote-notification"] &&
    (pushAlone.infoPlist.getObjVal? "BGTaskSchedulerPermittedIdentifiers").toOption.isNone)
  check "no push: no entitlement and no mode" ((base.entitlementsPlist.getObjVal? "aps-environment").toOption.isNone &&
    (base.infoPlist.getObjVal? "UIBackgroundModes").toOption.isNone)
  -- families that need nothing, and names the shell does not have
  accepted "keychain, http, clipboard, open: nothing needed" { base with
    uses := ["keychain.*", "http.get", "clipboard.*", "open", "documents", "paths"] }
  -- auth.end is of auth's family: the same usage text
  refused "auth.end without a Face ID text" { base with uses := ["auth", "auth.end"] } "NSFaceIDUsageDescription"
  accepted "auth.* with one" { base with uses := ["auth.*"], usage := [("NSFaceIDUsageDescription", "Pay.")] }
  refused "an unknown capability" { base with uses := ["camera.scan"] } "camera.scan"
  refused "an unknown family" { base with uses := ["nfc.*"] } "nfc.*"
  refused "a name with a space" { base with name := "My App" } "name"
  refused "every problem at once" { base with uses := ["auth", "ble.*"] } "NSBluetoothAlwaysUsageDescription"

  -- what the app's code calls (#24): Lean's C names a capability as a string literal, in quotes
  let c (file text : String) : String × String := (file, text)
  let demo := [c "App_Probes.c" "x = lean_mk_string_unchecked(\"ble.connect\", 11, 11);",
               c "App_Main.c" "static const char l_k[] = \"keychain.get\"; y = \"authenticationFailure\";",
               c "App_Cloud.c" "z = lean_mk_string_unchecked(\"cloudkit.account\", 16, 16);"]
  let calls := calledIn demo
  check "calls: each name the C quotes, with its file" (calls == [("keychain.get", "App_Main.c"),
    ("ble.connect", "App_Probes.c"), ("cloudkit.account", "App_Cloud.c")]) s!"{calls}"
  check "calls: a longer literal is not a call" (!(calls.any (·.1 == "auth")))
  check "calls: a name outside quotes is not a call" ((calledIn [c "A.c" "// ble.close keychain.get"]).isEmpty)
  check "calls: a quoted name inside comments or escaped inside another string is not a call"
    ((calledIn [c "A.c" "// \"auth\"\n/* \"open\" */\nchar *x = \"foo\\\"device\\\"bar\";"]).isEmpty)
  let ok : Manifest := { base with uses := ["keychain.*", "ble.connect"], unlisted := ["cloudkit.*"] }
  check "calls: covered by a family, a name and unlisted" (ok.callProblems calls).isEmpty s!"{ok.callProblems calls}"
  let missing := { ok with unlisted := [] }.callProblems calls
  check "calls: a family the app calls but does not list is refused, naming the capability and file"
    (missing.length == 1 && missing.any (fun p => p.contains "cloudkit.account" && p.contains "App_Cloud.c"))
    s!"{missing}"
  let twoBle := calledIn [c "A.c" "\"ble.connect\" \"ble.close\""]
  check "calls: one problem per family" (({ base with uses := [] }.callProblems twoBle).length == 1)
  check "calls: a name does not cover its family" (({ base with uses := ["ble.connect"] }.callProblems twoBle).any (·.contains "ble.close"))
  check "unused: an entry no call covers" ({ ok with uses := ok.uses ++ ["clipboard.*", "auth"] }.unusedUses calls == ["clipboard.*", "auth"])
  check "unused: none when every entry is called" (ok.unusedUses calls).isEmpty
  refused "an unknown unlisted capability" { base with unlisted := ["nfc.*"] } "nfc.*"

  -- the spec
  let m : Manifest := { base with
    mac := .catalyst, uses := ["bgtask.*"], team := some "TEAM123", version := .settings "1.2.3" "45",
    orientations := some ([.portrait], [.portrait, .landscapeLeft]), icon := some "Assets.xcassets",
    resources := ["../docs/a.html"], uiTests := some {},
    backgroundTasks := [("r1", .refresh), ("p1", .processing), ("r2", .refresh)],
    iCloudContainers := ["iCloud.com.example.app"], keychainGroups := ["$(AppIdentifierPrefix)com.example.app"],
    info := [("ITSAppUsesNonExemptEncryption", false), ("CFBundleDisplayName", "Shown")],
    settings := [("GCC_OPTIMIZATION_LEVEL", "s"), ("OTHER_CFLAGS", toJson ["-DAPP"])],
    testSettings := [("TEST_FLAG", "YES")],
    spec := Json.mkObj [("options", Json.mkObj [("createIntermediateGroups", true)])] }
  let p := m.project paths
  let app := ["targets", "App"]
  let set := app ++ ["settings", "base"]
  let info := app ++ ["info", "properties"]
  check "the shell's sources" (at? p (app ++ ["sources"]) == some (Json.arr #[
    Json.mkObj [("path", "build/native-shell"), ("name", "LeanNativeShell")],
    Json.mkObj [("path", "../fw/native/c"), ("name", "LeanNativeShim")],
    Json.mkObj [("path", "build/lean-c"), ("name", "LeanC"), ("compilerFlags", toJson ["-w"])],
    Json.mkObj [("path", "../docs/a.html"), ("buildPhase", "resources")],
    Json.mkObj [("path", "Assets.xcassets")]]))
  check "the scene delegate" (is p (info ++ ["UIApplicationSceneManifest", "UISceneConfigurations"])
    (Json.mkObj [("UIWindowSceneSessionRoleApplication", Json.arr #[Json.mkObj [
      ("UISceneConfigurationName", "Default"), ("UISceneDelegateClassName", "LNSceneDelegate")]])]))
  check "ARC and the script sandbox" (is p ["settings", "base", "CLANG_ENABLE_OBJC_ARC"] "YES"
    && is p ["settings", "base", "ENABLE_USER_SCRIPT_SANDBOXING"] "YES")
  check "Lean's headers and the shim's" (is p (set ++ ["HEADER_SEARCH_PATHS"]) (toJson ["/lean/include", "$(PROJECT_DIR)/../fw/native/c"]))
  check "background modes from the kinds, once each" (is p (info ++ ["UIBackgroundModes"]) (toJson ["fetch", "processing"]))
  check "the identifiers in order" (is p (info ++ ["BGTaskSchedulerPermittedIdentifiers"]) (toJson ["r1", "p1", "r2"]))
  check "versions from settings" (is p (info ++ ["CFBundleShortVersionString"]) "$(MARKETING_VERSION)"
    && is p (set ++ ["MARKETING_VERSION"]) "1.2.3" && is p (set ++ ["CURRENT_PROJECT_VERSION"]) "45")
  check "orientations" (is p (info ++ ["UISupportedInterfaceOrientations~ipad"])
    (toJson ["UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft"]))
  check "team, signed automatically" (is p (set ++ ["DEVELOPMENT_TEAM"]) "TEAM123" && is p (set ++ ["CODE_SIGN_STYLE"]) "Automatic")
  check "the icon" (is p (set ++ ["ASSETCATALOG_COMPILER_APPICON_NAME"]) "AppIcon")
  check "the icon's catalog makes no source of Xcode's own" (is p (set ++ ["ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS"]) "NO")
  check "Mac Catalyst, both targets" (is p (set ++ ["SUPPORTS_MACCATALYST"]) "YES"
    && is p ["targets", "AppUITests", "settings", "base", "SUPPORTS_MACCATALYST"] "YES")
  check "entitlements: iCloud and keychain groups" (is p (app ++ ["entitlements", "properties", "com.apple.developer.icloud-services"]) (toJson ["CloudKit"])
    && is p (app ++ ["entitlements", "properties", "keychain-access-groups"]) (toJson ["$(AppIdentifierPrefix)com.example.app"])
    && is p (set ++ ["CODE_SIGN_ENTITLEMENTS"]) "build/App.entitlements")
  check "info over the generated keys" (is p (info ++ ["CFBundleDisplayName"]) "Shown"
    && is p (info ++ ["ITSAppUsesNonExemptEncryption"]) false)
  check "settings over the generated ones" (is p (set ++ ["GCC_OPTIMIZATION_LEVEL"]) "s" && is p (set ++ ["OTHER_CFLAGS"]) (toJson ["-DAPP"]))
  check "test settings" (is p ["targets", "AppUITests", "settings", "base", "TEST_FLAG"] "YES"
    && is p ["targets", "AppUITests", "settings", "base", "PRODUCT_BUNDLE_IDENTIFIER"] "com.example.app.uitests")
  check "the test kit in the test target only" ((at? p ["targets", "AppUITests", "sources"]).any (·.compress.contains "LeanNativeTestKit")
    && !((at? p (app ++ ["sources"])).any (·.compress.contains "testkit")))
  check "spec merged last, the rest kept" (is p ["options", "createIntermediateGroups"] true && is p ["options", "xcodeVersion"] "27.1")
  check "the scheme tests the UI tests" (is p ["schemes", "App", "test", "targets"] (toJson ["AppUITests"]))
  let plain := base.project paths
  check "no Mac: not Designed for iPad either" (is plain ["targets", "App", "settings", "base", "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD"] "NO"
    && at? plain ["targets", "App", "settings", "base", "SUPPORTS_MACCATALYST"] == none)
  check "Designed for iPad" (is ({ base with mac := .designedForiPad }.project paths)
    ["targets", "App", "settings", "base", "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD"] "YES")
  check "no entitlements, no entitlements file" (at? plain ["targets", "App", "entitlements"] == none
    && at? plain ["targets", "App", "settings", "base", "CODE_SIGN_ENTITLEMENTS"] == none)
  check "fixed versions in Info.plist" (is plain ["targets", "App", "info", "properties", "CFBundleVersion"] "1")
  check "no UI tests, no test target" (at? plain ["targets", "AppUITests"] == none
    && at? plain ["schemes", "App", "test"] == none)
  -- Swift: declared a file at a time, compiled with the other sources and named in Info.plist for the checks
  refused "a Swift file among nativeSources" { base with nativeSources := ["Bridge.swift"] } "swiftSources"
  refused "swiftSources that is not a .swift file" { base with swiftSources := ["Bridges"] } "swiftSources Bridges"
  let swift : Manifest := { base with nativeSources := ["Port.m"], swiftSources := ["Bridge.swift", "Bridges/LLM.swift"] }
  accepted "swiftSources beside nativeSources" swift
  let sp := swift.project paths
  check "Swift sources after the native ones" (((at? sp ["targets", "App", "sources"]).bind (·.getArr?.toOption)).map (·.toList.drop 3)
    == some [Json.mkObj [("path", "Port.m")], Json.mkObj [("path", "Bridge.swift")], Json.mkObj [("path", "Bridges/LLM.swift")]])
  check "Swift sources declared in Info.plist" (is sp ["targets", "App", "info", "properties", swiftSourcesKey]
    (toJson ["Bridge.swift", "Bridges/LLM.swift"]))
  check "no Swift sources, no declaration" (at? plain ["targets", "App", "info", "properties", swiftSourcesKey] == none)
  -- the capabilities file for an app's `uses`: only what they need is printed, so linked
  let caps (uses : Option (List String)) := file [] (capsFileFor uses)
  let every := caps none
  check "every capability: LocalAuthentication and CoreBluetooth" (every.contains "LocalAuthentication"
    && every.contains "CoreBluetooth" && every.contains "LNBluetooth" && every.contains "LNAuthErrorName")
  let http := caps (some ["http.request", "keychain.*"])
  -- a Keychain read runs under an authentication context, so that the Keychain never asks the person itself:
  -- LocalAuthentication comes with `keychain.*`, though nothing of `auth` does
  check "http and keychain: LocalAuthentication for the Keychain's contexts, no CoreBluetooth, nothing of auth" (
    http.contains "#import <LocalAuthentication/LocalAuthentication.h>" && !http.contains "CoreBluetooth"
    && !http.contains "LNBluetooth" && !http.contains "LNAuthErrorName" && !http.contains "evaluatePolicy")
  check "http and keychain: their rows, and no other" (http.contains "@\"http.request\"" && http.contains "@\"keychain.get\""
    && !http.contains "@\"auth\"" && !http.contains "@\"auth.end\"" && !http.contains "@\"ble.")
  let plain := caps (some ["http.request", "open"])
  check "neither auth nor keychain: no LocalAuthentication, and none of its contexts" (!plain.contains "LocalAuthentication"
    && !plain.contains "LAContext" && !plain.contains "kSecUseAuthenticationContext")
  -- an app that uses no capability: every name is an unknown one, and each brace that closes was opened
  let none' := caps (some [])
  check "no capability: no row, and its braces balance" (!none'.contains "isEqualToString:@\"open\"" && !none'.contains "} else {\n        answer"
    && (none'.splitOn "{").length == (none'.splitOn "}").length)
  -- an app that keeps working with its window closed: the AppKit bundle, two scenes allowed, and the shell's part
  let bar : Manifest := { base with mac := .catalyst, menuBar := true, uses := ["mac.*"] }
  let bp := bar.project paths
  check "menuBar: the bundle is a Mac target of its own, in the app's PlugIns and only in its Mac build" (
    is bp ["targets", "LNMenuBar", "platform"] "macOS"
    && (at? bp ["targets", "App", "dependencies"]).map (·.compress) == some "[{\"codeSign\":true,\"copy\":{\"destination\":\"plugins\"},\"embed\":true,\"link\":false,\"platformFilter\":\"macOS\",\"target\":\"LNMenuBar\"}]")
  check "menuBar: the bundle names its executable, and has the app's version" (
    let of (m : Manifest) (k : String) : Option Json := at? (m.project paths) ["targets", "LNMenuBar", "info", "properties", k]
    of bar "CFBundleExecutable" == some "$(EXECUTABLE_NAME)" && of bar "CFBundleVersion" == some "1"
    && of { bar with version := .settings "1.2.3" "45" } "CFBundleShortVersionString" == some "$(MARKETING_VERSION)"
    && is ({ bar with version := .settings "1.2.3" "45" }.project paths) ["targets", "LNMenuBar", "settings", "base", "CURRENT_PROJECT_VERSION"] "45")
  check "menuBar: the window can be closed and opened" (is bp ["targets", "App", "info", "properties", "UIApplicationSceneManifest", "UIApplicationSupportsMultipleScenes"] (toJson true))
  check "no menuBar: no such target, and one scene" (at? (base.project paths) ["targets", "LNMenuBar"] == none
    && is (base.project paths) ["targets", "App", "info", "properties", "UIApplicationSceneManifest", "UIApplicationSupportsMultipleScenes"] (toJson false))
  refused "mac.* without menuBar" { base with mac := .catalyst, uses := ["mac.*"] } "menuBar := true"
  refused "menuBar in an app with no Mac build" { base with menuBar := true } "mac := .catalyst"
  check "mac.*: LNMac and ServiceManagement only in an app that uses it" ((caps (some ["mac.*"])).contains "SMAppService"
    && !(caps (some ["open"])).contains "LNMac" && !(caps (some ["open"])).contains "ServiceManagement")
  -- the Mac build's own entitlements: the sandbox and Apple's push under its Mac name, and nothing of either on iOS
  let mac : Manifest := { base with mac := .catalyst, macSandbox := some {}, push := true, uses := ["push.*", "http.*"],
                                    team := some "TEAM123", macCategory := some "public.app-category.productivity" }
  let mp := mac.project paths
  check "macSandbox: the Mac's entitlements" (mac.macEntitlementsPlist == Json.mkObj [("com.apple.security.app-sandbox", true),
    ("com.apple.security.network.client", true), ("com.apple.developer.aps-environment", "development")]) mac.macEntitlementsPlist.compress
  check "macSandbox: none of it on iOS" (is mp (app ++ ["entitlements", "properties"]) (Json.mkObj [("aps-environment", "development")])
    && is mp (set ++ ["CODE_SIGN_ENTITLEMENTS"]) "build/App.entitlements" && is mp (set ++ ["CODE_SIGN_ENTITLEMENTS[sdk=macosx*]"]) "build/App-mac.entitlements")
  check "macSandbox: the hardened runtime, with a team" (is mp (set ++ ["ENABLE_HARDENED_RUNTIME[sdk=macosx*]"]) "YES"
    && at? ({ mac with team := none }.project paths) (set ++ ["ENABLE_HARDENED_RUNTIME[sdk=macosx*]"]) == none)
  check "macCategory: in Info.plist" (is mp (app ++ ["info", "properties", "LSApplicationCategoryType"]) "public.app-category.productivity")
  check "no macSandbox: no file and no setting of the Mac's own" (
    let p := { base with mac := .catalyst, keychainGroups := ["g"] }.project paths
    at? p (set ++ ["CODE_SIGN_ENTITLEMENTS[sdk=macosx*]"]) == none && at? p (set ++ ["ENABLE_HARDENED_RUNTIME[sdk=macosx*]"]) == none
    && at? p (app ++ ["info", "properties", "LSApplicationCategoryType"]) == none)
  check "macSandbox: connections to the app, only when asked for" (
    { mac with macSandbox := some { incoming := true } }.macEntitlementsPlist.getObjVal? "com.apple.security.network.server" |>.toOption |>.isSome)
  check "macEntitlements: null takes one away" (
    { mac with macEntitlements := [("com.apple.developer.aps-environment", .null)] }.macEntitlementsPlist ==
      Json.mkObj [("com.apple.security.app-sandbox", true), ("com.apple.security.network.client", true)])
  accepted "a Mac app with all of it" mac
  refused "macSandbox in an app with no Mac build" { mac with mac := .none } "mac := .catalyst"
  refused "http.* in a sandbox that lets nothing out" { mac with macSandbox := some { outgoing := false } } "com.apple.security.network.client"
  refused "ble.* in a sandbox without Bluetooth" { mac with uses := ["ble.*"], usage := [("NSBluetoothAlwaysUsageDescription", "Talks.")] } "com.apple.security.device.bluetooth"
  refused "a category that is none of Apple's" { mac with macCategory := some "productivity" } "public.app-category."
  check "plist: escaped, nested, whole numbers" ((plist (Json.mkObj [("a", Json.arr #["x<&>y", true, (3 : Nat)])])).toOption.any
    (·.contains "<dict>\n  <key>a</key>\n  <array>\n    <string>x&lt;&amp;&gt;y</string>\n    <true/>\n    <integer>3</integer>\n  </array>\n</dict>"))
  check "plist: null refused" ((plist (Json.mkObj [("a", .null)])) matches .error _)
  -- an item behind the person's presence: the access control and its marker, made by `add` and `protect`
  let between (text first last : String) : String := (((text.splitOn first).getD 1 "").splitOn last).headD ""
  let row (name : String) : String := between http s!"[name isEqualToString:@\"{name}\"]" "} else if"
  check "keychain: the access control of an item behind the person's presence" (
    http.contains "SecAccessControlCreateWithFlags(NULL, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecAccessControlUserPresence, &error)"
    && http.contains "kSecAttrAccessControl" && http.contains "@\"user-presence\"")
  check "keychain.add: the access control in place of the protection class, never both" (
    (row "keychain.add").contains "[query addEntriesFromDictionary:presence];"
    && (row "keychain.add").contains "(access == 1 && [self synchronizable:args])) { answer(@{@\"ok\": @NO, @\"status\": @(errSecParam)"
    && ((between (row "keychain.add") "if (access == 1) {" "#if TARGET_OS_SIMULATOR").splitOn "kSecAttrAccessible]").length == 1)
  -- the Keychain never asks the person: every read, and every rewrite of an item that is there, names a context
  check "keychain: a context that allows no interaction" (http.contains "context.interactionNotAllowed = YES;")
  check "keychain: a device's refusal of a protected item's attributes is read as that, only while unlocked"
    ((between http "- (BOOL)heldBack:" "\n}").contains "status == errSecInteractionNotAllowed && UIApplication.sharedApplication.isProtectedDataAvailable"
     && (row "keychain.protect").contains "if (!attributes && [self heldBack:status])"
     && (row "keychain.attributes").contains "if (!attributes && [self heldBack:status])"
     && (row "keychain.set").contains "|| [self heldBack:found]")
  check "keychain.get: always under a context, the kept one or one that allows no interaction" (
    (row "keychain.get").contains "query[(__bridge id)kSecUseAuthenticationContext] = [self liveContext:LNArgString(args, @\"context\")] ?: [self noInteraction];")
  check "keychain.attributes and keychain.protect: attributes only, under a context" (
    (between http "- (nullable NSDictionary *)attributes:" "\n}").contains "kSecUseAuthenticationContext"
    && (between http "- (nullable NSDictionary *)attributes:" "\n}").contains "kSecReturnAttributes"
    && !(between http "- (nullable NSDictionary *)attributes:" "\n}").contains "kSecReturnData"
    && (row "keychain.attributes").contains "[self attributes:args status:&status]"
    && (row "keychain.protect").contains "[self attributes:args status:&status]")
  check "keychain.set: its update under no interaction, and no item behind an access control made" (
    (row "keychain.set").contains "target[(__bridge id)kSecUseAuthenticationContext] = [self noInteraction];"
    && (row "keychain.set").contains "if ([self access:args] != 0)" && !(row "keychain.set").contains "kSecAttrAccessControl"
    && (row "keychain.set").contains "if ([self marked:[self attributes:args status:&found]] || [self heldBack:found]) { answer(@{@\"ok\": @NO, @\"status\": @(errSecInteractionNotAllowed)}); return; }")
  -- protect: one update in place; it never deletes, never adds, never reads the value
  check "keychain.protect: one SecItemUpdate, no delete, no add, no value" ((row "keychain.protect").contains "SecItemUpdate("
    && ((row "keychain.protect").splitOn "SecItemUpdate(").length == 2 && !(row "keychain.protect").contains "SecItemDelete"
    && !(row "keychain.protect").contains "SecItemAdd" && !(row "keychain.protect").contains "kSecReturnData"
    && !(row "keychain.protect").contains "kSecValueData")
  -- a simulator without a passcode alone stores the plain class; a device's refusal is its answer
  let fallback (name : String) : Bool :=
    match (row name).splitOn "#if TARGET_OS_SIMULATOR" with
    | [before, rest] => (rest.splitOn "#endif").length == 2 && ((rest.splitOn "#endif").headD "").contains "@\"unlocked\""
        && !before.contains "@\"unlocked\"" && !((rest.splitOn "#endif").getD 1 "").contains "@\"unlocked\""
    | _ => false
  check "keychain.add and keychain.protect: the plain class only on a simulator" (fallback "keychain.add" && fallback "keychain.protect")
  -- a kept authentication: an unguessable id, and its end at the first of auth.end, its time and the background
  check "auth: a kept authentication under an unguessable id, at most 60 s" (every.contains "NSUUID.UUID.UUIDString"
    && every.contains "MIN(asked.doubleValue, 60.0)" && every.contains "[self keepContext:context seconds:keep]")
  check "auth: it ends when the app enters the background, not when it resigns active" (
    every.contains "UIApplicationDidEnterBackgroundNotification" && every.contains "selector:@selector(endContexts)"
    && every.contains "[(LAContext *)kept[0] invalidate];" && !every.contains "WillResignActive")
  check "auth: it ends at its time, and with auth.end" (every.contains "dispatch_after(" && every.contains "[weak endContext:name]"
    && every.contains "systemUptime >= [kept[1] doubleValue]" && (between every "[name isEqualToString:@\"auth.end\"]" "} else if").contains "[self endContext:")
  let auth := caps (some ["auth"])
  check "auth: LocalAuthentication, no CoreBluetooth" (auth.contains "LocalAuthentication" && auth.contains "LNAuthErrorName"
    && !auth.contains "CoreBluetooth")
  check "auth alone: its kept contexts, and nothing of the Keychain's" (auth.contains "- (NSString *)keepContext:"
    && !auth.contains "SecAccessControlCreateWithFlags")
  check "auth alone: auth.end with it, so an app that lists only auth can end what it kept" (auth.contains "@\"auth.end\""
    && selects ["auth"] "auth.end" && covers "auth" "auth.end" && !selects ["auth.end"] "auth" && !covers "auth.end" "auth"
    && ({ base with uses := ["auth"] }.callProblems [("auth", "A.c"), ("auth.end", "A.c")]).isEmpty)
  check "auth.*: auth.end too" ((caps (some ["auth.*"])).contains "@\"auth.end\"" && selects ["auth.*"] "auth.end")
  let ble := caps (some ["ble.connect"])
  check "one ble capability: CoreBluetooth and LNBluetooth, no LocalAuthentication" (ble.contains "CoreBluetooth"
    && ble.contains "LNBluetooth" && !ble.contains "LocalAuthentication")
  -- push is in an app that asks for it and in no other: Apple reads a binary for the delegate's push
  -- methods and writes to the developer of one that has them and no entitlement
  let push := caps (some ["push.*"])
  check "push.*: UserNotifications, LNPush and the delegate's methods" (push.contains "UserNotifications/UserNotifications.h"
    && push.contains "@implementation LNPush" && push.contains "didReceiveRemoteNotification"
    && push.contains "didRegisterForRemoteNotificationsWithDeviceToken" && push.contains "@\"push.register\"")
  check "no push.*: none of it" ([http, auth, ble].all fun t => !t.contains "UserNotifications" && !t.contains "LNPush"
    && !t.contains "RemoteNotification" && !t.contains "@\"push.")
  check "every capability: push among them" (every.contains "@implementation LNPush")
  let app := file [] appFile
  check "LNApp.m, which every app has: the class by name at run time, and no push method" (app.contains "NSClassFromString(@\"LNPush\")"
    && !app.contains "RemoteNotification" && !app.contains "UNUserNotification" && !app.contains "UserNotifications")
  check "a family selects its rows" (selects ["ble.*"] "ble.connect" && !selects ["ble.*"] "blex.scan"
    && selects ["auth"] "auth" && !selects ["auth"] "auth.other")
  -- LeanCov runtime linking: `-lleancpp` is added only when `leancov` is enabled (leancov_rt.c in --lean-c)
  let baseProj := base.project paths
  check "default manifest omits -lleancpp from OTHER_LDFLAGS"
    (is baseProj ["targets", "App", "settings", "base", "OTHER_LDFLAGS"]
      (toJson ["-lLean", "-lStd", "-lInit", "-lleanrt", "-luv", "-lgmp", "-lc++"]))
  let covProj := base.project { paths with leancov := true }
  check "leancov manifest adds -lleancpp to OTHER_LDFLAGS"
    (is covProj ["targets", "App", "settings", "base", "OTHER_LDFLAGS"]
      (toJson ["-lLean", "-lStd", "-lInit", "-lleancpp", "-lleanrt", "-luv", "-lgmp", "-lc++"]))
  let tmp ← IO.FS.createTempDir
  IO.FS.createDirAll (tmp / "native-shell")
  IO.FS.createDirAll (tmp / "lean-c")
  IO.FS.writeFile (tmp / "native-shell" / "LNCapabilities.m") "// placeholder\n"
  IO.FS.writeFile (tmp / "lean-c" / "App.c") "/* plain */\n"
  let cleanSpec := tmp / "project.json"
  let cleanRc ← base.main [cleanSpec.toString, "--native", "../fw/native", "--build", ".",
    "--lean-include", "/lean/include", "--lean-c", (tmp / "lean-c").toString]
  let cleanTxt ← IO.FS.readFile cleanSpec
  check "Manifest.main without leancov_rt.c omits -lleancpp" (cleanRc == 0 && !cleanTxt.contains "-lleancpp")
  IO.FS.writeFile (tmp / "lean-c" / "leancov_rt.c") "/* leancov runtime */\n"
  let covRc ← base.main [cleanSpec.toString, "--native", "../fw/native", "--build", ".",
    "--lean-include", "/lean/include", "--lean-c", (tmp / "lean-c").toString]
  let covTxt ← IO.FS.readFile cleanSpec
  check "Manifest.main with leancov_rt.c includes -lleancpp and zero callProblems"
    (covRc == 0 && covTxt.contains "-lleancpp")
  IO.FS.removeDirAll tmp

  -- Hardware capabilities & Silo TLV manifest generation
  let hwMan : Manifest := { base with uses := ["key.*", "random.bytes", "clock.*", "audio.*", "camera.*"] }
  accepted "key.*, random.bytes, clock.*, audio.*, camera.* accepted in manifest" hwMan
  let keyCaps := caps (some ["key.*"])
  check "key.*: Security.framework + LocalAuthentication, software fallback only in simulator" (
    keyCaps.contains "SecKeyCreateRandomKey" && keyCaps.contains "SecKeyCopyKeyExchangeResult"
    && keyCaps.contains "SecKeyCreateSignature" && keyCaps.contains "kSecAttrTokenIDSecureEnclave"
    && keyCaps.contains "LNKeyDerToRaw64" && keyCaps.contains "LocalAuthentication"
    && keyCaps.contains "#if TARGET_OS_SIMULATOR")
  let simOnlyKeyFallback : Bool :=
    match (between keyCaps "[name isEqualToString:@\"key.create\"]" "} else if").splitOn "#if TARGET_OS_SIMULATOR" with
    | [before, rest] =>
      let inside := (rest.splitOn "#endif").headD ""
      let after := (rest.splitOn "#endif").getD 1 ""
      inside.contains "@\"software\"" && !before.contains "@\"software\"" && !after.contains "@\"software\""
    | _ => false
  check "key.create: software fallback strictly inside #if TARGET_OS_SIMULATOR" simOnlyKeyFallback
  let randCaps := caps (some ["random.bytes"])
  check "random.bytes: SecRandomCopyBytes" (randCaps.contains "SecRandomCopyBytes")
  let clockCaps := caps (some ["clock.*"])
  check "clock.*: clock_gettime_nsec_np and NSTimeZone" (
    clockCaps.contains "clock_gettime_nsec_np(CLOCK_UPTIME_RAW)" && clockCaps.contains "NSTimeZone")
  let avCaps := caps (some ["audio.*", "camera.*"])
  check "audio.* and camera.*: structured unsupported arms" (
    avCaps.contains "@\"audio.open\"" && avCaps.contains "@\"camera.open\"" && avCaps.contains "@\"kind\": @\"unsupported\"")

  -- Silo capability bitmask & SILO_MANIFEST TLV binary/C-array
  let siloMan : Manifest := { base with
    uses := ["auth", "key.*", "http.get", "random.bytes", "clock.*", "audio.*", "camera.*"]
    usage := [("NSFaceIDUsageDescription", "Unlock.")] }
  let mask := Silo.capMask64 siloMan.uses (fbFlip := true)
  let bit (n : UInt64) : UInt64 := (1 : UInt64) <<< n
  check "silo: capMask64 sets auth(0), key(3), http.get(4), random(7), clock(8), audio(10), camera(11), fb.flip(12) and omits http.request(5)" (
    (mask &&& bit 0) != 0 && (mask &&& bit 3) != 0 && (mask &&& bit 4) != 0
    && (mask &&& bit 5) == 0 && (mask &&& bit 7) != 0 && (mask &&& bit 8) != 0
    && (mask &&& bit 10) != 0 && (mask &&& bit 11) != 0 && (mask &&& bit 12) != 0)
  match Silo.manifestBytes siloMan (fbFlip := true) with
  | .error ps => check "silo: manifestBytes succeeds" false s!"{ps}"
  | .ok bytes =>
    check "silo: header starts with SLMN0001" (bytes.extract 0 8 == "SLMN0001".toUTF8)
    match Silo.decodeManifest bytes with
    | .error e => check "silo: decodeManifest round-trips" false e
    | .ok dec =>
      check "silo: decodeManifest matches version, capMask64, appId, uses" (
        dec.version == 1 && dec.capMask64 == mask && dec.appId == base.bundleId && dec.uses == siloMan.uses)
  match Silo.manifestBytes siloMan (fbFlip := true) (wx := true) (neon := true) with
  | .error ps => check "silo: manifestBytes(wx, neon) succeeds" false s!"{ps}"
  | .ok bytes =>
    match Silo.decodeManifest bytes with
    | .error e => check "silo: decodeManifest(wx, neon) round-trips" false e
    | .ok dec =>
      check "silo: decodeManifest preserves W^X and NEON segment flags in usesFlags" (
        dec.hasWX && dec.hasNEON
        && (dec.usesFlags &&& 0x3FFFFFFF) == (mask.toUInt32 &&& 0x3FFFFFFF)
        && dec.capMask64 == mask)
  match Silo.manifestBytes siloMan (fbFlip := true) (wx := true) (neon := false) with
  | .error ps => check "silo: manifestBytes(wx) succeeds" false s!"{ps}"
  | .ok bytes =>
    match Silo.decodeManifest bytes with
    | .error e => check "silo: decodeManifest(wx) round-trips" false e
    | .ok dec =>
      check "silo: decodeManifest distinguishes W^X without NEON" (dec.hasWX && !dec.hasNEON)
  check "silo: manifestBytes rejects unknown capability"
    ((Silo.manifestBytes { base with uses := ["nfc.*"] }) matches .error _)
  match Silo.renderManifestC siloMan "test_silo_manifest" (fbFlip := true) (wx := true) with
  | .error ps => check "silo: renderManifestC succeeds" false s!"{ps}"
  | .ok csrc =>
    -- Compile-check ln_cap_abi.h + generated SILO_MANIFEST C array as freestanding C99
    let child ← IO.Process.spawn
      { cmd := "/usr/bin/clang"
        args := #["-std=c99", "-fsyntax-only", "-ffreestanding", "-Wall", "-Wextra", "-Werror", "-I../native/unikernel", "-x", "c", "-"]
        stdin := .piped
        stdout := .piped
        stderr := .piped }
    let probe := "#include \"ln_cap_abi.h\"\n" ++ csrc ++ "\n" ++
      "_Static_assert(LN_HVC_CAP_CALL == 0x0200u, \"LN_HVC_CAP_CALL\");\n" ++
      "_Static_assert(LN_HVC_FB_FLIP == 0x0201u, \"LN_HVC_FB_FLIP\");\n" ++
      "_Static_assert(LN_HVC_VAULT_SIGN == 0x0202u, \"LN_HVC_VAULT_SIGN\");\n" ++
      "_Static_assert(LN_HVC_BLK_READ == 0x0203u, \"LN_HVC_BLK_READ\");\n" ++
      "_Static_assert(LN_HVC_DOORBELL == 0x0204u, \"LN_HVC_DOORBELL\");\n" ++
      "_Static_assert(LN_HVC_I2C_CAM == 0x0205u, \"LN_HVC_I2C_CAM\");\n" ++
      "_Static_assert(LN_HVC_IPC_NOTIFY == 0x0206u, \"LN_HVC_IPC_NOTIFY\");\n" ++
      "_Static_assert(LN_MANIFEST_FLAG_W_X == (1u << 30), \"LN_MANIFEST_FLAG_W_X\");\n" ++
      "_Static_assert(LN_MANIFEST_FLAG_NEON == (1u << 31), \"LN_MANIFEST_FLAG_NEON\");\n" ++
      "_Static_assert(LN_CAP_AUDIO_UL_OFF == 0x00060000u && LN_CAP_AUDIO_DL_OFF == 0x00062000u, \"audio ring offs\");\n" ++
      "_Static_assert(LN_CAP_AUDIO_CTRL_OFF == 0x00064000u && LN_CAP_CAMERA_META_OFF == 0x00068000u, \"ctrl/cam offs\");\n" ++
      "_Static_assert(LN_CAP_REQ_RING_OFF == 0x00070000u && LN_CAP_RESP_RING_OFF == 0x000A0000u, \"json ring offs\");\n" ++
      "_Static_assert(LN_CAP_AUDIO_RING_MAGIC == 0x41554431u && LN_CAP_AUDIO_CTRL_MAGIC == 0x4143544Cu, \"AUD1/ACTL\");\n" ++
      "_Static_assert(LN_CAP_CAMERA_MAGIC == 0x43414D31u && LN_CAP_JSON_RING_MAGIC == 0x4A534E31u, \"CAM1/JSN1\");\n" ++
      "_Static_assert(sizeof(struct silo_manifest_tlv) == 32, \"silo_manifest_tlv size\");\n" ++
      "_Static_assert(sizeof(struct ln_cap_audio_ring) == 0x14C0, \"audio_ring size\");\n" ++
      "_Static_assert(offsetof(struct ln_cap_audio_ring, tail) == 0x40, \"audio_ring tail align\");\n" ++
      "_Static_assert(offsetof(struct ln_cap_camera_meta, buf0_off) == 0x30, \"camera buf0_off align\");\n" ++
      "_Static_assert(offsetof(struct ln_cap_json_ring, tail) == 0x40, \"json_ring tail align\");\n" ++
      "int _ln_cap_abi_check(void) { return (test_silo_manifest_len >= sizeof(struct silo_manifest_tlv)) && ln_silo_cap_bit_allowed(0x1ULL, LN_SILO_CAP_BIT_AUTH) && ln_silo_manifest_has_flag(LN_MANIFEST_FLAG_W_X, LN_MANIFEST_FLAG_W_X); }\n"
    let child ← (do
      let (stdin, child) ← child.takeStdin
      stdin.putStr probe
      stdin.flush
      pure child)
    let err ← child.stderr.readToEnd
    let rc ← child.wait
    check "silo: ln_cap_abi.h + renderManifestC passes freestanding C99 clang check" (rc == 0) err

  let n ← failures.get
  IO.println (if n == 0 then "manifest: all passed" else s!"manifest: {n} failed")
  return if n == 0 then 0 else 1
