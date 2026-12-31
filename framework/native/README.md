# Native iOS and macOS apps: Lean compiled to C

A LeanNative app (package `leannative`, see the README's names section) runs on iOS and macOS with the same Lean definitions: any Lean 4 (recursion, `do`, `IO`,
tasks, `ByteArray`, hash maps…) compiled by Lean's compiler to C and linked with Lean's runtime. A shared
Objective-C renderer draws the view tree with UIKit on iOS and Mac Catalyst on macOS. The app runs its
commands in Lean (`perform`: TCP, files, timers, tasks) and requests platform services through
capabilities. No Swift is compiled in the shell, and none per app unless its manifest declares a bridge
(`swiftSources`, below). The native runtime calls `Session.step`,
so its state-transition theorems apply to the transition used by the running app. A `perform` that throws
fails that command alone: the runtime writes the error to stderr and goes on with the step's other commands
and with the host answers queued behind it (`LeanNativeTest/NativeRuntime.lean`, `make check`). The renderer and
platform effects remain trusted and tested separately.

## How an app is built

```
app (Lean package)      lake build ──► .lake/build/ir/*.c   (the app and LeanNative, as C)
                                         │
scripts/ios_lean_sources.sh ─────────────┤ copies the C of the root's import closure,
                                         │ writes leannative_app_initialize.c (calls the root initializer),
                                         │ retargets Lean's runtime and stdlib (.a) to iOS / Mac Catalyst
                                         ▼
                                         │ runs `lake exe leannative-shell build/native-shell`: the shell's
                                         │ Objective-C (renderer, store, capabilities), printed from Lean
                                         ▼
                                         │ runs `lake exe ios-project build/project.json`: the XcodeGen
                                         │ spec, from the app's Lean manifest (below)
                                         ▼
Xcode project (XcodeGen):     build/native-shell  +  c/ (shim)  +  build/lean-c
                              linked with -lLean -lStd -lInit -lleanrt -luv -lgmp -lc++ (build/lib)
```

