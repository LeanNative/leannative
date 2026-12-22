import LeanNativeRelease.Run

/-! # The built app, before it goes to App Store Connect

`verifyApp` checks an archived or exported `.app`: the identity the release asked for (bundle identifier,
team, version and build number), export compliance declared in Info.plist, the icon from the asset catalog,
a valid signature with the team's application identifier, the iCloud container when the app has one
(production iCloud for distribution), debugging off for distribution, arm64 only, no Swift but what the
app declares: with no `LNSwiftSources` in Info.plist (a manifest's `swiftSources`) no Swift library may be
linked or bundled; with it, the system's Swift libraries may be linked, and none bundled; and when the app
(or `LEAN_BINCHECK_MANIFEST`) supplies `.secret.json` manifest(s), `lean-bincheck audit` against the app
binary.
`verifyIpa` opens the exported package, checks its one app for distribution and records the package's
SHA-256 beside it (`<ipa>.verified.sha256`), which the upload step checks first, so what is uploaded is what
was verified.

A Mac Catalyst app is known by its `Contents` directory and checked by `verifyMacApp`: the same identity, export
compliance, icon, iCloud, push and Swift, under the names a Mac has for them; both processors in place of arm64
alone; and what App Store Connect asks of a Mac app besides: the App Sandbox, the category, and for distribution the
provisioning profile inside the app. Each bundle in its PlugIns is held to the same team, the hardened runtime and both
processors. `verifyPkg` is `verifyIpa` for the Mac's installer package, whose own signature it checks too. -/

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

/-- The version, build number and bundle identifier asked for, and export compliance declared: the same on iOS and a Mac. -/
def verifyInfo (info : Json) (id : Identity) : IO Unit := do
  let infoStr (k : String) := strOf (info.getObjValD k)
  check (infoStr "CFBundleShortVersionString" == id.version)
    s!"app version {infoStr "CFBundleShortVersionString"}, not {id.version}"
  check (infoStr "CFBundleVersion" == id.build) s!"app build number {infoStr "CFBundleVersion"}, not {id.build}"
  check (infoStr "CFBundleIdentifier" == id.bundleId) s!"app bundle {infoStr "CFBundleIdentifier"}, not {id.bundleId}"
  check (boolOf? (info.getObjValD "ITSAppUsesNonExemptEncryption")).isSome
    "export compliance must be declared (ITSAppUsesNonExemptEncryption in Info.plist)"

/-- The app's iCloud container, when it has one; production for a release. -/
def verifyICloud (ent : Json) (id : Identity) (release : Bool) : IO Unit := do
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

/-- Apple's push, by what the app itself carries (no input names it): an app that asks to be woken by notices must be
entitled to them (`key`, its name on this platform), which it is only when Push Notifications is on for its App ID; and a
distribution's tokens are the production gateway's, where a development entitlement's are refused. -/
def verifyPush (info ent : Json) (key : String) (release : Bool) : IO Unit := do
  let aps := ent.getObjValD key
  let woken := (arrOf (info.getObjValD "UIBackgroundModes")).any (strOf · == "remote-notification")
  if woken then
    check (aps != .null) s!"the app asks to be woken by notices (UIBackgroundModes remote-notification) and is signed without {key}: turn Push Notifications on for the App ID"
  if aps != .null then
    if release then check (strOf aps == "production") s!"distribution requires the production push gateway, not {key} {aps.compress}"
    else check (["development", "production"].contains (strOf aps)) s!"unexpected archive {key} {aps.compress}"

/-- The executable's architectures, as `lipo` names them, in order. -/
def archsOf (bin : System.FilePath) : IO (List String) := do
  return ((← run "lipo" #["-archs", bin.toString]).stdout.splitOn " ").map trim |>.filter (· != "") |>.mergeSort (· ≤ ·)

/-- What `codesign -dvv` says of a signature: the team, and whether it asks for the hardened runtime. -/
def signatureOf (path : System.FilePath) : IO (String × Bool) := do
  let out := (← run "codesign" #["-dvv", path.toString]).stderr
  let lines := out.splitOn "\n"
  let team := (lines.filterMap fun l => (l.dropPrefix? "TeamIdentifier=").map (trim ·.toString)).headD ""
  let flags := (lines.find? (·.startsWith "CodeDirectory ")).getD ""
  return (team, ((flags.splitOn "(").getD 1 "").splitOn ")" |>.headD "" |>.splitOn "," |>.contains "runtime")

/-- The executables of the bundles (`.bundle`, `.appex`) in a Mac app's PlugIns, each with its bundle. -/
def macPlugIns (app : System.FilePath) : IO (List (System.FilePath × System.FilePath)) := do
  let dir := app / "Contents" / "PlugIns"
  unless ← dir.pathExists do return []
  (← dir.readDir).toList.mapM fun entry => do
    let exe := strOf ((← plistJson (entry.path / "Contents" / "Info.plist")).getObjValD "CFBundleExecutable")
    if exe.isEmpty then fail s!"{entry.path} names no executable (CFBundleExecutable)"
    return (entry.path, entry.path / "Contents" / "MacOS" / exe)

/-- Whether `path` resolves to an executable regular file. -/
private def isExecutable (path : System.FilePath) : IO Bool := do
  unless ← path.pathExists do return false
  let isFile ← run "test" #["-f", path.toString] (check := false)
  if isFile.exitCode != 0 then return false
  let exec ← run "test" #["-x", path.toString] (check := false)
  return exec.exitCode == 0

/-- All `*.secret.json` files under `dir`, sorted by path. Symlinks are not followed so framework
`Versions/Current` links cannot loop or escape the bundle. -/
partial def findSecretManifests (dir : System.FilePath) : IO (List System.FilePath) := do
  unless ← dir.isDir do return []
  let mut found : List System.FilePath := []
  for entry in (← dir.readDir) do
    let info ← entry.path.symlinkMetadata
    match info.type with
    | .dir => found := found ++ (← findSecretManifests entry.path)
    | .file => if entry.fileName.endsWith ".secret.json" then found := entry.path :: found
    | _ => pure ()
  return found.mergeSort fun a b => a.toString ≤ b.toString

/-- Manifests to audit: any `*.secret.json` discovered inside `app`, plus `LEAN_BINCHECK_MANIFEST` when set. -/
def secretManifests (app : System.FilePath) : IO (List System.FilePath) := do
  let discovered ← findSecretManifests app
  let explicit ← match ← env? "LEAN_BINCHECK_MANIFEST" with
    | none => pure []
    | some p =>
      let fp : System.FilePath := p
      check (← fp.pathExists) s!"LEAN_BINCHECK_MANIFEST points to a missing manifest: {p}"
      check (!(← fp.isDir)) s!"LEAN_BINCHECK_MANIFEST points to a directory, not a file: {p}"
      pure [fp]
  let mut seen : List String := []
  let mut result : List System.FilePath := []
  for m in explicit ++ discovered do
    let key ← try pure (← IO.FS.realPath m).toString catch _ => pure m.toString
    if !seen.contains key then
      seen := key :: seen
      result := m :: result
  return result.mergeSort fun a b => a.toString ≤ b.toString

/-- Locate `lean-bincheck`: `LEAN_BINCHECK` if set (must exist and be executable), otherwise
`<lean --print-prefix>/bin/lean-bincheck`, otherwise `lean-bincheck` on `PATH`. -/
def findBincheck (manifests : List System.FilePath) : IO System.FilePath := do
  if let some p ← env? "LEAN_BINCHECK" then
    let fp : System.FilePath := p
    check (← isExecutable fp) s!"LEAN_BINCHECK ({p}) is missing or not executable"
    return fp
  let toolchain? : Option System.FilePath ← try
    let out ← run "lean" #["--print-prefix"] (check := false)
    let prefixDir := trim out.stdout
    if out.exitCode == 0 && !prefixDir.isEmpty then
      let candidate := System.FilePath.mk prefixDir / "bin" / "lean-bincheck"
      if ← isExecutable candidate then pure (some candidate) else pure none
    else pure none
  catch _ => pure none
  if let some fp := toolchain? then return fp
  if let some pathEnv ← env? "PATH" then
    for dir in pathEnv.splitOn ":" do
      if !dir.isEmpty then
        let candidate := System.FilePath.mk dir / "lean-bincheck"
        if ← isExecutable candidate then return candidate
  let names := ", ".intercalate (manifests.map (·.toString))
  fail s!"found .secret.json manifest(s) ({names}), but lean-bincheck was not found (set LEAN_BINCHECK, install it in the active Lean toolchain's bin/, or put it on PATH)"

/-- Audit `binary` against every manifest in `manifests` using `bincheck`. Universal Mach-O binaries are
thinned per architecture with `lipo -thin`, because `lean-bincheck` refuses fat binaries. -/
def runBincheck (bincheck binary : System.FilePath) (archs : List String) (manifests : List System.FilePath) : IO Unit := do
  let runAudit (target : System.FilePath) (arch : String) (manifest : System.FilePath) : IO Unit := do
    let out ← run bincheck.toString
      #["audit", "--manifest", manifest.toString, "--binary", target.toString, "--isa", arch]
      (check := false)
    if out.exitCode != 0 then
      let err := trim out.stderr
      let outTrim := trim out.stdout
      let shown := if outTrim.isEmpty then "" else "\n" ++ outTrim
      fail s!"lean-bincheck failed on {binary} ({arch}) with {manifest} (exit {out.exitCode}){if err.isEmpty then "" else "\n" ++ err}{shown}"
  match archs with
  | [] => fail s!"lean-bincheck: no architectures found for {binary}"
  | [arch] =>
    for manifest in manifests do
      runAudit binary arch manifest
  | _ =>
    let work ← IO.FS.createTempDir
    try
      for arch in archs do
        let slice := work / s!"{binary.fileName.getD "binary"}.{arch}"
        discard <| run "lipo" #["-thin", arch, binary.toString, "-output", slice.toString]
        for manifest in manifests do
          runAudit slice arch manifest
    finally
      IO.FS.removeDirAll work

/-- Run `lean-bincheck` on `binary` when `.secret.json` manifest(s) are present in `app` or named by
`LEAN_BINCHECK_MANIFEST`; otherwise log a note and pass cleanly. -/
def verifyBincheck (app binary : System.FilePath) (archs : List String) : IO Unit := do
  let manifests ← secretManifests app
  if manifests.isEmpty then
    say "lean-bincheck: no .secret.json manifests found in bundle; skipped."
    return
  let bincheck ← findBincheck manifests
  runBincheck bincheck binary archs manifests
  say s!"lean-bincheck: verified {manifests.length} manifest(s) against {binary} ({", ".intercalate archs})."

/-- A Mac Catalyst app. `signed`: by a team, with Apple's profile; false only for `release-test`, which has no
certificate, and whose ad-hoc signature names no team. -/
def verifyMacApp (app : System.FilePath) (id : Identity) (distribution : Bool) (signed : Bool := true) : IO Unit := do
  let contents := app / "Contents"
  let info ← plistJson (contents / "Info.plist")
  verifyInfo info id
  check (strOf (info.getObjValD "CFBundleIconName") == "AppIcon")
    "the app icon must come from the asset catalog (CFBundleIconName AppIcon)"
  check ((strOf (info.getObjValD "LSApplicationCategoryType")).startsWith "public.app-category.")
    "App Store Connect asks a Mac app for its category (LSApplicationCategoryType, the manifest's macCategory)"
  discard <| run "codesign" #["--verify", "--deep", "--strict", app.toString]
  let ent ← entitlements app
  let entStr (k : String) := strOf (ent.getObjValD k)
  check (entStr "com.apple.application-identifier" == s!"{id.teamId}.{id.bundleId}")
    s!"signed as {entStr "com.apple.application-identifier"}, not {id.teamId}.{id.bundleId}"
  check (entStr "com.apple.developer.team-identifier" == id.teamId)
    s!"signing team {entStr "com.apple.developer.team-identifier"}, not {id.teamId}"
  check (boolOf? (ent.getObjValD "com.apple.security.app-sandbox") == some true)
    "a Mac app goes to TestFlight only with the App Sandbox (com.apple.security.app-sandbox, the manifest's macSandbox)"
  if distribution then
    -- Xcode signs a Catalyst app with the iOS names beside the Mac's, this one among them
    for key in ["get-task-allow", "com.apple.security.get-task-allow"] do
      check (boolOf? (ent.getObjValD key) != some true) s!"distribution must disable debugging ({key})"
    if signed then check (← (contents / "embedded.provisionprofile").pathExists) "the app carries no provisioning profile (Contents/embedded.provisionprofile)"
  verifyICloud ent id distribution
  verifyPush info ent "com.apple.developer.aps-environment" distribution
  let plugIns ← macPlugIns app
  if signed then
    for path in app :: plugIns.map (·.1) do
      let (team, hardened) ← signatureOf path
      check (team == id.teamId) s!"{path} is signed by team {team}, not {id.teamId}"
      check hardened s!"{path} is signed without the hardened runtime (ENABLE_HARDENED_RUNTIME)"
  let mainBin := contents / "MacOS" / strOf (info.getObjValD "CFBundleExecutable")
  let mut linked : List String := []
  for bin in mainBin :: plugIns.map (·.2) do
    let archs ← archsOf bin
    check (archs == ["arm64", "x86_64"]) s!"{bin} must run on both kinds of Mac (arm64 and x86_64), not {archs}"
    linked := linked ++ swiftLibraries (← run "otool" #["-L", bin.toString]).stdout
  let declared := (arrOf (info.getObjValD swiftSourcesKey)).toList.map strOf
  let frameworks := contents / "Frameworks"
  let bundled ← if ← frameworks.pathExists then
      pure ((← frameworks.readDir).toList.map (·.fileName) |>.filter (·.toLower.contains "swift"))
    else pure []
  -- a library for two processors is listed once for each
  if let problem :: _ := swiftProblems declared linked.eraseDups bundled then fail problem
  verifyBincheck app mainBin ["arm64", "x86_64"]
  let granted := match ent with
    | .obj o => o.toList.filterMap fun (k, v) => if v == true then (k.dropPrefix? "com.apple.security.").map (·.toString) else none
    | _ => []
  say s!"{if distribution then "Distribution" else "Archive"} for the Mac: identity, signature, {", ".intercalate granted}, {plugIns.length} plug-in(s), arm64 and x86_64 and {if declared.isEmpty then "no Swift" else s!"no Swift but the declared {", ".intercalate declared}"} verified."

def verifyApp (app : System.FilePath) (id : Identity) (distribution : Bool) : IO Unit := do
  if ← (app / "Contents" / "Info.plist").pathExists then return ← verifyMacApp app id distribution
  let info ← plistJson (app / "Info.plist")
  let infoStr (k : String) := strOf (info.getObjValD k)
  verifyInfo info id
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
  verifyICloud ent id release
  if release then check (debuggable == some false) "distribution must disable debugging (get-task-allow)"
  verifyPush info ent "aps-environment" release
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
  verifyBincheck app binary ["arm64"]
  let swift := if declared.isEmpty then "no Swift"
    else s!"no Swift but the declared {", ".intercalate declared} (system libraries only)"
  say (if distribution then s!"Distribution identity, signature, iCloud, arm64 and {swift} verified."
       else s!"Archive identity, signature, iCloud, arm64 and {swift} verified; the export is checked separately.")

/-- The package's SHA-256 beside it, for the upload to check. -/
def record (package : System.FilePath) : IO Unit := do
  let sum ← run "shasum" #["-a", "256", package.toString]
  IO.FS.writeFile (package.toString ++ ".verified.sha256") sum.stdout
  say s!"recorded {trim sum.stdout}"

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
  record ipa

/-- The apps an expanded installer package holds: in the payload of the package, or of the one component inside it. -/
def packagedApps (expanded : System.FilePath) : IO (Array System.FilePath) := do
  let dirs (p : System.FilePath) : IO (List System.FilePath) := do
    if ← p.isDir then return (← p.readDir).toList.map (·.path) else return []
  let payloads := [expanded / "Payload"] ++ (← dirs expanded).map (· / "Payload")
  let found ← (payloads ++ payloads.map (· / "Applications")).flatMapM dirs
  return (found.filter (·.extension == some "app")).toArray

/-- The Mac's installer package, as App Store Connect takes it. `signed`: see `verifyMacApp`. -/
def verifyPkg (pkg : System.FilePath) (id : Identity) (signed : Bool := true) : IO Unit := do
  if signed then
    let out ← run "pkgutil" #["--check-signature", pkg.toString] (check := false)
    check (out.exitCode == 0) s!"{pkg} is not signed by an installer certificate: {trim out.stdout}"
    let signer := ((out.stdout.splitOn "\n").map trim |>.find? (·.startsWith "1. ")).getD ""
    check (signer.contains s!"({id.teamId})") s!"{pkg} is signed by {signer}, not team {id.teamId}"
    say s!"the package is signed: {signer}"
  let work ← IO.FS.createTempDir
  try
    discard <| run "pkgutil" #["--expand-full", pkg.toString, (work / "pkg").toString]
    let apps ← packagedApps (work / "pkg")
    let #[app] := apps | fail s!"expected exactly one app in {pkg}, found {apps.size}"
    verifyMacApp app id true signed
  finally
    IO.FS.removeDirAll work
  record pkg

end LeanNativeRelease
