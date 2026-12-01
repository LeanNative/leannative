import LeanNativeRelease.Run

/-! # The built app, before it goes to App Store Connect

`verifyApp` checks an archived or exported `.app`: the identity the release asked for (bundle identifier,
team, version and build number), export compliance declared in Info.plist, the icon from the asset catalog,
a valid signature with the team's application identifier, the iCloud container when the app has one
(production iCloud for distribution), debugging off for distribution, arm64 only, and no Swift but what the
app declares: with no `LNSwiftSources` in Info.plist (a manifest's `swiftSources`) no Swift library may be
linked or bundled; with it, the system's Swift libraries may be linked, and none bundled.
`verifyIpa` opens the exported package, checks its one app for distribution and records the package's
SHA-256 beside it (`<ipa>.verified.sha256`), which the upload step checks first, so what is uploaded is what
was verified. -/

namespace LeanNativeRelease
open Lean

structure Identity where
  bundleId : String
  teamId : String
  version : String
  build : String
  /-- `iCloud.…`, for an app with iCloud; none: the app has no iCloud entitlement to check -/
  icloudContainer : Option String := none

/-- APP_BUNDLE_ID, APP_TEAM_ID, TESTFLIGHT_MARKETING_VERSION, TESTFLIGHT_BUILD_NUMBER, APP_ICLOUD_CONTAINER. -/
def Identity.fromEnv : IO Identity := do
  return { bundleId := ← need "APP_BUNDLE_ID", teamId := ← need "APP_TEAM_ID",
           version := ← need "TESTFLIGHT_MARKETING_VERSION", build := ← need "TESTFLIGHT_BUILD_NUMBER",
           icloudContainer := ← env? "APP_ICLOUD_CONTAINER" }

private def check (ok : Bool) (message : String) : IO Unit := unless ok do fail message

/-- The entitlements the app is signed with. -/
def entitlements (app : System.FilePath) : IO Json := do
  let out ← run "codesign" #["-d", "--entitlements", ":-", app.toString]
  let file ← tempFile out.stdout.toUTF8
  try plistJson file finally IO.FS.removeFile file

/-- The Info.plist key a manifest's `swiftSources` are written under (`LeanNativeShell.swiftSourcesKey`): the
Swift the app means to have. -/
def swiftSourcesKey : String := "LNSwiftSources"

/-- The libraries `otool -L` lists (their install names) whose name says Swift. -/
def swiftLibraries (otool : String) : List String :=
  (otool.splitOn "\n").filter (·.startsWith "\t") |>.map (fun l => trim ((l.splitOn " (").headD l))
    |>.filter (·.toLower.contains "swift")

/-- What is wrong with the Swift an app links (`linked`, install names) and bundles (`bundled`, file names in
Frameworks), given the sources its Info.plist declares. Undeclared, any Swift library is; declared, one that
is not the system's: a bridge to a system framework links `/usr/lib/swift` and bundles nothing. -/
def swiftProblems (declared linked bundled : List String) : List String :=
  let system (l : String) := l.startsWith "/usr/lib/swift/" || l.startsWith "/System/Library/"
  (if declared.isEmpty then linked.map fun l =>
      s!"the app links a Swift library ({l}), and its Info.plist declares no Swift ({swiftSourcesKey}, from the manifest's swiftSources)"
   else (linked.filter (!system ·)).map fun l => s!"the app links a Swift library that is not the system's ({l})") ++
  bundled.map fun b => s!"the app bundles a Swift library ({b})"

def verifyApp (app : System.FilePath) (id : Identity) (distribution : Bool) : IO Unit := do
  let info ← plistJson (app / "Info.plist")
  let infoStr (k : String) := strOf (info.getObjValD k)
  check (infoStr "CFBundleShortVersionString" == id.version)
    s!"app version {infoStr "CFBundleShortVersionString"}, not {id.version}"
  check (infoStr "CFBundleVersion" == id.build) s!"app build number {infoStr "CFBundleVersion"}, not {id.build}"
  check (infoStr "CFBundleIdentifier" == id.bundleId) s!"app bundle {infoStr "CFBundleIdentifier"}, not {id.bundleId}"
  check (boolOf? (info.getObjValD "ITSAppUsesNonExemptEncryption")).isSome
    "export compliance must be declared (ITSAppUsesNonExemptEncryption in Info.plist)"
  check (strOf (at? info ["CFBundleIcons", "CFBundlePrimaryIcon", "CFBundleIconName"]) == "AppIcon")
    "the app icon must come from the asset catalog (CFBundleIconName AppIcon)"
  discard <| run "codesign" #["--verify", "--deep", "--strict", app.toString]
  let ent ← entitlements app
  let entStr (k : String) := strOf (ent.getObjValD k)
  check (entStr "application-identifier" == s!"{id.teamId}.{id.bundleId}")
    s!"signed as {entStr "application-identifier"}, not {id.teamId}.{id.bundleId}"
  check (entStr "com.apple.developer.team-identifier" == id.teamId)
    s!"signing team {entStr "com.apple.developer.team-identifier"}, not {id.teamId}"
  let debuggable := boolOf? (ent.getObjValD "get-task-allow")
  let release := distribution || debuggable == some false
  if let some container := id.icloudContainer then
    check ((arrOf (ent.getObjValD "com.apple.developer.icloud-container-identifiers")).map strOf == #[container])
      s!"the iCloud container is not {container}"
    check ((arrOf (ent.getObjValD "com.apple.developer.icloud-services")).any (strOf · == "CloudKit"))
      "the iCloud services do not include CloudKit"
    let environment := ent.getObjValD "com.apple.developer.icloud-container-environment"
    if release then
      check (strOf environment == "Production") "distribution requires production iCloud"
    else
      -- Xcode adds the selected environment when it exports a development archive
      check (environment == .null || ["Development", "Production"].contains (strOf environment))
        s!"unexpected archive iCloud environment {environment.compress}"
  if release then check (debuggable == some false) "distribution must disable debugging (get-task-allow)"
  -- Apple's push, by what the app itself carries (no input names it): an app that asks to be woken by
  -- notices must be entitled to them, which it is only when Push Notifications is on for its App ID; and a
  -- distribution's tokens are the production gateway's, where a development entitlement's are refused
  let aps := ent.getObjValD "aps-environment"
  let woken := (arrOf (info.getObjValD "UIBackgroundModes")).any (strOf · == "remote-notification")
  if woken then
    check (aps != .null) "the app asks to be woken by notices (UIBackgroundModes remote-notification) and is signed without aps-environment: turn Push Notifications on for the App ID"
  if aps != .null then
    if release then check (strOf aps == "production") s!"distribution requires the production push gateway, not aps-environment {aps.compress}"
    else check (["development", "production"].contains (strOf aps)) s!"unexpected archive aps-environment {aps.compress}"
  let binary := app / infoStr "CFBundleExecutable"
  let mut binaries : List System.FilePath := [binary]
  let frameworks := app / "Frameworks"
  if ← frameworks.pathExists then
    for entry in (← frameworks.readDir) do
      if entry.fileName.endsWith ".dylib" then
        binaries := binaries ++ [entry.path]
      else if entry.fileName.endsWith ".framework" then
        let fwPlist := entry.path / "Info.plist"
        let exeName ← if ← fwPlist.pathExists then
            pure (strOf ((← plistJson fwPlist).getObjValD "CFBundleExecutable"))
          else
            pure ""
        let exeName := if exeName.isEmpty then entry.fileName.dropEnd ".framework".length |>.toString else exeName
        let fwBin := entry.path / exeName
        if ← fwBin.pathExists then
          binaries := binaries ++ [fwBin]
  let plugins := app / "PlugIns"
  if ← plugins.pathExists then
    for entry in (← plugins.readDir) do
      if entry.fileName.endsWith ".appex" then
        let p := entry.path / "Info.plist"
        if ← p.pathExists then
          let exe := strOf ((← plistJson p).getObjValD "CFBundleExecutable")
          if !exe.isEmpty then binaries := binaries ++ [entry.path / exe]
  let mut linked : List String := []
  for bin in binaries do
    let archs := ((← run "lipo" #["-archs", bin.toString]).stdout.splitOn " ").map trim |>.filter (· != "")
    check (archs == ["arm64"]) s!"{bin} must contain only arm64, not {archs}"
    linked := linked ++ swiftLibraries (← run "otool" #["-L", bin.toString]).stdout
  let declared := (arrOf (info.getObjValD swiftSourcesKey)).toList.map strOf
  let bundled ← if ← frameworks.pathExists then
      pure ((← frameworks.readDir).toList.map (·.fileName) |>.filter (·.toLower.contains "swift"))
    else pure []
  if let problem :: _ := swiftProblems declared linked bundled then fail problem
  let swift := if declared.isEmpty then "no Swift"
    else s!"no Swift but the declared {", ".intercalate declared} (system libraries only)"
  say (if distribution then s!"Distribution identity, signature, iCloud, arm64 and {swift} verified."
       else s!"Archive identity, signature, iCloud, arm64 and {swift} verified; the export is checked separately.")

def verifyIpa (ipa : System.FilePath) (id : Identity) : IO Unit := do
  let work ← IO.FS.createTempDir
  try
    discard <| run "ditto" #["-x", "-k", ipa.toString, work.toString]
    let payload := work / "Payload"
    let apps := (← payload.readDir).filter (·.fileName.endsWith ".app")
    let #[app] := apps | fail s!"expected exactly one app in {ipa}, found {apps.size}"
    verifyApp app.path id true
  finally
    IO.FS.removeDirAll work
  let sum ← run "shasum" #["-a", "256", ipa.toString]
  IO.FS.writeFile (ipa.toString ++ ".verified.sha256") sum.stdout
  say s!"recorded {trim sum.stdout}"

end LeanNativeRelease