**The shell is generated, and it is not Swift.** An app in native mode compiles no Swift at all: the
shell is Objective-C on UIKit, held as Lean data in `framework/lean/LeanNativeShell` and printed by `leannative-shell`,
so it exists only under an app's `build/` (gitignored), rewritten by every `ios_lean_sources.sh` run
(`LeanNativeShell.h`, `LNApp.m`, `LNStore.m`, `LNNode.m`, `LNRender.m`, `LNCapabilities.m`). What follows the
node grammar comes from one table (`LeanNativeShell/Grammar.lean`): a node's decoding (`LNDecode`, every field
present with its default), the renderer's dispatch with one arm per kind (`LNBuild`), which kinds take no
room in a layout (`LNIsOverlay`), the `role`/`style`/`kind` values (from the Lean enums' printers) and
the event functions. `LeanNativeShell/Check.lean` holds the table to the Lean side: the kernel checks that every
`Wire` constructor, enum constructor and `Event` constructor has its row, and the build evaluates that
each row's sample prints through `Wire.toJson` with exactly the row's keys and JSON kinds, and that the
JSON the shell sends for each event parses back (`Event.fromJson?`) to that event; `leannative-shell` refuses to
write if any of that fails. The capabilities are a table too (`LeanNativeShell/Capabilities.lean`): the doc table
in the header and the dispatch on the name are printed from the same rows. The rest (layout around
screens and tabs, the store's calls into C, the app and scene delegates) is Objective-C written as a tree
of lines and blocks (`LeanNativeShell/ObjC.lean`).

**The renderer** keeps UIKit views in step with each new tree: the view of a node (an `LNBox`) is reused
at the same place for a node of the same kind and updated in place where it can be (containers, text
inputs, switches, sheets), rebuilt otherwise, and left alone when its node did not change, so typing keeps
the caret and a sync in progress does not reset scrolling. A list's row newly chosen (`decor.selected`) is
scrolled into view by as little as it takes, and not at all when it is in view. A screen whose only content is a
`list` is a grouped list of cards; `sheet` and `alert` present themselves while their node exists (a sheet swiped
away sends `dismiss`); `tabs` use the platform's tab bar and only the selected tab is built. The app is
scene-based (`UIApplicationSceneManifest` names `LNSceneDelegate`); a scene saved by an earlier SwiftUI
build of an app comes back with SwiftUI's own scene delegate, which draws nothing, and is adopted, so an update does not open on an empty
window. A text is selectable when its node says so (`decor.selectable`, SwiftUI's `textSelection`): outside a
list's row it is a `UITextView` that is not edited and does not scroll, in the label's place, and the system gives
the selection and its menu (Copy, Look Up, Translate, Share); a plain key (`decor.key` with neither command nor
control) stays the app's while such a text has the keyboard, since nothing is typed in it. Any other text is a label.
A field marked `decor.autofocus` becomes the first responder once its box reaches a window (built off screen,
then added; a sheet's as the sheet goes up), on the next turn of the main loop and again every 0.15 s for three
seconds while it cannot yet. It does so once for the box's life at its place: the box is kept and updated for each
new tree, so typing, or the person moving to another field, is not undone by the next tree. A box built anew (the
node gone and back, its sheet opened again, its path changed) or a field newly marked takes the keyboard again. One
that left the window before it could, or never could in those three seconds, tries again when it next reaches a
window, never at a new tree: by then the person may have put the keyboard elsewhere.

The C is compiled at `-O3` in every configuration (`GCC_OPTIMIZATION_LEVEL: 3`, from the manifest):
Lean builds its own C that way, and at Xcode's Debug `-O0` heavy Lean code (key derivation, hashing)
runs about ten times slower.

The app's root module registers it: `initialize LeanNative.Native.register app`
(`LeanNative/Native.lean`). See `examples/native-demo` for a complete app with no Swift. Its Probes tab asks
for the background-task, CloudKit, iCloud Keychain and SOCKS capabilities and logs the answers and the
system events; `examples/native-demo/socks_probe.py` is the SOCKS5 proxy its HTTP probe expects at
127.0.0.1:1080 (it logs whether the hostname arrived unresolved, ATYP 3).

**Retargeting.** Lean ships its runtime and standard library as macOS static libraries for the host's
architecture (arm64 here). `ios_lean_sources.sh <app> <root> <out> iossim|ios|maccatalyst` copies them and
rewrites each object's `LC_BUILD_VERSION` (platform 7 = iOS Simulator, 2 = iOS, 6 = Mac Catalyst; minos
17.0, the deployment target) — `scripts/retarget_ar.py`. Lean does not support this. `<out>/lib/.platform`
records the platform the libraries were made for, and a run for another platform makes them again, so one
`build/` serves every platform in turn. Verified on the iOS Simulator (GMP big numbers, tasks, libuv TCP,
capabilities) and under Mac Catalyst on both architectures, and on an iPhone (iOS 27.2: `ci/device-run`, below).

**Mac Catalyst** (`maccatalyst`) builds for Apple silicon (arm64), which is what the release workflow ships. The
toolchain pinned now has no macOS x86_64 release. With one that does (the script knows those it has a checksum for),
`LEAN_X86_64_PREFIX` makes a universal app, arm64 + x86_64: the x86_64 half of each library comes from Lean's own
release of the same version, which only its `lib/` archives are taken from (nothing from it runs):

```
framework/native/scripts/fetch_lean_x86_64.sh ~/lean-x86_64        # downloads lean-4.35.0-darwin.tar.zst,
export LEAN_X86_64_PREFIX=~/lean-x86_64/lean-4.35.0-darwin          # checks its SHA-256, keeps lib/ + include/
framework/native/scripts/ios_lean_sources.sh <app> <Root> <app>/ios/build maccatalyst
```

(v4.35.0: `https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-darwin.tar.zst`,
SHA-256 `0b43be5c7ecfb36016566a41005ab62bdb04743e6bfd5837e45f796ef4750b4e`, GitHub's published digest; a
new toolchain needs its checksum added to the script.) The script refuses a prefix whose `version.h`
differs from the toolchain's in anything but the platform, retargets both architectures to platform 6 and
`lipo`s them, so `-lLean … -lgmp` and `LIBRARY_SEARCH_PATHS` stay as they are. The app's manifest says
`mac := .catalyst`, which sets

```yaml
SUPPORTS_MACCATALYST: YES
DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER: NO   # the iOS bundle id (one app, one iCloud container)
SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD: NO
"CODE_SIGN_IDENTITY[sdk=macosx*]": "-"             # ad-hoc, to run locally; a team identity to ship
```

(the UI-test target gets the same, but for the bundle id), and builds with `-destination 'generic/platform=macOS,variant=Mac Catalyst'` (both architectures; the app
is at `…/Debug-maccatalyst/<App>.app`, its executable under `Contents/MacOS`). The generated C and the shim
have no architecture assumptions. Under Catalyst the window is resizable down to 390×640 points
(`sizeRestrictions`), and the privacy cover goes up only in the background: a Mac window is inactive
whenever another app is in front, and the Mac takes no app-switcher snapshots.

| capability | Mac Catalyst (native-demo, ad-hoc signed, arm64 and x86_64 under Rosetta) |
|---|---|
| `auth` | LocalAuthentication is available (Touch ID or the login password); not exercised by the selftest. Its sheet is another process's, and hiding the app does not dismiss it: an answer given after the app was hidden is dropped (team-signed, below) |
| `keychain.*` | Catalyst uses the data-protection keychain: an ad-hoc build has no keychain access group, so writes answer `status: -34018` (errSecMissingEntitlement) and reads `null`; a build signed with a team identity has one. An item behind the person's presence (`access`) has not been tried on a Mac |
| `clipboard.*`, `document.*`, `paths`, `documents`, `exclude-from-backup`, `open`, `build` | available (UIKit's pasteboard is the Mac's) |
| `mac.*` | only here, in an app with `menuBar := true` ("An app that goes on with its window closed") |
| `http.get` | available, SOCKS included (the SOCKS probe answers 200 with ATYP 3) |
| `ble.*` | CoreBluetooth is available; the app declares `NSBluetoothAlwaysUsageDescription` as on iOS |
| `bgtask.*` | handlers register, but the Mac runs no background tasks: `bgtask.schedule` answers `unavailable` (the system's `notPermitted`, renamed), `refreshStatus` answers what UIKit says (`available`) |
| `cloudkit.*` | available with the entitlement; the check reads it from the code signature (a Mac executable has no `__TEXT,__entitlements`), on both slices of a universal binary; ad-hoc builds cannot carry iCloud entitlements, so they answer `missingEntitlement` |
| view nodes | UIKit as on iPad: `share` and action-sheet `alert`s present as popovers from their control; `tabs` are UITabs in the sidebar-adaptable mode, a sidebar in the window; lists keep to a 720 pt column and other content to the readable width |

**A Mac app to ship.** TestFlight and the App Store take only an app in the App Sandbox. `macSandbox := some {}` puts the
Mac build in it, with the connections it makes allowed (`incoming := true`: those made to it too), and with a `team` signs
it, and the menu bar's bundle, with the hardened runtime. The app's files are then in
`~/Library/Containers/<bundle id>/Data`, and what the sandbox does not give fails at run time; generation refuses
`http.*` and `cloudkit.*` with nothing let out, and `ble.*` without `com.apple.security.device.bluetooth`. The Mac build's
entitlements are a file of their own, `build/<name>-mac.entitlements`, written by `ios-project`: the manifest's, with
push named `com.apple.developer.aps-environment`, then `macEntitlements` over them, where `null` takes one away. An
ad-hoc build needs that for push and associated domains, since a Mac does not start an app that claims them without
Apple's signature. `macCategory` is `LSApplicationCategoryType`. The release is `ios-release.yml` with `platform: macos`
(the root README, "Releasing an app").

**Headless runs.** A Debug build of any native app draws its window into the PNG named by
`LEANNATIVE_SNAPSHOT` (launch environment) half a second after each render, for runs that cannot capture the
screen; native-demo with `NATIVEDEMO_SELFTEST=1` runs the TCP echo, two background runs and every probe at launch and prints
each answer to stdout:

```
open -n --arch x86_64 --env NATIVEDEMO_SELFTEST=1 --env LEANNATIVE_SNAPSHOT=/tmp/demo.png \
  --stdout /tmp/demo.out ios/build/dd-catalyst/Build/Products/Debug-maccatalyst/NativeDemo.app
```

**Bluetooth with a real peripheral.** With `NATIVEDEMO_BLE_SERVICE=<service UUID>` in the launch
environment, native-demo's Probes tab gains a Bluetooth section: `BLE state`, and `BLE connect`, which
connects to the first peripheral offering that service (`ble.connect`, 90 s), logs its id and advertised
name (`name` in the answer) and closes the connection. Each answer is logged and printed to stdout as
`ble: …`. It says nothing else to the peripheral: a device's protocol is its app's. Without the variable
the app never touches Bluetooth, so CI and the UI tests are never asked for the Bluetooth permission. A
person runs it, since macOS or iOS asks them to allow Bluetooth the first time:

```
open -n --env NATIVEDEMO_BLE_SERVICE=13d63400-2c97-0004-0000-4c6564676572 --env LEANNATIVE_SNAPSHOT=/tmp/ble.png \
  --stdout /tmp/ble.out …/Debug-maccatalyst/NativeDemo.app     # a Ledger Nano X's advertised service
```

### The Xcode project, from a Lean manifest (`lean/LeanNativeShell/Manifest.lean`)

An app describes its Xcode project once, in Lean, and never writes `project.yml`. Its package has a module
outside the app's import closure (so none of it reaches the app) holding an `LeanNativeShell.Manifest`, and an
executable named `ios-project` running it:

```lean
-- NativeDemo/Project.lean
import LeanNativeShell.Manifest
open LeanNativeShell

def manifest : Manifest where
  name := "NativeDemo"                       -- project, target, scheme, product
  displayName := "Native Demo"
  bundleId := "art.fralex.leannative.nativedemo"
  mac := .catalyst                           -- or .designedForiPad, or .none (the default)
  uses := ["auth", "keychain.*", "http.get", "ble.*", "bgtask.*"]
  usage := [("NSFaceIDUsageDescription", "Shows that a Lean app can ask for Face ID."),
            ("NSBluetoothAlwaysUsageDescription", "Shows that a Lean app can connect to a Bluetooth LE peripheral.")]
  backgroundTasks := [("art.fralex.leannative.nativedemo.refresh", .refresh),
                      ("art.fralex.leannative.nativedemo.processing", .processing)]
  uiTests := some {}                         -- sources: ["UITests"], bundle id + ".uitests"

def main := manifest.main
```

```toml
# lakefile.toml
[[lean_exe]]
name = "ios-project"
root = "NativeDemo.Project"
```

`framework/native/ci/build-ios` (and so `ui-tests` and `ios-app.yml`) runs `lake exe ios-project` after
`ios_lean_sources.sh`: it writes the XcodeGen spec to `ios/build/project.json`, and XcodeGen generates
`ios/<name>.xcodeproj` with `ios/` as its root, writing `build/Info.plist` and, when there are any,
`build/<name>.entitlements`. The app's `ios/` keeps only what cannot be generated: its icon (an asset
catalog, `icon`), its UI tests (Objective-C XCTest) and whatever else it chooses to keep there (native-demo:
its UI-test fixture, `ui-before`, and the entitlements of a team-signed run). An app that still has an
`ios/project.yml` gets XcodeGen on that file, as before, and no manifest is run.

Where each key comes from:

- **The framework, always**: the sources (`build/native-shell` as `LeanNativeShell`, `framework/native/c` as
  `LeanNativeShim`, `build/lean-c` as `LeanC` at `-w`); `LNSceneDelegate` in `UIApplicationSceneManifest`,
  one scene; `UILaunchScreen`; `CLANG_ENABLE_OBJC_ARC` and `ENABLE_USER_SCRIPT_SANDBOXING`; Lean's headers
  (the app's toolchain's `include`, written under `$(HOME)` when it is there) and the shim's; the retargeted
  libraries (`LIBRARY_SEARCH_PATHS`, `OTHER_LDFLAGS`); `GCC_OPTIMIZATION_LEVEL` 3 and dead-code stripping;
  ad-hoc signing and arm64 only in the simulator; `GENERATE_INFOPLIST_FILE: NO`; the UI-test target's test
  kit, `TEST_TARGET_NAME` and the scheme that tests it.
- **The capabilities the app uses** (`uses`, names or families of the shell's capability table, checked
  against it): `usage` texts, `backgroundTasks` (`BGTaskSchedulerPermittedIdentifiers`, and
  `UIBackgroundModes` from their kinds: `fetch` for refresh, `processing` for processing),
  `iCloudContainers` (`com.apple.developer.icloud-container-identifiers` and `icloud-services` CloudKit),
  `push` (`aps-environment`, written as `development`: a distribution signing makes it `production`; and
  `remote-notification` among `UIBackgroundModes`),
  `keychainGroups` (`keychain-access-groups`). Generation refuses a manifest whose Info.plist or
  entitlements lack what a family it uses needs, and names the key:

  | uses | needs |
  |---|---|
  | `auth`, `auth.end` (`auth.*` is both) | `NSFaceIDUsageDescription` |
  | `ble.*` | `NSBluetoothAlwaysUsageDescription` |
  | `bgtask.*` | `BGTaskSchedulerPermittedIdentifiers`, and `UIBackgroundModes` with `fetch` or `processing` (not asked of an app whose identifiers are all wildcards: continued tasks) |
  | `cloudkit.*` | the `com.apple.developer.icloud-services` entitlement holding `CloudKit`, and an `icloud-container-identifiers` one |
  | `push.*` | the `aps-environment` entitlement, and `UIBackgroundModes` with `remote-notification` (both from `push := true`) |
  | anything else (`keychain.*`, `http.get`, `clipboard.*`, …) | nothing |

  The check reads the generated plists, so a key set through `info` or `entitlements` counts.

  `uses` is checked against the app's code too. build-ios hands generation the C Lean wrote for the app's
  import closure (`build/lean-c`, `--lean-c`), and every capability the shell has is looked for there as a
  string literal: a call names its capability as a string (`{ capability := "ble.connect", … }` in the typed
  clients, or the name an app passes itself), and Lean writes it into the C as it is. A capability the C
  names whose family `uses` does not cover is refused, naming the capability and its file. An entry of
  `uses` that nothing in the C covers is a warning only. A module the app imports but never calls still
  counts, so the check can ask for one entry too many, never one too few; a name built at run time
  (`"ble." ++ op`) is not seen. `unlisted` names families the app calls on purpose without their
  requirements: native-demo calls `cloudkit.*` with no iCloud container, to show the shell's
  `missingEntitlement` answer.

  `uses` (with `unlisted`) also decides what the shell can do. When it is not empty, generation prints
  `build/native-shell/LNCapabilities.m` again with only those capabilities (`capsFileFor`): without `auth`
  and without a `keychain.*` capability there is no LocalAuthentication, and without a `ble.*` capability no
  CoreBluetooth, so the app does not link a framework it never calls, and App Store Connect does not ask for
  its purpose string (ITMS-90683). (`keychain.*` brings LocalAuthentication for the context every Keychain
  read runs under, which allows no interaction: an app with `keychain.*` and no `auth` evaluates no policy,
  and generation asks it for no `NSFaceIDUsageDescription`.)
  Any other request answers `unknown capability`, which is why a name built at run time needs its entry
  in `uses`. An empty `uses` keeps every capability, as `leannative-shell` prints them.
- **The app**: `name`, `displayName`, `bundleId`, `team` (`DEVELOPMENT_TEAM`, signed automatically),
  `version` (`.fixed short build` into Info.plist, or `.settings marketing current`: `MARKETING_VERSION` and
  `CURRENT_PROJECT_VERSION`, which a release overrides with xcodebuild arguments), `deploymentTarget`
  (17.0), `xcodeVersion`, `mac`, `orientations` (iPhone, then iPad), `icon`, `resources`, `uiTests`.
- **Swift the app owns** (`swiftSources`, `.swift` files relative to `ios/`): an app's bridge to a framework
  with no Objective-C interface ([docs/BRIDGES.md](../../docs/BRIDGES.md)). They are compiled with the
  target like `nativeSources`, and written into Info.plist as `LNSwiftSources`, which is the app saying
  which Swift it means to have. `ci/check-no-swift` and `leannative-release verify-app` read it from the
  built app, so no workflow passes them anything: without the key they refuse any Swift, as before; with
  it they allow those files in the tree and in the build log, and the system's Swift libraries
  (`/usr/lib/swift`, `/System/Library`) linked, and still refuse any other `.swift` file tracked or
  compiled, a Swift library that is not the system's, and one bundled in `Frameworks`. Generation refuses
  a `.swift` file in `nativeSources` and an entry of `swiftSources` that is not one, so Swift is always
  declared a file at a time. A tracked file matches a declared one by the end of its path
  (`ios/Bridge.swift` is `Bridge.swift`; `../../libs/x/Bridge.swift` is `libs/x/Bridge.swift`), whole components
  only. An app with a hand-kept `project.yml`
  sets `LNSwiftSources` in its Info.plist itself. XcodeGen's default `SWIFT_VERSION` (5.0) applies unless
  `settings` says otherwise. Tried in Debug and Release for the simulator (the class survives dead-code
  stripping); not under Mac Catalyst, on a device, or through a release.
- **Anything the manifest does not model**: `info` (Info.plist keys), `entitlements`, `settings` (the app
  target's build settings) and `testSettings` (the UI-test target's) go over the generated values, and
  `spec` is merged into the whole XcodeGen spec last (objects key by key, anything else replaced), so any
  XcodeGen option, target or scheme setting is still the app's to set.

`make check` runs the manifest's tests (`lean/LeanNativeTest/Manifest.lean`): each family refused without its
key and accepted with it, unknown capabilities, and the generated spec, escape hatches included.

**`lean_initialize`.** Modules that import anything under `Lean` (LeanNative's JSON uses
`Lean.Data.Json`) call `lean_initialize()` first. The toolchain's version starts the whole
compiler, which an app neither needs nor links; the shim defines it as runtime start-up only.

## The C interface (`c/leannative.h`)

`leannative_boot` (once), `leannative_start`, `leannative_event(json)`, `leannative_drain`,
`leannative_cap_result(json)`, `leannative_wait`, `leannative_system(json)`. Every reply is `{"seq","view","caps"}`: the view in the
wire grammar of PROTOCOL.md and the capability requests queued since the last reply. Lean tasks post
host answers into a mutex-guarded inbox; a shell thread blocks in `leannative_wait` and the main actor
drains. Threads Lean did not create are registered (`lean_initialize_thread`) on first use.

**System events.** The shell reports what happens to the app, not to a control, through
`leannative_system`: `{"scene":"active"|"inactive"|"background"}` on every scene-phase change and
`{"captured":true|false}` when screen recording or mirroring starts or stops,
`{"bgtask":{"id":…,"kind":"refresh"|"processing","tag":n}}` when iOS launches one of the app's background
tasks and `{"bgtaskExpired":{"id":…,"kind":…,"tag":n}}` when it expires one. The app's `App.system` turns each into a
host message (or ignores it); Winnow stops networking in the background and hides recovery words while
the screen is captured.

**Background tasks.** iOS takes launch handlers only before the app finishes launching, so the shell
registers one for every identifier in the app's Info.plist `BGTaskSchedulerPermittedIdentifiers`, first
thing in `didFinishLaunching` (refresh tasks also need `UIBackgroundModes` `fetch`, processing tasks
`processing`). The app asks for a run with `bgtask.schedule`
(`{"id":…,"kind":"refresh"|"processing","after":s,"requiresNetwork":bool,"requiresPower":bool}`, all but
`id` optional; it replaces that identifier's earlier request; iOS decides when, and whether, it runs).
When the task launches the app hears `{"bgtask":…}`, does its work, and answers
`bgtask.complete {"id":…,"success":bool,"tag":n}` with the launch's `tag`. On expiration it hears
`{"bgtaskExpired":…}` and should stop and complete; a task still pending one second later is completed by
the shell with `success: false` (a later `bgtask.complete` answers `{"ok":false,"error":"notPending"}`).
An expiry that comes after the app has answered needs no second answer: one could only end a task launched
since. A launch of an identifier ends the task still pending under it, and the tag is what keeps the old
task's run from ending the new one: each launch has its own (a serial), and a `bgtask.complete` with a
`tag` that is not the pending launch's answers `notPending` and leaves that task alone. That covers a run
that finishes on its own after iOS launched its successor but before the app heard of it, which nothing in
the app can tell apart. A `bgtask.complete` without a `tag` completes whatever task is pending under its
identifier, as before tags. `bgtask.refreshStatus` answers
`{"status":"available"|"denied"|"restricted"}` (Background App Refresh). A system event that arrives
before the store has started (a task launched early) starts it. The simulator refuses every request
(`bgtask.schedule` answers `unavailable`), so launches and expirations can only be exercised on a device,
where Xcode's debugger launches a scheduled task with
`e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"…"]`
(`framework/native/ci/device-run` does, below).

**Continued processing** (iOS 26, `BGContinuedProcessingTask`). The tasks above run when iOS sees fit,
often hours later. Work a person started and is waiting for (an export, a first sync) is the other kind: asked
for while the app is in front, it keeps running after they leave the app, and iOS shows its title, subtitle and
progress in a Live Activity where they can cancel it. In the manifest it is a wildcard identifier of kind
`.continued` (`("<bundle id>.work.*", .continued)`, which asks for no background mode); each piece of work then
has its own identifier under it. `bgtask.continue {"id","title","subtitle"?,"strategy"?}` registers that
identifier (once: iOS allows these after launch, and ends an app that registers one twice) and submits it;
iOS starts it at once or queues it (`"strategy":"fail"`: refuses instead, `immediateRunIneligible`). The launch
is the same system event, `{"bgtask":{"id","kind":"continued","tag"}}`. From then on the app reports
`bgtask.progress {"id","tag","completed","total","title"?,"subtitle"?}` as the work advances (iOS expires
continued work that reports none, and the shell never reports it whole: the end is `bgtask.complete`'s), and
answers `bgtask.complete` when it is done. `{"bgtaskExpired":…}` is the person's cancel or iOS taking the time
back. Before iOS 26 and on the Mac `bgtask.continue` answers `unavailable`, and the work is the app's to carry
on as it did. What the shell does here is compiled by every build and has not yet been run on a device.

**Running the work: `LeanNative.Native.BackgroundRun`** (optional; import it). A `BackgroundRun` is one job
that may be expired at any moment: it linearizes start, expiry and the work's end under one lock,
delivers its completion at most once (exactly once when started or expired), and, when expiry wins
while the work runs, cancels the work (`IO.cancel` plus the app's `cancel` hook) and completes only after
the work and its `cleanup` have returned, so a late success is never reported. Cancellation is
cooperative: work that checks neither `IO.checkCanceled` nor anything its hook can interrupt keeps
running, and so does the wait for it. `BackgroundTasks` keeps the runs by identifier: `launch fx id config (tag := e.tag)`
on `{"bgtask":…}`, `expire id e.tag` on `{"bgtaskExpired":…}` (an expiry with no run answers nothing),
each run answering `bgtask.complete` with its outcome and its launch's tag, except a run a later launch of
its identifier superseded, which answers nothing (the shell has ended its task); `BackgroundTasks.systemEvent?`
reads both events, tag and all. The module documentation states every race and
failure case, and `LeanNativeTest/BackgroundRun.lean` (`make check`) tests each one with gates. native-demo
runs iOS-launched tasks through it, and its selftest runs one run to completion and one past
its deadline (verified on the iOS 27 simulator and under Mac Catalyst on arm64 and x86_64). These are
tests, not proofs.

## Capabilities (`lean/LeanNativeShell/Capabilities.lean`)

What only iOS can do, by name, for any app: `auth` (Face ID / passcode; a failure answers the `LAError` as
`name` and `code` beside the system's text, so a cancellation is told from a denial; with `keep` a yes is kept
for the Keychain reads that follow, and `auth.end` ends it: "An item behind the person's presence" below), `build` (`{"debug":…}`: test hooks read their launch environment only in a Debug build, `#if DEBUG`), `keychain.get/set/add/delete/clear/protect/attributes` (`clear` empties a service: a test namespace's reset; `add` creates an
item only if there is none, one `SecItemAdd` that answers `-25299` with `"exists":true` otherwise, where
`set` replaces whatever is there, in place: `SecItemUpdate`, and `SecItemAdd` only when there is no item, so a
write the Keychain refuses leaves the old value)
(`get`, `set`, `add` and `delete` answer the `OSStatus` too, `-25300` for no such item; the simulator build is ad-hoc signed, since an unsigned app has
no Keychain entitlement and every write fails with -34018; items are this device only unless the request
says `synchronizable`: true, which names iCloud Keychain items instead, accessible while unlocked, and
matches only those; `set` takes raw bytes as `hex` in place of a UTF-8 `value`, and `get` with `hex`: true
answers `{"hex":…|null}`, for keys that are not text),
`document.put/drop` (HTML and its images for the node `document`), `clipboard.get/set` (`set` takes `localOnly` and `expiresIn` seconds: kept off Universal Clipboard and
cleared after that time), `paths`, `exclude-from-backup` (with `complete`: also `FileProtectionType.complete`), `documents` (the Documents path, for Lean's file I/O), `http.get` (HTTPS through
URLSession: ephemeral; a redirect is followed only within its origin, the same scheme, host and port (the
scheme's own port when none is written), so never https→http and never to another port of the same host, and
the answer is then the redirect itself; a body over `maxBytes` answers `tooLarge` as soon as it is known to
be, by the length the server declares or by the bytes as they arrive, and the transfer is cancelled there, so
no more than `maxBytes` of a body is ever held — Lean's runtime has no TLS; with
`"socks":{"host":…,"port":…}` the request goes through that SOCKS5 proxy, a Tor daemon say: the hostname
is sent to the proxy unresolved, there is no fallback to a direct connection, request and resource time
out after 90 s and 180 s, and a host that is not a string or a port outside 1…65535 answers
`{"error":"bad-proxy"}`; a system error answers its text with its `code` and `domain`),
`open` (a URL outside the app), `device` (the kind of machine, `{"idiom":"phone"|"pad"|"mac"}`: a Mac is a Mac
Catalyst build or the iPad app on a Mac, so an app can lay itself out for a window and a keyboard, in columns
say), `conditions` (what the device runs on at this moment, `{"power":"charging"|"full"|"battery"|"unknown","lowPower":bool,"network":"wifi"|"wired"|"cellular"|"other"|"none"|"unknown","expensive":bool,"constrained":bool}`:
the battery's state, Low Power Mode, and the system's network path with its expensive (cellular, a hotspot) and
constrained (Low Data Mode) marks; a simulator's power is `unknown`; asked when wanted and nothing is watched
afterwards, so an app can keep heavy work for when the person is on power and Wi-Fi), `appearance` (`style`: `light`, `dark` or `system`: every window drawn so now, and remembered so the next launch's first frame is too, for an app that offers the choice in its settings; ask again at launch with the app's own saved choice), `timezone` (the device's zone: its identifier and its seconds east of UTC, now or
at `at` in Unix seconds, so a list can say `09:12` as the person's clock does; ask again when the app comes back
to the front, since a person travels), `webauth` (a sign-in in the system browser, `ASWebAuthenticationSession`: the
URL to open and the callback it ends at, https — iOS 17.4 and later, the host among the app's `webcredentials:`
associated domains — or a custom scheme; answers `{"ok":true,"url":…}`, the callback URL with its query, or the
`ASWebAuthenticationSessionError` as `name` and `code`, `canceledLogin` when the person closes the sheet; one at a
time, and the browser's cookies are shared unless `ephemeral`), `bgtask.schedule/complete/refreshStatus/continue/progress` (background tasks, above),
`cloudkit.account/query/save/load/delete` (below), `push.register/unregister/permission/ask/complete` (Apple's push notifications, below), and Bluetooth Low Energy by service and characteristic UUID: `ble.state`,
`ble.scan` (the peripherals advertising a service within a few seconds, with name and RSSI, without
connecting: a nearby device offered before anything is opened), `ble.connect` (a peripheral the system already holds connected, else the first a scan finds; answers its
characteristics), `ble.subscribe` (notifications on; iOS pairs here, so it may wait on the user),
`ble.write` (hex, with or without response), `ble.read` (the next notified value, in arrival order per
characteristic) and `ble.close`. Framing and UUIDs are the app's (a Ledger's transport is Winnow's Lean);
the central manager is made on the first `ble.*` request, so an app that never uses Bluetooth never asks
for it, and an app that does declares `NSBluetoothAlwaysUsageDescription`. The app asks with
`Effects.cap name args k`; the answer comes back as the host message `k result`.

**CloudKit.** Records in the private database of the app's default container (or `container`, an
identifier), default zone. A field is a string, a number, `{"date":s}` (seconds since 1970), `{"hex":…}`
(bytes) or a list of those; a record answers as
`{"name":…,"type":…,"fields":{…},"modified":s|null,"tag":…|null}`, with an asset field as `{"asset":true}`
and a reference as `{"ref":name}`. One asset per record travels as bytes (hex), under `assetField`
(default `asset`).

| request | answer |
|---|---|
| `cloudkit.account {}` | `{"status":"available","user":recordName}`, or `noAccount` / `restricted` / `couldNotDetermine` / `temporarilyUnavailable` with `"user":null` |
| `cloudkit.query {"type","equals"?:{field:value},"sortBy"?,"ascending"?,"keys"?:[…],"limit"?}` | `{"records":[record…],"more":bool}` (cursors followed up to `limit`, default 100, at most 500) |
| `cloudkit.save {"type","name","fields"?:{…},"asset"?:hex,"assetField"?}` | `{"ok":true,"record":record}`: made or updated, only the given fields change (`changedKeys`), atomically |
| `cloudkit.load {"name","maxBytes"?,"assetField"?}` | `{"record":record,"asset":hex\|null}`; an asset over `maxBytes` (32 MiB) answers `{"error":"tooLarge"}` |
| `cloudkit.loadMany {"names","files"?,"maxBytes"?,"assetField"?}` | `{"records":[…],"directory"?}`: one request for up to 200 records, answered for each name in the order asked: `{"name","record","asset":hex}`, or with `files` `{"name","record","file":path}` (a copy in `directory`, under the temporary directory, the caller's to remove once read), or the record's own error `{"name","error",…}` (`notFound` only when CloudKit says the record is not there, `tooLarge`, `noAnswer`, or CloudKit's word with its `retryAfter`). An asset as a file does not cross the bridge as text twice its size |
| `cloudkit.delete {"name"}` | `{"ok":true}`, also when there was no such record |

Errors are `{"error":name,"code":n,"detail":…,"retryAfter":s?}`, the name being the `CKErrorCode` case in
lower camel case (`notAuthenticated`, `networkUnavailable`, `networkFailure`, `serviceUnavailable`,
`requestRateLimited`, `zoneBusy`, `quotaExceeded`, `serverRecordChanged`, `permissionFailure`,
`limitExceeded`, `accountTemporarilyUnavailable`, …), except `notFound` for an unknown item; a partial
failure answers its record's own error; `badArgs` is a malformed request. An asset goes up from a
temporary file written with complete file protection and removed when the save ends. The app needs the
iCloud entitlement with CloudKit (`com.apple.developer.icloud-services` `[CloudKit]` and the container in
`com.apple.developer.icloud-container-identifiers`; `iCloud.<bundle id>` for the default container).
Without it CloudKit kills the app when the container is made (a trap, not a catchable exception), so the
shell first reads the app's own entitlements from its signature — iOS has no public API for them: the
simulator build carries them in the executable's `__TEXT,__entitlements` section, a device build in the
entitlements blob of the code signature — and when they lack CloudKit or the container, every
`cloudkit.*` request answers `{"error":"missingEntitlement","detail":…}` without touching CloudKit. (In the
simulator, native-demo answers `missingEntitlement`; built with the entitlement it answers
`{"status":"noAccount","user":null}` and a query `notAuthenticated`.)

**Push notifications** (`lean/LeanNativeShell/Push.lean`). For an app whose server sends it notices through
Apple. The manifest says `push := true` (the `aps-environment` entitlement and `remote-notification` among
`UIBackgroundModes`) and lists `push.*` in `uses`; Push Notifications must be on for the App ID at Apple,
which signing does not do for you. **Only such an app has any of this**: the class, the app delegate's push
methods and the UserNotifications import are printed into `LNCapabilities.m` only when a `push.*` capability
is selected, because Apple reads a binary for those methods and writes to the developer of one that has them
and no entitlement.

- `push.register` answers `{"token":hex,"environment"}`: the device's token, and `development` or
  `production`, read from the app's own entitlement, which says which of Apple's gateways the token is for (a
  server that sends to the wrong one is refused). Without the entitlement it answers `missingEntitlement` and
  asks Apple nothing; `failed` is Apple's refusal, `timeout` no word from Apple in thirty seconds.
- `push.unregister` tells Apple to send the app nothing more (and Apple tells a server that still sends
  that the token is dead): for an app that leaves when its server cannot be told.
- `push.permission` answers `{"status"}` (`notDetermined`, `denied`, `authorized`, `provisional`,
  `ephemeral`), and `push.ask {"alert"?,"sound"?,"badge"?}` puts the system's question, which iOS shows once:
  ask from something the person did. A notice that carries `content-available` wakes the app whatever the
  person answered; the answer decides only what is shown.
- **A notice that carries `content-available`**, waking the app if it is behind, is the system event
  `{"push":{"tag","state","payload"}}`: `state` is `active`, `inactive` or `background`, `payload` the notice
  as the server sent it (`aps` and the server's own keys), less what JSON cannot carry. iOS waits about
  thirty seconds: answer `push.complete {"tag","result"}` (`newData`, `noData`, `failed`). At twenty-four
  seconds the app is told `{"pushExpired":{"tag"}}` and a second later the shell answers `failed` itself;
  `push.complete` is then `{"ok":false,"error":"notPending"}`.
- **A notice that arrives with the app in front** is `{"pushPresented":{"payload"}}`, and shows no banner.
- **A notice tapped** is `{"pushOpened":{"payload"}}`, with the app running or started by the tap.
- One notice can be several of these (in front with `content-available`: presented and received; woken and
  then tapped: received and opened), so an app does its work once.
- `LeanNative.Native.Client.Push` is the typed client, and `Push.event?` reads the three events from
  `App.system`.

The class's bookkeeping is `PendingNotices` in Lean (a notice is answered once: `finish_once`), run by
`make check`. The Objective-C is compiled by native-demo's builds, and no CI machine can send a notice. Run
by hand in the simulator (iOS 26.5, native-demo built with `push := true`, `xcrun simctl push`): the token,
and a notice arriving with the app in front. **Not run anywhere yet**: a notice received behind, its answer
and its expiry, and a tap. The simulator does not deliver a `content-available` notice to the push method at
all (it runs a plain background fetch), so those wait for a device. In the simulator as committed,
native-demo, which has no entitlement, answers `missingEntitlement`. A Mac Catalyst build's entitlement key
is thought to carry the `com.apple.developer.` prefix, which the shell also reads and the manifest's field
does not write: not tried.

**An item behind the person's presence (`access`, `keychain.protect`, `keychain.attributes`, `auth` with `keep`,
`auth.end`).** By default a Keychain item is readable by any code in the app while the device is unlocked, and
the app's own `auth` is the only thing between that code and the value. An item stored with `"access":"userPresence"`
is behind an access control instead (`SecAccessControlCreateWithFlags`: `kSecAccessControlUserPresence` over
`WhenUnlockedThisDeviceOnly`, in place of the protection class): the Keychain itself gives its value only after
Face ID, Touch ID or the passcode. All of it is additive: a request without `access`, `context` or `keep` is
sent and answered exactly as before.

| request | arguments added | answer |
|---|---|---|
| `keychain.add` | `access`: `"userPresence"` | as before, and `"access":"userPresence"` when it added the item; `-50` (`errSecParam`), the Keychain untouched, with `synchronizable` or any other `access` |
| `keychain.set` | none | with `access`, `-50`: `set` makes no such item; over an item that is one, `-25308`, the item as it was: `set` rewrites none (replace its value with `delete` then `add`) |
| `keychain.protect` | `key`, `service`?, `access`? (`"userPresence"`, the only one) | `{"ok","status","changed"}`, and `"access":"userPresence"` with `ok`: an item that is there is put behind the access control in place. Its attributes are read (never its value); if it is one already, `changed` is false; otherwise one `SecItemUpdate` sets the access control. It never deletes, never adds again, and a refusal leaves the item as it was and answers the status (`-25300` no such item, `-50` a `synchronizable` one) |
| `keychain.attributes` | `key`, `service`?, `synchronizable`? | `{"status","accessible","userPresence","synchronizable"}`: what protects the item, never its value, so nobody is asked. `accessible` is the protection class (`whenUnlocked`, `whenUnlockedThisDeviceOnly`, `afterFirstUnlock`, `afterFirstUnlockThisDeviceOnly`, `whenPasscodeSetThisDeviceOnly`, another as the system names it, or null); `status` `-25300` for no such item, the rest then null and false |
| `keychain.get` | `context`? (a kept authentication's id) | as before; `-25308` (`errSecInteractionNotAllowed`) for an item behind the person's presence when `context` is absent, has ended or never was |
| `auth` | `keep`? (seconds; the shell allows at most 60) | as before; with `keep`, a yes is `{"ok":true,"context":"<id>"}` |
| `auth.end` | `context` | `{"ok":true}`, also when that authentication had ended or never was |

*The Keychain capability never asks the person, and never holds the main thread for an answer.* Capabilities
run on the main thread, and a Keychain call that needs an authentication it does not have would otherwise put
up the system's sheet from inside the call and wait there. So every `keychain.get` and `keychain.attributes`
names an authentication context (`kSecUseAuthenticationContext`), and so does every update of an item that is
there (`set`, `protect`): the kept one a live `context` names, else a new `LAContext` with
`interactionNotAllowed`. What the Keychain would have asked for, it refuses with `-25308`. A request that names
an id that has ended, or never was, is a request that names none. The app asks, once, with `auth`.

*One answer for the reads that follow.* `auth` with `keep` keeps the `LAContext` the person answered, under an
id nobody can guess (a UUID), in a table of the shell's on the main thread. It ends, invalidated
(`[LAContext invalidate]`) and forgotten, at the first of: `auth.end`; its time, `keep` seconds after the
answer; and the app entering the background (`UIApplicationDidEnterBackgroundNotification`, and the scene's).
Not when the app resigns active: the Face ID sheet itself does that. Any number of reads may use it while it
lives. The kept context is itself made to allow no interaction, so a read under it that it did not satisfy is
refused rather than asked again: one answer is one prompt. An answer given once the app is in the background
keeps nothing (`{"ok":true}` with no `context`), and `keep` of 0 or less asks for nothing.

*How an item is known to be one.* An item's access control cannot be read back through any public API. On a
device the Keychain says it another way: to a query that allows no interaction it gives nothing of such an
item, not even its attributes, and answers `-25308`. While the device is unlocked (protected data is
available) the shell reads that refusal as the item being behind an access control: `attributes` answers
`userPresence` true with `accessible` null, `protect` answers that it changed nothing, and `set` refuses.
While the device is locked the same status says only that it is locked, and is answered as it is. This was
seen on an iPhone 17 Pro Max (2026-11-18): the first build read the attributes of a protected item, was
refused, and so failed a second `protect`. The shell also writes a marker with the access control,
`kSecAttrGeneric` = the UTF-8 bytes of `user-presence`, which is what a simulator, whose Keychain gives the
attributes, is read by. What holds the value is the access control.

*A device without a passcode* cannot hold such an item: `add` and `protect` answer the Keychain's status
(`-25293` is expected; no device has been tried without one) and store nothing unprotected: there is no
path on a device that stores the item in the plain class instead. *A simulator* is not a device here, in two ways, both seen on the
iOS 27.2 simulator (Xcode 27.2). Its Keychain takes the access control and then gives the value without any
authentication, with or without Face ID enrolled: `add`, `protect` and `attributes` answer as on a device, and
a read without a context is **not** refused (only the shell's own refusal of `set` over such an item is the
same). Its `auth` asks, too: for the passcode in a sheet nobody can answer when Face ID is not enrolled, or
for a face that `notifyutil -p com.apple.BiometricKit_Sim.pearl.match` supplies when it is (with which the
kept context's reads were seen to work there). And for a simulator whose Keychain refuses the access control for want of a passcode (`-25293`), the
shell stores the item in the plain class, there only (`#if TARGET_OS_SIMULATOR`), and answers
`"access":"unlocked"`, as `auth` notes a simulator without a passcode; no simulator here did. So that the
Keychain refuses an unauthenticated read is a device's to show (`keychain-user-presence`, below).

**Typed clients: `LeanNative.Native.Client.*`** (optional; import them). `Client.Auth`, `Client.WebAuth`, `Client.Keychain`,
`Client.Http`, `Client.CloudKit`, `Client.Push` and `Client.Bluetooth` build each capability's arguments from a typed
request and read its answer into a typed result or a `Client.Error`: `denied`, `cancelled`,
`unsupported` (an unknown capability, the platform, a missing entitlement), `malformed` (never read as
a successful default) or `failed`, keeping the shell's error name, code, domain, text and whole answer.
`Keychain.add` is the only create-only operation, and it is the atomic `keychain.add`, never a read
then a write. An `Item` with `access := .userPresence` is one behind the person's presence: `Keychain.add`
stores it so (`addApplied` also says what the shell gave it), `Keychain.protect item` upgrades one that is
there (whether it changed anything), `Keychain.attributes item` reads what protects it,
`Auth.authenticate reason (keep := some 30)` answers with a `context`, `Keychain.get item (context := some id)`
reads under it, and `Auth.end id` ends it. The raw `Effects.ask`/`cap` stay for everything else. The `name`/`code` of `auth`, the
`status` of `keychain.get`, `keychain.add`, and the `code`/`domain` of `http.get` are additions to the
answers above that leave every existing field as it was. `LeanNativeTest/Clients.lean` (`make check`) reads
`LeanNativeTest/fixtures/clients.json`, written from this section and the capability table rather than from
the decoders, and checks that every capability it names is one the shell offers; native-demo's selftest
calls them against the shell (iOS 27 simulator: `add` then `alreadyExists`, read, delete; `set` making an
item and then replacing its value, and one `add` made; Mac Catalyst
ad-hoc: Keychain writes `unsupported`, -34018), and `http.get` and `http.request` against two servers of its
own on two ports of 127.0.0.1: a redirect within the origin followed, one to the other port answered as the
302 it is, a body declared over `maxBytes` refused though the server never sends it, and a body without an end
refused with the server's sending cut short. The clients check what the shell answers, not what the
platform did: the native side stays trusted.

`http.request` uses the same ephemeral session, redirect policy and `maxBytes` bound as `http.get`. It accepts GET, POST,
PUT, PATCH and DELETE, string headers, and an optional hex-encoded body of at most 1 MiB. The typed
client is `LeanNative.Native.Client.Http.send`, in its own module
(`LeanNative.Native.Client.HttpRequest`, so an app importing `Http` for `get` alone need not list
`http.request` in `uses`); applications supply their own authentication headers. `app.invoke` calls an
optional app-owned Objective-C class named `LeanNativeAppCapabilities` with the class method
`run:answer:`. It is useful for a staged port of an existing native library: the app declares the
capability in `uses`, adds its bridge through `Manifest.nativeSources`, and can keep the model and views
in Lean while moving the library a module at a time. Without the class, the shell answers `unsupported`.

**Apple's machine learning, and other bridges.** The shell has no ML capability; an app reaches the
frameworks through `app.invoke`, its `LeanNativeAppCapabilities` class calling them. Core ML, Vision,
NaturalLanguage, Speech and SoundAnalysis have Objective-C headers in the iOS 27.2 SDK, so running a
model, recognizing text or tagging a sentence is a few lines of Objective-C and a JSON answer: run the
request off the main thread and answer on the main queue, as `http.get` does, and bundle a compiled model
(`.mlmodelc`) through `resources`. Images cross as hex in the JSON, which suits a photo, not a camera's
frames. Foundation Models (the on-device language model) is Swift only (its SDK ships a `.swiftmodule` and
no headers), so its bridge is a Swift file: the same class, named for Objective-C
(`@objc(LeanNativeAppCapabilities)`). That builds and answers as the manifest and
`build-ios` are (a scratch copy of `examples/simple`, iOS 26.5 simulator). The manifest names it in
`swiftSources`, not `nativeSources`, which is what lets it past `ci/check-no-swift` and `leannative-release
verify-app` (the manifest, above).
[docs/BRIDGES.md](../../docs/BRIDGES.md) lists the capabilities that need a bridge of either kind, what
each bridge has to get right and how each is tested.

**Scoped effects: `LeanNative.Native.EffectScope`** (optional; import it). A scope is a part of the app's
life whose effects end together (an open document, an account, a screen): the app `capture`s a token
when work starts and `invalidate`s the scope when that part ends. Invalidation is monotonic; `spawn`
checks the token and registers the task in one step, so a task either never starts or is cancelled and
drained by the invalidation that makes its token stale (`invalidateWithoutWaiting` does the same without making the caller wait); `deliver` drops late results; and
`authenticated` checks the token before the prompt and, after the answer, starts the protected work
through `spawn`, answering `done`, `failed`, `denied`, `cancelled`, `error` or `stale` with the stage. A
validity check does not make later I/O atomic with invalidation, and invalidation cannot undo an
external effect that has started: the module documentation names the linearization points.
`LeanNativeTest/EffectScope.lean` (`make check`) tests invalidation before a spawn, during registration (300
racing rounds), while awaiting authentication, after the answer, during the work, repeatedly, late
replies, failures and cancel-and-drain; `EffectScope.Model` proves only that the pure epoch rule leaves
earlier tokens stale. native-demo's Face ID button runs in a scope that its going to the background ends.
## UI tests: `framework/native/ci/ui-tests` and the XCTest kit (`testkit/`)

`ui-tests` runs an app's XCUITest target on a simulator it creates and deletes, with a recording and
`device.json` and `run.json` (what was tested, recorded as the run starts); the recording is one
`recordVideo` of the screen simctl names `primary` (`ci/sim-screens`): left to choose, recordVideo has
taken a two-screen iPhone Duo's other screen (one frame for a whole run), and two recorders at once left the
primary one empty. `recording.json` lists the screens, the one recorded and the recording's length against
the run's, and the CI log warns when it is truncated; `UI_BEFORE` / `UI_AFTER` set
up and take down a fixture, and each `KEY=VALUE` line `UI_BEFORE` leaves in `<UI_OUT>/test-env` reaches the
tests' environment. Run native-demo's:

```
APP_DIR=examples/native-demo APP_ROOT=NativeDemo SCHEME=NativeDemo \
  UI_BEFORE="$PWD/examples/native-demo/ios/ui-before" framework/native/ci/ui-tests
python3 -I framework/native/ci/export-evidence examples/native-demo/ios/build/ui-tests /tmp/demo-evidence
```

`UI_PLATFORM=maccatalyst` (with `LEAN_X86_64_PREFIX`, as for the Catalyst build) runs the same target as a
Mac Catalyst app on the Mac itself, in its logged-in session: the tests move the real pointer and type on
the real keyboard, so it is for a CI runner, not a Mac in use. `run.json` records the platform as
`Mac Catalyst` and `device.json` the Mac (model, macOS version and build, architecture); the recording
is `screencapture -v` (stopped at the end, never left to hold the run open), converted to `<name>.mp4` by `avconvert`, and needs the Screen Recording
permission (`recording.log` says why there is none). `export-evidence` refuses a run whose `run.json`
platform and result bundle disagree, so a Catalyst run is never recorded as a simulator run or the
reverse.

`testkit/LNTest.{h,m}` are Objective-C helpers for any app's UI-test target, and only for it (a manifest
with `uiTests` adds the directory to that target's sources, and to no other): the app
never links XCTest. `LNElement` finds a node by the identifier the app gives it (`Html.identified`);
`LNTap`, `LNType` (replaces a field's text), `LNWait`, `LNExpectDisabled` and `LNExpectMissing` check
their preconditions first (the element appears, within `LNAppearTimeout`, scrolling for it if a list has
not made it yet; it can be brought into view; it is enabled within `LNEnabledTimeout`) and, when one
fails, record an XCTest failure at the caller's line and return NO without acting; `LNShot` attaches a
screenshot and writes it only where an explicit `LNScreenshots` says (`inDirectory:`, `fromEnvironment:`,
`attachmentsOnly`). `LNText` reads a label without the shell's zero-width wrap points; `LNPoll` and
`LNScrollTo` are the building blocks.

| helper | iOS (device, simulator) | Mac Catalyst |
|---|---|---|
| `LNTap` | tap | click |
| `LNScrollTo` (and the scrolling in the actions) | a drag in the middle of the screen | the scroll wheel over the window |
| `LNType` | tap, delete the old text, type, then the shell's Done bar or return | click, Command-A, type (the field keeps focus) |
| `LNSwipeAction` (a row's `decor.swipe`) | a drag across the row, then the action | not there: a Mac swipes with a trackpad |
| `LNOpenMenu`, `LNMenuItem`, `LNMenuAction` (a row's `decor.menu`) | a long press, then the item | a right click, then the item |
| `LNPressKey` (`decor.key`) | the key on a hardware keyboard | the key |
| `LNElement` | the element with the identifier | the same, never an item of the menu bar (a Mac names one after its title, and a key's item has its node's label) |
| `LNWait`, `LNExpect*`, `LNShot`, `LNText`, `LNPoll` | the same | the same |

native-demo's `UITests/NativeDemoUITests.m` drives them against its real controls: a counter, text
replacement and clearing, a control the view disables, missing and disabled controls (the failures are
expected and the test checks nothing was tapped), the last button of a list below the fold, Face ID in the
session's EffectScope ended by going to the background (the system's dismissal or a dropped stale answer),
screenshots written and refused, a row's swipe actions and its context menu, keys (a button's, a bar
button's, an input's, and cmd-[ back from a screen), a chosen row scrolled into view by as little as it takes,
a row's click with a modifier key held, a list scrolled to its end and back, and the selftest through the shell
(two BackgroundRuns, an EffectScope drain, the typed clients, HTTP redirects and `maxBytes`, the Keychain).

### Journeys: UI tests as Lean programs on the host

An app can write its UI tests in Lean instead (`LeanNative.Journey`, framework/lean/LeanNative/Journey.lean):
a journey executable runs on the Mac and sends each step (`launch`, `tap`, `press`, `type`, `text`, `waitFor`,
`shot`, …) to `testkit/LNDriver.m`, one XCUITest the same for every app, which carries it out with the kit's
checks and answers. The checks are the journey's, in Lean, against whatever the host has: the app's own
`update`, a node, a file. `ui-tests` runs it when given `UI_JOURNEY` (the executable): it starts it once
`UI_BEFORE` has run (test-env's lines are in its environment), waits for `<UI_OUT>/driver-port`, and runs
`xcodebuild test -only-testing:<SCHEME>UITests/LNDriver/testDrive` with the port. A failed journey is an
XCTest failure with its message, the next journey still runs, and `journeys.json` has each one's result and
time; `shot` writes `<UI_OUT>/screenshots/<name>.png` and attaches it. Without the port the driver skips, so
an app's Objective-C tests run as before. Simulator only for now: the Mac Catalyst test runner is sandboxed.
native-demo's are `NativeDemo/Journeys.lean`: the same counter, typing, refusals, scrolling and screenshots
as its Objective-C tests, and more: finding by a button's or an alert's label, a stepper held down (`press`), the
Home button and back (`home`, `activate`) and `digits`:

```
(cd examples/native-demo && lake build journeys)
APP_DIR=examples/native-demo APP_ROOT=NativeDemo SCHEME=NativeDemo \
  UI_JOURNEY="$PWD/examples/native-demo/.lake/build/bin/journeys" framework/native/ci/ui-tests
```

`ios-app.yml` takes `ui-journey:`, the name of the app package's executable, then any journey names: built, then run as `UI_JOURNEY` (`ui-journey: journeys demo` runs only `demo`).

**One snapshot per look.** Every `XCUIElementQuery` makes the app walk its whole accessibility tree, fetching each
element's attributes, on its main thread; a step that asked `exists`, `hittable`, `isEnabled` and then tapped
paid that four to six times, and a journey's time was mostly those walks. `LNDriver` instead takes one snapshot
of the whole app per look (`-snapshotWithError:`, the same walk, once) and finds the element in it: identifier,
label, frame, type, enabled, and what is drawn over it (an alert, a sheet, the keyboard, a later window showing
something there). A tap is then a touch at the middle of the element's visible part (`XCUICoordinate`), once two
looks 50 ms apart agree on its frame (nothing is carrying it), with no element to resolve again. A read (`text`,
`exists`, `state`) is one look, under 50 ms. A refusal names what is on screen (the identifiers and labels the
snapshot holds), so a journey's author sees what the step could have named, and every answer carries how many
looks it took (`journeys.json` and the log show each command's count, time and looks). Measured on Winnow's five
journeys on one Mac: 327 s through element queries, 262 s with snapshots, every journey faster, taps from
1.4 s to about 1.2 s (what remains in a tap is XCTest's wait for the app to go idle before and after the touch),
scrolls from 2.4 s to 1.5 s, `text` from 0.4 s to under 0.1 s. XCTest's idle waits stay: skipping them (a
private interaction option, tried with either bit) had touches land during a screen's transition, which UIKit
drops, and journeys lost taps.

**On a simulator only.** Journeys drive the real app: its renderer, its shell, real touches. What a person
cannot do through the screen (make a capability fail, send a malformed answer) is a unit test of the code that
handles it, as the typed clients' fixtures are (`LeanNativeTest/Clients.lean`). Which of the app's Lean a run
executed is LeanCov's to measure, a separate tool: with `LEAN_COV_FILE` and `LEAN_COV_SITES` set, `ui-tests` and
`Journey.launch` pass them to an instrumented simulator build ([docs/JOURNEYS.md](../../docs/JOURNEYS.md#coverage)).

CI runs them on both platforms (check.yml; [docs/CI.md](../../docs/CI.md) has what runs where): its `old-stack`
job on an iOS simulator for every push to `main` (a pull request runs only `simple`'s journey there, as a smoke
test), and `ui-catalyst` nightly under Mac Catalyst on a GitHub-hosted macOS runner (an arm64 virtual Mac), each
with its evidence exported. Under Catalyst every test runs but Face ID and the swipe: the click and Command-A
paths, a row's click with a modifier key, the scroll wheel where a list runs past the window, the selftest
through the Mac shell (an ad-hoc Mac app has no keychain access group, so its typed Keychain calls answer
`unsupported status -34018`), and the screenshots, which the sandboxed Mac test runner writes to its own
temporary directory (the evidence takes them from the result bundle). The selftest also runs by hand on a Mac as
below, and on a device with `ci/device-run`. Not run under Catalyst: `auth`, whose prompt is the Mac's password sheet in
another process that going to the background does not dismiss, on a runner with no Touch ID; background
tasks, which the Mac never launches (`bgtask.schedule` answers `unavailable`); Bluetooth; and anything
needing a team-signed build in CI (iCloud, a keychain access group).

**Team-signed, on a Mac of your own.** A development build signed with your team gets a keychain access
group, and the Keychain answers as on iOS (native-demo's selftest: `add` then `alreadyExists`, read,
delete; checked on an M5 Max with macOS 27.0.1 and Xcode 27.1). Pass the signing as build settings, so
nothing committed changes; with no `-allowProvisioningUpdates`, Xcode uses the team profiles already on
the Mac (a Mac Catalyst team profile that lists the Mac) and asks Apple for nothing:

```
SIGN=(CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM=<team> "CODE_SIGN_IDENTITY=Apple Development"
      CODE_SIGN_ENTITLEMENTS="$PWD/examples/native-demo/ios/NativeDemo-team.entitlements")
# the selftest alone: no UI test, nothing takes over the Mac
PREPARE_ONLY=1 APP_DIR=examples/native-demo APP_ROOT=NativeDemo SCHEME=NativeDemo \
  framework/native/ci/build-ios Debug maccatalyst
xcodebuild -project examples/native-demo/ios/NativeDemo.xcodeproj -scheme NativeDemo \
  -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' -derivedDataPath /tmp/dd-team "${SIGN[@]}" build
open -n --env NATIVEDEMO_SELFTEST=1 --stdout /tmp/selftest.out /tmp/dd-team/Build/Products/Debug-maccatalyst/NativeDemo.app
# the UI tests: they take over the pointer and keyboard; no recording of the whole screen
UI_PLATFORM=maccatalyst UI_RECORDING=none \
  APP_DIR=examples/native-demo APP_ROOT=NativeDemo SCHEME=NativeDemo framework/native/ci/ui-tests "${SIGN[@]}"
```

**Touch ID while the app is hidden.** native-demo prints each Face ID answer to stdout (`auth: authenticated`,
`auth: not authenticated: …`, or `auth: dropped a stale answer: <stage>` when its session's EffectScope had
ended first) and `scene: background, the session's scope ends` when the scene goes to the background. With
`NATIVEDEMO_AUTH_AFTER=<seconds>` it asks that long after launch, as its Face ID button does, so nobody has
to click:

```
open -n --env NATIVEDEMO_AUTH_AFTER=4 --stdout /tmp/auth.out /tmp/dd-team/Build/Products/Debug-maccatalyst/NativeDemo.app
# with the sheet up: hide the app (Cmd-H), wait 3 s, reopen it from the Dock, then answer the sheet
```

On the M5 Max above (macOS 27.0.1, 2026-11-08) the sheet, which belongs to `coreautha`, stayed up while the
app was hidden and after it was reopened; hiding sent the scene to the background, which ended the session's
scope; and the answer given afterwards, a success in LocalAuthentication's log, was dropped:

```
auth: asking (4 s after launch, NATIVEDEMO_AUTH_AFTER)
scene: background, the session's scope ends
auth: dropped a stale answer: after the answer
```

So under Catalyst an answer that comes back after the app was hidden is never reported as the session's,
whether or not the system dismissed the sheet. Two departures from the recipe: the app was hidden by a
script (`NSRunningApplication` `hide`) rather than the Cmd-H key, and reopened with `open` (the reopen a Dock
click sends); and the Mac's lid was closed, so macOS took the login password in the sheet instead of the
sensor (coreauthd: "Clamshell is preventing the use of internal Touch ID"). The app gets the same answer
either way.

The UI tests need macOS's Automation Mode, which a Mac that asks for authentication to enable it
(`automationmodetool` says which) prompts for on the first run: someone at the Mac answers it, or enables
it beforehand with `sudo automationmodetool enable-automationmode-without-authentication`.

**On a device: `framework/native/ci/device-run`.** What only an iPhone or iPad shows, in one run of
native-demo, kept as evidence. A person runs it, at a Mac with the device connected and unlocked:

```
DEVICE=<UDID or name> DEVELOPMENT_TEAM=<team> framework/native/ci/device-run <evidence directory>
```

It builds native-demo signed with the team's development profile already on the Mac (one that lists the
device; Xcode asks Apple for nothing), checks that it has no Swift, installs it, and launches it with its
console (`devicectl … --console`), so the app's stdout is the run's record: the selftest
(`NATIVEDEMO_SELFTEST`), whose `keychain-user-presence` asks for Face ID once, within seconds of the launch
(`NATIVEDEMO_KEYCHAIN_PROMPT`), Face ID asked again 8 s after launch or once the first is answered
(`NATIVEDEMO_AUTH_AFTER`) and the Bluetooth section
(`NATIVEDEMO_BLE_SERVICE`, a Ledger Nano X's service by default). The person goes first: Face ID each of the
two times it asks, then Probes → BLE state and BLE connect with the peripheral awake (the script waits up to 5 minutes).
Then, once the selftest has scheduled its background tasks, lldb has iOS launch the refresh task and then
launch and expire the processing task (`ci/device_bgtasks.py`). lldb holds the app stopped while it attaches,
a minute or two when it has no copy of the device's iOS and reads the system libraries from the device, and
an answer given meanwhile comes back stale (`auth: dropped a stale answer`), hence the order. The device must
stay unlocked with the app in front: iOS refuses to install or open an app on a locked device, and lldb to
attach to one; the script asks and tries again for two minutes at each of those steps. The evidence directory gets
`console.log`, `lldb.log`, `device.json` (model and iOS version, no name or UDID), `run.json` (the revision
built, Xcode, the launch environment) and `results.json`, where `ci/device-results` grades each check from
the console: `passed`, `failed` (the line is quoted) or `not reached`, never inferred.

| check | what the run shows | how |
|---|---|---|
| `selftest`, `tcp`, `background-run`, `effect-scope` | the selftest on a device: Lean's libuv TCP, BackgroundRun's completion and expiry, EffectScope's drain | unattended |
| `keychain-device-only` | the typed client's create-only `add`, `alreadyExists`, read, delete, read after delete, in the shell's device-only class (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) | unattended |
| `keychain-classes` | a `synchronizable` item written and read, and unseen by a device-only read (`-25300`) | unattended |
| `keychain-user-presence` | an item behind the person's presence: added so and its flag read back; another upgraded in place (`protect`, and again, changing nothing); both refused to a read without an authentication (`-25308`), nobody asked; then, after one Face ID answer (`auth` with `keep`), both read under it, the second with no second prompt, and the first refused again after `auth.end`; `set` over one and a `synchronizable` one refused; nothing left behind. The selftest's line `keychain-user-presence: PASS: …` says each | the person, once |
| `bgtask-schedule` | `bgtask.refreshStatus` `available`; `bgtask.schedule` accepted for both tasks (the simulator and the Mac answer `unavailable`); an unlisted identifier refused | unattended |
| `bgtask-launch` | iOS launches the refresh task (`{"bgtask":…}`); its BackgroundRun completes and answers `bgtask.complete` | lldb |
| `bgtask-expiration` | iOS launches the processing task and expires it (`{"bgtaskExpired":…}`); its run ends `expired` | lldb |
| `face-id` | `auth` answered `authenticated` | the person |
| `ble-state`, `ble-connect` | CoreBluetooth on iOS: `poweredOn`, then the first peripheral offering the service connected (its id, name and characteristic count) and closed | the person |

Results, iPhone 17 Pro Max (iPhone18,2), iOS 27.2 (24B119), Xcode 27.2, a Ledger Nano X, 2026-11-08, in
[`examples/native-demo/device-evidence/2026-11-08-iphone18-2`](../../examples/native-demo/device-evidence/2026-11-08-iphone18-2):
every check passed, in two runs, not one. `selftest-face-id-ble/` is a `device-run` of 8cbbf85 (`run.json`):
the selftest, Face ID and BLE passed; its lldb step was an earlier version and reached neither task.
`bgtasks/` is the same app launched with devicectl's console and lldb running `device_bgtasks.py`'s commands
(`lldb.log`, the UDID and local paths taken out): both background tasks and the selftest passed; nobody did
the hand steps. No single run has all twelve: in the runs that tried, Face ID was answered while lldb held
the app (stale), or lldb did not get through (it crashed once while the app ran between expressions, and once
could not resolve `NSClassFromString`, hence the `@import Foundation` now sent first, not yet run on a device).

`keychain-user-presence` was added after those runs and no device has printed its line yet: the simulator
(iOS 27.2) answers `NOT ENFORCED`, its Keychain giving the value without an authentication. The device needs a
passcode. Not shown by it: that a kept authentication ends at its time and when the app goes to the
background (a hand check: answer, wait, read), and anything on a Mac.

Not covered: the Keychain item's class is the shell's code path (the run shows the classes kept apart, not
the attribute read back), and nothing reads an item while the device is locked; a background task iOS
schedules by itself (lldb asks for each launch and expiry); Face ID's failure answers (`cancelled`,
`denied`), which only a person can cause; Bluetooth beyond connect and close (subscribe, write, read are a
peripheral's protocol, Winnow's); CloudKit and iCloud Keychain sync between devices (native-demo has no
iCloud container: `cloudkit.*` answers `missingEntitlement`); the HTTP probes, which need the Mac's SOCKS
proxy; the renderer and the UI tests, which run on the simulator and under Catalyst. CI does not run it.

## The app's font and shape

Text is the system font unless the app names a family in Info.plist's `LNFontFamily` (`info` in the manifest)
that the device has: one iOS ships (`Hiragino Sans`, say), or one the app bundles, any .otf or .ttf at the
bundle's root or in its `Fonts` folder, registered for the process at the first text drawn. The name may be
the start of a family's (`Degular` matches `Degular Text`). Then every text style, button title, list header
and footer, field, navigation bar title, toolbar item, tab bar item and segmented control is drawn in it at
the style's weight (bold where the style is), scaled with Dynamic Type as the system font is; monospaced text,
alerts and the system's own controls keep the system font. A family the device does not have changes nothing.

Info.plist's `LNShape` set to `square` trades the system's rounded look for a squarer one: a list's rows sit
on the page, divided by their separators, with a hairline under each section header in the label colour,
instead of on rounded cards; buttons are rectangles, filled in the tint for `primary` and outlined for the
rest (a `plain` button outside a list stays its tinted label), instead of capsules and Liquid Glass; toolbar
items are their text without iOS 26's shared glass; badges and text areas round their corners by 2 pt.
Absent or any other value, nothing changes.

Info.plist's `LNTextWrap` set to `words` is for an app of prose. A text that holds a word of twenty
characters or more is otherwise wrapped at any character, all of it: right for an address or a transaction's
name shown alone, whose lines then fill, and wrong for a sentence that happens to hold an address or a link,
whose plain words are then broken wherever the line ends ("wro" / "te"). With `words`, every text wraps at
words, and only a word too long for a line of its own is broken, as UIKit breaks one; monospaced text keeps
wrapping at characters. Absent or any other value, nothing changes.

## View nodes

Native mode renders the original eight nodes plus `input` (plain / secure / multiline / number / decimal / email, and `letter`, a whole text: as tall as what is in it, scrolling with its screen, spelled as the person has set it),
`list`, `section`, `labeled`, `screen` (title, back, `toolbar`, pull to refresh: a `click` on the screen; the spinner stays until the next view after its reply, at most 10 s), `tabs`,
`split` (two or three columns at the root, each a screen: `UISplitViewController`, the first column a sidebar; side
by side in a wide window, and in a narrow one, a phone say, the column `shown` on a stack of the ones before it,
where the back button is that screen's `dismiss`; a column beside the others has no back button), `sheet`, `alert`, `picker`,
`progress`, `icon`, `qr`, `share` (text, or a file by path), `link`, `page` (a bundled HTML file: scripts off, every
non-file request blocked by a content rule list, `embedded` added to `<body>`; a screen or sheet holding
a page gives it the remaining space instead of scrolling),
`document` (HTML from someone else, below),
`empty`, `disclosure` and `stepper` (its optional `detail`, e.g. "2 of 3", is shown as a labeled value in place of the number), with the events `select n` and `dismiss` (PROTOCOL.md). Every
constructor has its `Sat` case, so `advertises_iff` and the `Spec`/`CmdSpec` theorems cover them.

**HTML from someone else** (`Html.document`, with `Client.Document.put` and `drop`): a letter, a feed's article. The
app gives the shell the HTML and the images it names as `cid:…` once, under a name, and the node shows them by that
name: in the view tree they would cross the wire at every update. They are in memory only. The view is as tall as
what it holds, on white, and scrolls with its screen. Scripts are off, and being shown it reaches nobody. Four things
each see to that: a content policy before the document's first byte, a content rule list that blocks every load, no
navigation but the first, and a proxy that does not exist. Images from the web load only with `remote := true`, which
builds the view again. A tapped link opens nothing: its address is the node's `input`. There is no link preview and no
menu on a link or an image, since their Open would go around the app. native-demo's `letter` journey opens one that
tries the ways HTML has, against a server of the demo's own, and expects no connection at all. What that does not
see is a name being looked up without a connection; `x-dns-prefetch-control` is off, and nothing tests it.

While the scene is not active the shell covers the window (app-switcher snapshots never show it).
A screen whose title changes is a new screen to the renderer: it starts scrolled to its top.

**An app that goes on with its window closed** (a Mac; `LeanNative.Native.Client.Mac`). With `menuBar := true` and
`mac.*` in the manifest, the Mac Catalyst build has an icon in the menu bar whose menu the app writes (`mac.menu`; a
choice is the system event `{"menu":id}`), one window that closes and opens again while Lean goes on (`mac.window`),
a place in the Dock always or only with a window (`mac.dock`), and start at login (`mac.login`), where it opens with
no window. The icon is drawn by a small AppKit bundle in the app's PlugIns (`mac/LNMenuBar.m`), since Catalyst has no call
for one: Objective-C, in the app's own process. The iOS build has none of it, and there each capability answers
`unsupported`. A test asks `mac.state` what there is (the icon's `label`, its `menu`, the `keys` that the menu bar's
"Actions" lists), and in a Debug build chooses an item of the icon's menu with `press` and one of "Actions" with
`choose`, reads the window's `words`, and starts as a login would with `LN_STARTED_AT_LOGIN`.

**A mouse and a keyboard.** Three kinds of decoration are for them (`Html.inMenu`, `Html.key` and `Html.keys`, `Html.onClickWith`;
PROTOCOL.md has their grammar). A row's buttons with `decor.pointer` are its click with command (or control) or
shift held: the table reads the keys from the touch that selects the row (`touchesEnded:withEvent:`), and a row
that has one is clicked as a row, its own button letting the touch through, since that button would do the plain
click whatever key is held. A list row's buttons with `decor.menu` are its context menu, a right click on a Mac and a long press
on a phone (`tableView:contextMenuConfigurationForRowAtIndexPath:`): the same buttons a swipe action is made of,
so one button can be both, and a Mac, where a row is swiped only with a trackpad, has every action under the
pointer. A node's `decor.key` is a key equivalent, and `decor.keys` more of them for the same node (`Html.keys
["e", "cmd+e"]`): one command a key, each under the node's label. The shell keeps the keys of what is on top as commands of the
main menu (`UIKeyCommand`s in a menu named Actions, built again when the keys or their labels change), so a Mac
shows them in its menu bar and an iPad in the list it shows while command is held; a key is looked up in the view
as it is when pressed, so a disabled button's does nothing. A key with neither command nor control is the field's
while one is being typed in, unless its node claims it over the field (`Html.keyOverField`, `decor.overField`):
then up, down and return (those three only, with no modifier) are the node's over a one-line field, which keeps the
keyboard, as a command bar's field does while its arrows move the choice below it and return runs it. The claim is
checked when the key is pressed (`LNKeys available:`): not over a multi-line input, whose lines and new line they
are, nor over a field with marked text, an input method's word being composed. On a Mac a claimed return over a
one-line field is not the menu's command (the menu shows it greyed while the field is typed in): return reached the
field there even with the command in place, and the field gave up the keyboard and submitted. The field's own return
(`textFieldShouldReturn:`) does the node's instead (`LNKeys returnOverField`), keeps the keyboard and does not submit. A capital letter is its small one with shift: `"G"`
is the command of input `g` with `UIKeyModifierShift`, which Shift-G sends, and `"g"` is another key (UIKit reads
a command's input `G` with no flags as plain g: Shift-G would be nobody's key). Any other character typed with
shift is itself, with no flags: `"#"` is input `#`, which UIKit matches when Shift-3 types it on a US keyboard.
UIKit also matches the key that was pressed with its shift, so `"shift+3"` is that press too, whatever it types
on the keyboard's layout. Two nodes whose keys are written differently but are one press (`"#"` and
`"shift+3"`) are two commands, and which of them UIKit runs is its own choice, not the tree's order: give a
press one key.
NativeDemoUITests' testShiftedKeysMatchTheirNodes presses `#` and Shift-3, `G` and Shift-G, and `$` and Shift-4
for `"shift+4"`. The shell adds cmd-[ and escape for a screen's back and escape
for a sheet's close; escape is taken over a field too, but for one with marked text. What UIKit gives with no key at all: return in a field is its `submit`, return and escape
answer an alert, and the edit keys work in a field.

## What is trusted

The shell (renderer, store, capabilities, C shim) — its Objective-C is printed by `leannative-shell`, and only
its agreement with the grammar is checked — Lean's compiler and runtime, the retargeted libraries, UIKit
and the iOS and macOS platforms. The renderer's `path` of each control must match the tree's `children`
order; that correspondence is tested by driving apps in the simulator, not proven.
