# LeanNative — native iOS and macOS apps in Lean 4

**Write your app in Lean. Prove the state transitions that matter.**

LeanNative (formerly ElmLean) is a framework for building native apps for **iPhone, iPad, and Mac**. Write your model,
messages, updates, views, and commands in Lean 4. Lean compiles the application to C; a shared
Objective-C shell renders its views with UIKit on iOS and Mac Catalyst on macOS.

The same state-transition functions you test and reason about run in the app. You can add proofs of
your application's invariants and have Lean check them when you build. The application follows the Elm
architecture (`Model`, `Msg`, `update`, `view`), with explicit commands for effects. No Swift is compiled
or written per app, unless the app declares a Swift bridge of its own to a Swift-only framework
([docs/BRIDGES.md](docs/BRIDGES.md)).

## What you get

* **Native Apple interfaces.** Lists, navigation, tabs, sheets, toolbars, text input, sharing, and other
  controls rendered by the shared UIKit shell. On macOS, the shell uses Mac Catalyst, including
  resizable windows, sidebar tabs, and popovers.
* **One application model.** The model, updates, and views used in the Lean tests are the definitions
  compiled into the native app.
* **Proofs about application behavior.** State the invariants your app needs and prove that its updates
  preserve them. The framework supplies proofs about dispatch and sessions; each app supplies its own
  application-specific proofs.
* **Apple platform capabilities.** Device authentication, a sign-in in the system browser, Keychain, clipboard, file protection, HTTPS,
  CloudKit, Bluetooth LE, and iOS background tasks are available through the shell. Availability and
  signing requirements differ by platform; see the [native platform guide](framework/native/README.md).

LeanNative is being developed alongside [Winnow](https://github.com/winnowwallet/winnow-lean), a Bitcoin
wallet written in Lean. Three examples are smaller:

| Example | Shows |
|---|---|
| [`examples/simple`](examples/simple) | the smallest useful app: a counter, a greeting, a list, and one capability (`open`); its manifest lists only that, so it links neither CoreBluetooth nor LocalAuthentication, and its journey (`Simple/Journeys.lean`) drives only visible English labels |
| [`examples/bluetooth-auth`](examples/bluetooth-auth) | a heart-rate monitor behind Face ID: `auth`, Bluetooth LE (connect, subscribe, read, write), the keychain; in test mode a scripted sensor stands in for the hardware (or one out of range, or one that drops), so its journey runs on a simulator |
| [`examples/native-demo`](examples/native-demo) | every control and capability in one app, with the framework's own UI tests |

CI runs each one's journeys on a simulator (`check.yml`: `simple`'s on every pull request as a smoke test,
all of them on `main`; [docs/CI.md](docs/CI.md) has what runs where), and leannative.com shows their
screenshots and recordings. See [docs/JOURNEYS.md](docs/JOURNEYS.md) for the visible-English journey DSL and QA
auditor, and [ROADMAP.md](ROADMAP.md) for upcoming binary-measurement and Mac Catalyst workbench milestones.

## Current scope and limits

* **iOS and macOS are the application targets.** The Mac implementation uses Mac Catalyst. An AppKit
  renderer is not implemented.
* **Application proofs are explicit.** Using Lean does not automatically prove an app correct. A proof
  covers the property it states and its assumptions; the native renderer, platform effects, compiler,
  and runtime remain part of the trusted system. See [What is trusted](#what-is-trusted).
* **The native runtime integration is experimental.** The build currently retargets Lean's macOS static
  libraries by rewriting their platform metadata. This is not a supported Lean cross-compilation path.
  The [native platform guide](framework/native/README.md) records the validation performed and the
  remaining device and platform limitations. The reusable app workflow currently covers iOS builds
  and simulator tests; Mac Catalyst validation is documented separately.
* **Swift-only frameworks need a bridge the app declares.** Nothing in the shell or the examples is
  Swift, and CI and the release checks refuse Swift an app has not declared. Frameworks with Objective-C
  interfaces (Core ML, Vision, NaturalLanguage, …) are reachable through an app's own `app.invoke` bridge in
  Objective-C. Swift-only ones (Foundation Models, StoreKit 2, Live Activities, …) work through the same
  bridge written in Swift: the manifest names the file (`swiftSources`), and the checks then allow that
  file and the system's Swift libraries, nothing else. [docs/BRIDGES.md](docs/BRIDGES.md) lists them, with
  what each bridge has to get right and how it is tested. No example ships a Swift bridge, and none has
  been through a release.

## Names, and migrating from the ElmLean names

The project was called ElmLean until 2026-10-29, at [posix4e/elmlean](https://github.com/posix4e/elmlean);
its home is now [LeanNative/leannative](https://github.com/LeanNative/leannative), with the same history
and tags (`v0.1.0` is `ccbb1b4`). Its git source and the workflow's `uses:` must name `LeanNative/leannative`
explicitly, because GitHub Actions does not follow repository redirects for reusable workflows. Issues moved
from the old tracker are listed in [docs/ISSUES.md](docs/ISSUES.md).

Until v0.2.0 the code kept the old names. v0.2.0 renames them:

| Identifier | Before v0.2.0 | From v0.2.0 | Old name still works |
|---|---|---|---|
| Lake package | `elmlean` | `leannative` | no: Lake matches a `require` by the package's name |
| Libraries, modules, namespaces | `ElmLean`, `ElmLean.*`, `ElmShell` | `LeanNative`, `LeanNative.*`, `LeanNativeShell` | no: Lean has no namespace aliases |
| Shell printer | `lake exe elmshell` | `lake exe leannative-shell` | no |
| Reusable workflow input | `elmlean: <commit>` | `leannative: <commit>` | until v0.3.0 |
| Scripts' directory in CI | `$ELMLEAN_CI` | `$LEANNATIVE_CI` | until v0.3.0 (both are set) |
| UI-test kit | `ELTest.h`, `EL*` | `LNTest.h`, `LN*` | until v0.3.0 (`ELTest.h` defines the old names) |
| Debug snapshot hook | `ELMLEAN_SNAPSHOT` | `LEANNATIVE_SNAPSHOT` | until v0.3.0 (read when the new one is unset) |
| Generated shell | `ElmLeanShell.h`, `EL*` classes, `elmlean_native.h`, `elmlean_*`, `elm_app_initialize` | `LeanNativeShell.h`, `LN*` classes, `leannative.h`, `leannative_*`, `leannative_app_initialize` | generated with the app, so nothing to change unless the app's own code names them |
| Xcode groups (from a manifest) | `ElmLeanShell`, `ElmLeanShim`, `ElmLeanTestKit` | `LeanNativeShell`, `LeanNativeShim`, `LeanNativeTestKit` | generated |

An app moves to v0.2.0 in one change:

1. `lakefile.toml`: `[[require]] name = "leannative"` (the git source, `rev` and `subDir` stay), then
   `lake update leannative`, or in `lake-manifest.json` rename the package to `leannative` and set its `rev`
   and `inputRev`. The old checkout under `.lake/packages/elmlean` can be deleted.
2. Lean sources: `perl -pi -e 's/ElmLean/LeanNative/g; s/ElmShell/LeanNativeShell/g' $(git ls-files '*.lean')`
   (imports, `open`s and qualified names).
3. Scripts and docs: `.lake/packages/elmlean` becomes `.lake/packages/leannative`, `lake exe elmshell`
   becomes `lake exe leannative-shell`.
4. CI: `leannative: <commit>` in the workflow's `with:`, and `$LEANNATIVE_CI` in commands.
5. UI tests: `#import "LNTest.h"` and the `LN*` names (`ELTest.h` keeps the old ones compiling until v0.3.0).

## From Lean to a native app

An app is an ordinary Lean package that depends on the framework. Lean's compiler generates C for the
app and framework; the native build links it with Lean's runtime and the shared shell.

```
        your app: Model · Msg · update · view : Model → Html Msg · cmds · perform · theorems
                                    │
                     lake build ──► the app and LeanNative as C (.lake/build/ir)
                                    │
     framework/native/scripts/ios_lean_sources.sh: the C of the app's import closure, Lean's runtime
                                    │  retargeted to iOS / Mac Catalyst, and the shell printed from Lean
                                    ▼                  (`lake exe leannative-shell`, checked against the grammar)
      Xcode (XcodeGen, from the app's Lean manifest): one iOS / Mac Catalyst app, no Swift
```

## What an app is

**The UI language.** `Html msg` (`framework/lean/LeanNative/Html.lean`): text, rows and columns, buttons,
fields and inputs, toggles, lists and sections, screens with toolbars, tabs, sheets, alerts, pickers,
steppers, QR codes, share sheets, bundled pages and more. Because `view : Model → Html Msg` is typed, a
view can only emit messages `update` handles: Elm's core guarantee, from the type checker.

**Commands.** `cmds : Msg → Model → List Cmd` are the commands a message asks for, in the same pre-state
`update` sees; `host : Host → Msg` is the only way an answer enters the app (`LeanNative/Cmd.lean`). In
native mode the app runs its own commands: `perform : Cmd → Effects Host → IO Unit`
(`LeanNative/Native.lean`) may start Lean tasks (TCP over Lean's libuv, files, timers) that answer with
`post` from any thread, or ask the shell for a capability with `cap`. The app registers itself in its
root module: `initialize LeanNative.Native.register app`.

**Capabilities.** What only the platform can do, by name, for any app: device authentication, a sign-in in
the system browser, the Keychain (device-only and iCloud), clipboard, paths and file protection, HTTPS (with SOCKS5), opening
URLs, background tasks, CloudKit, and Bluetooth LE ([framework/native/README.md](framework/native/README.md)).

**The proofs.** A `Spec app` (`LeanNative/Spec.lean`) is three obligations: `init_inv` (your invariant holds
initially), `update_inv` (every message preserves it) and `view_sat` (every handler in the view of a
model with the invariant yields a message satisfying your `Target`). `CmdSpec` is the same for an app with
commands. The framework turns those into guarantees about every session:

| Theorem (namespace `LeanNative`) | Guarantee, for any app |
|---|---|
| `Html.advertises_iff` | A `(path, event)` pair is advertised by the wire tree **iff** dispatching it on the real view yields a message. Nothing un-advertised can trigger anything. |
| `Html.Sat.dispatch`, `Html.Sat.of_forall` | If every handler satisfies a predicate, so does every dispatched message. |
| `Session.handle_advertised`, `Session.handle_dispatch` | An in-sync advertised request is answered with a new view at `seq + 1`, by running `update` on the dispatched message. |
| `Session.start_coherent`, `Session.handle_coherent`, `Session.run_coherent`, `Session.reach_coherent` | The session always shows the view of its current model. |
| `Session.handle_inv`, `Session.run_inv`, `Spec.reachable_inv`, `Spec.reachable_sound` | Any invariant preserved by `update` holds after any trace, and dispatch is well targeted. |
| `Session.step_origin`, `CmdSpec.reachable_inv`, `CmdSpec.trace_origin` | Apps with commands: every step runs `update` on at most one message and asks for exactly `cmds` of it, and that message is an in-sync dispatch from the view shown or a host answer through `app.host`. |

The native runtime calls `Session.step` to process events, so these theorems apply to the state
transition used by the running app. The renderer and the execution of effects have separate trust
and testing requirements, described below.

**The gate.** A gate file lists the theorems an app advertises and scans the rest:

```lean
import LeanNative.Gate
import Notes.Proofs
#assert_axioms Notes.update_inv
#assert_all_axioms LeanNative Notes
```

`#assert_axioms` fails the build if a theorem depends on anything beyond `propext`, `Quot.sound` and
`Classical.choice`, so a `sorry` cannot hide; `framework/scripts/check-axioms.sh` also greps the build log
for `sorry` warnings in definitions.

**The CLI.** `LeanNative.Cli.main app` / `LeanNative.CmdCli.main app` make an app a command-line program that
speaks the wire protocol ([PROTOCOL.md](PROTOCOL.md)) on stdin/stdout: `selftest` explores the app from its
initial model and re-checks at run time what the theorems state, and `framework/scripts/protocol_test.py`
drives it (`make check` runs both on a small app on each shell, `framework/lean/LeanNativeTest/CliApp.lean`).
It is the same `update`/`view`, run without the phone.

## Building an app for iOS and macOS

```bash
APP_DIR=my-app APP_ROOT=MyApp SCHEME=MyApp .lake/packages/leannative/framework/native/ci/build-ios Debug iossim
```

`build-ios` takes `iossim`, `ios` or `maccatalyst`. It builds the app with Lake, gathers its C and Lean's
retargeted libraries (`ios_lean_sources.sh`), and generates the Xcode project from the app's manifest: a
Lean `LeanNativeShell.Manifest` (name, bundle id, team, version, the capabilities the app uses with their usage
texts, background tasks, iCloud containers, the UI tests), printed as an XcodeGen spec by the app's
`lake exe ios-project` (see `examples/native-demo/NativeDemo/Project.lean`). The framework supplies the
shell's sources, Lean's headers and libraries and the scene delegate; generation refuses a manifest that
uses a capability without the Info.plist key or entitlement it needs. The app's `ios/` holds only its icon
and UI tests. [The native guide](framework/native/README.md#the-xcode-project-from-a-lean-manifest-leannativeshellmanifestlean)
lists which keys come from where.

Prerequisites on a Mac with Xcode: `elan` (the toolchain is pinned per package by `lean-toolchain`) and
XcodeGen (`framework/native/ci/install-xcodegen` installs the audited release).

For macOS, use the `maccatalyst` build target. The current build produces a universal arm64/x86_64 app
and needs the matching x86_64 Lean libraries as well as the host toolchain. Follow the
[Mac Catalyst setup and build instructions](framework/native/README.md#how-an-app-is-built) in the native
platform guide. Some capabilities require a team-signed app, and iOS background-task scheduling is
unavailable on macOS.

## Continuous integration for an app

`.github/workflows/ios-app.yml` is a reusable workflow that builds and tests a LeanNative app on GitHub
Actions in a single sequential job (`ci`), so checkout, cache restore, `lake build`, `prepare`, and the Debug
simulator build each run once without cross-job contention:

| Phase | Runs |
|---|---|
| Lean & tests | elan and the toolchain, `lake build` of the app's packages and test executables (main saves the cache; a pull request's run restores main's build and adds no entry), `prepare`, then every line of `tests` at once (`framework/native/ci/run-tests`: the longest one sets the time); with `leancov`, the app's packages staged instrumented and its LeanCov suites run |
| Simulator & UI | Debug build for the simulator (from the instrumented copy, with `leancov`), checked for Swift (`check-no-swift`); UI tests/journeys on a throwaway simulator with a screen recording and `run.json` (`ui-tests`, reusing the Debug build), then each of `ui-runs`; each run's journeys audited (`journey-qa`) and its spec compared (`journeys-spec`); `journey-media` and `after-ui`; the coverage report |
| Release | (unless `release-builds: false`) Release for the simulator and for devices (unsigned), from the uninstrumented tree, each checked for Swift (and, with `leancov`, for LeanCov); with `release-check` or `test-mode-env`, checks run against the Release build and the Debug simulator build already made above |

A simulator is created only after the iOS build it tests finishes (`ui-tests`, `test-mode-check`): on a
hosted runner (three cores) a cold boot and the first launch after it are minutes of CPU, so booting one under
a build slows the build by about as much as it saves (the Debug build took 532 s beside a booting simulator,
about 150 s without). When `ui-tests` and `journey-media` are enabled, ffmpeg installs in the background from
the start of the job.

Every long step prints its output as it comes, and a line at least every 30 seconds while a step is
quiet (`framework/native/ci/progress`). An app calls it with its own paths and hooks:

```yaml
jobs:
  app:
    uses: LeanNative/leannative/.github/workflows/ios-app.yml@<commit>
    with:
      leannative: <commit>            # the same commit; checked against the app's lake-manifest.json
      lean-packages: Lean LeanApp
      app-dir: LeanApp
      app-root: MyApp
      scheme: MyApp
      tests: |
        Lean .lake/build/bin/my-test
```

The inputs are documented at the top of the workflow.

`framework/native/ci/check-frameworks [--links NAME]… [--lacks NAME]… <App.app>…` checks the system
frameworks a built app links (a Debug build's `.debug.dylib` included), for instance as a `release-check`. It
holds what the manifest's `uses` decides: `examples/simple` lacks CoreBluetooth and LocalAuthentication, and
`examples/bluetooth-auth` links both.

**UI-test evidence.** `framework/native/ci/export-evidence <run> <out>` turns one `ui-tests` run into
evidence an app can keep or publish: the screenshots the tests attached (each attributed to the tests
that took it, checked byte for byte against any copy the tests wrote, hashed before and after), the
recording (transcoded with ffmpeg when present, else copied when small enough, else omitted with the
reason; a truncated one, under 1 s or under half the tests' time, is omitted too), and `evidence.json` (schema `leannative.ui-evidence/1`): the tested revision as `run.json`
recorded it when the tests ran (never the exporting checkout's), the platform (iOS Simulator or Mac
Catalyst, checked against the result bundle), the device, each test's result, the
hashes of every input, and the export's own time apart from the run's. A run that did not pass is
recorded as `failed`, `skipped`, `incomplete` or `contradictory` (the result bundle and the log
disagree), never as `passed`; `--require-passed` makes such a run exit 3 once the manifest is written.
Publishing the output is the app's: an `after-ui` hook can call the exporter and the workflow's
`publish-path` upload it.

**Journeys, living specs, and QA.** Journeys (`LeanNative.Journey`, `LeanNative.Journey.English`) address controls
by their visible VoiceOver English labels (`enter "Ada" into "Name"`, `click "+1"`, `see "Greeting" is "Hello, Ada"`,
`checkpoint …`) with no `Ids.lean` catalog or `waitUntil` loops, and check outcomes directly against the app's own
`update` (see `examples/simple/Simple/Journeys.lean` and [docs/JOURNEYS.md](docs/JOURNEYS.md)). Journeys run on the
iOS Simulator, and a run produces its evidence and media (`ui-tests` + `journey-media`), deterministic living
Markdown (`SPEC.md`, written when every journey passes, for the app to commit and diff), and the input to evidence
audits (`framework/native/ci/journey-qa`; its default backend matches the quoted strings, numbers and approval/refusal
words of each English claim against that claim's own snapshot text or step trace, does not judge screenshot or
video images, and fails a run with a claim it cannot judge unless `--allow-unjudged` is given). These workflow inputs cover what an
app with journeys, a test mode and coverage otherwise writes for itself; the app keeps only its fixture, the
`ui-before` / `ui-after` hooks, and its `leancov.toml`:

| Input | Runs |
|---|---|
| `ui-journey: journeys`, `journeys-spec: LeanApp/JOURNEYS_SPEC.md`, `journey-qa: true` | the journeys on the simulator (`ui-tests` with `UI_JOURNEY`); the `SPEC.md` the passing run writes must equal the committed spec, and `framework/native/ci/journey-qa --backend heuristic --require-png` (and `--require-video` with `journey-media`) must pass, negative control included |
| `ui-runs` | more simulator runs on the same Debug build, one per line, `<name> \| <device type> \| <journeys and names> \| <spec>` (an iPad's journeys, say): each with the hooks, its own evidence directory, `journey-qa` and spec |
| `leancov: v0.6.0`, `leancov-config` | [LeanCov](https://github.com/leanplusplus/leancov) (`framework/native/ci/install-leancov` checks the release's checksum; `framework/native/ci/leancov` does the rest): the packages of the app's `leancov.toml` staged instrumented and its `[[suite]]`s run, the Debug simulator app built from the instrumented copy, every simulator run's coverage recorded, one merged report (Markdown in the job summary; JSON, LCOV, HTML in the evidence; `--git-diff` against a pull request's base), and the Release builds checked to carry none of it |
| `test-mode-env`, `test-mode-marker`, `release-marker` | `framework/native/ci/test-mode-check` on the simulator builds: launched fresh on a throwaway simulator with `test-mode-env`, the Debug build must write `test-mode-marker` in its data container and the Release build must not (and must write `release-marker`, its ordinary storage) |
| `journey-media: build/media`, `journey-media-args` | once the UI tests pass, `framework/native/ci/journey-media`: the screenshots, a browser copy of the recording (ffmpeg, at most 25 MiB) and `journey-provenance.json` (version 2: the run, source, device, each journey's result and seconds, each file's SHA-256), from `export-evidence`; only a run whose every test passed is published. `--video`, `--journeys`, `--test-prefix` and `--field KEY=VALUE` shape it for its reader, and `--evidence DIR` publishes an `export-evidence` export of the same run made already, so its recording is encoded once |

Locally, the same scripts run with the app's variables: `ui-tests` with `UI_JOURNEY` for the simulator, then
`journey-qa`, and `framework/native/ci/leancov stage|sim-env|report` with `LEANCOV_ROOT` set for coverage.

## Releasing an app

`.github/workflows/ios-release.yml` is the reusable release workflow: it signs the app, checks it, uploads it
to App Store Connect, hands it to TestFlight's internal group and publishes a GitHub release. Its steps are
LeanNative's release tool, `leannative-release` (`framework/lean/LeanNativeRelease`), which drives
xcodebuild, codesign, altool, openssl and curl. It runs on GitHub's macOS runner unless `runs-on` names another
(an owner's own Mac, a self-hosted runner's label), and its two small jobs that need no Mac on GitHub's Linux
unless `linux-runs-on` does. On an owner's Mac the signing keychain is made in the job's temporary folder, put
ahead of the user's keychains in their search list, and removed at the end, the list put back as it was.


| Command | Does |
|---|---|
| `policy <notes> [tag]` | a stable `vMAJOR.MINOR.PATCH` tag, and What to Test present and at most 4,000 characters (App Store Connect refuses more only after the upload) |
| `append-notes <notes> <line>` | a last paragraph for What to Test (what the build bundles, say), on the runner only |
| `verify-app <app> [--distribution]` | the bundle identifier, team, version and build number asked for; export compliance declared; the asset-catalog icon; the signature and its application identifier; the iCloud container when there is one (production for distribution); debugging off; arm64 only; no Swift library linked or bundled, or with `LNSwiftSources` in Info.plist (the manifest's `swiftSources`) the system's Swift libraries linked and none bundled |
| `verify-ipa <ipa>` | the exported package's one app, for distribution, and its SHA-256 recorded for the upload to check |
| `verify-app` of a Mac Catalyst app | known by its `Contents`: the same under the Mac's names, and the App Sandbox, the category, the hardened runtime, both processors, every bundle in its PlugIns, and for distribution the profile inside it |
| `verify-pkg <pkg>` | the Mac's installer package: its signature and team, its one app for distribution, its SHA-256 recorded |
| `testflight <step>` | (with `TESTFLIGHT_PLATFORM`, `IOS` or `MAC_OS`, only that platform's builds) App Store Connect: `wait-processing`, `notes`, `internal`, `check` (read only), `status`, `external` (beta review, a person's step), `register-bundle-id`, `create-app`, `upload`, and the App Store version's `appstore-status`, `appstore-attach`, `appstore-notes`, `appstore-submit` |
| `jwt` | an App Store Connect API token (ES256, 20 minutes) for a person's own requests |

A release needs a successful run of the app's CI workflow (not a pull request's) on the tagged tree. A
manual run (`upload: false`) does everything up to the upload, signing included, and reads App Store
Connect with the key, so a change to the release can be tried without publishing anything:

```yaml
on:
  push:
    tags: ["v*.*.*"]
  workflow_dispatch:
permissions:
  contents: write
  actions: read
jobs:
  release:
    uses: LeanNative/leannative/.github/workflows/ios-release.yml@<commit>
    with:
      leannative: <commit>
      lean-packages: Lean LeanApp
      app-dir: LeanApp
      app-root: MyApp
      scheme: MyApp
      bundle-id: com.example.myapp
      team-id: ABCDE12345
      what-to-test: docs/testflight-what-to-test.txt
      upload: ${{ github.event_name == 'push' }}
    secrets:   # named: `secrets: inherit` reaches only a workflow in the caller's own organization
      ASC_KEY_ID: ${{ secrets.ASC_KEY_ID }}
      ASC_ISSUER_ID: ${{ secrets.ASC_ISSUER_ID }}
      ASC_PRIVATE_KEY: ${{ secrets.ASC_PRIVATE_KEY }}
      DEV_CERT_P12: ${{ secrets.DEV_CERT_P12 }}
      DEV_CERT_P12_PASSWORD: ${{ secrets.DEV_CERT_P12_PASSWORD }}
```

On a Mac, `lake build leannative/leannative-release` in the app's directory builds the tool into
`.lake/packages/leannative/framework/lean/.lake/build/bin/`; with `ASC_KEY_ID`, `ASC_ISSUER_ID`,
`APP_BUNDLE_ID` and the key in `~/.appstoreconnect/private_keys/` its `testflight` steps run there too.
`make check` runs `release-test`: a token minted with a key openssl made, verified by openssl; the policy;
every `testflight` step but `upload` against `framework/scripts/fake_asc.py`, a local stand-in for App Store
Connect; and a small app, signed ad hoc, through the bundle checks. `upload` (`xcrun altool`) runs only in a
real release.

**The Mac.** With `platform: macos` the same workflow releases the app's Mac Catalyst build: universal, exported as a
`.pkg`, uploaded with `altool -t macos`. Its manifest says what App Store Connect asks of a Mac app and not of an iPhone's:

```lean
  mac := .catalyst
  macSandbox := some {}                                        -- the App Sandbox, with outgoing connections
  macCategory := some "public.app-category.productivity"
```

The Mac build is then signed with entitlements of its own (push under its Mac name, the sandbox, `macEntitlements`), and
with the hardened runtime when it has a team; the iOS build's are as before. An app for both calls the workflow twice in
one run, once for each, so the two builds share a version and a number (a Mac app's build numbers rise across all its
versions, so one whose record has higher ones already gives `add-to-build-number`; `testflight check` refuses a number
that is too low before anything is built), and the Mac's call `needs` the other: two at
once on one Mac would undo each other's keychain search list. The GitHub release is the iOS call's. A person adds the
macOS platform to the app record in App Store Connect before the first upload. The Intel half of Lean's libraries is
fetched on the runner and checked against its digest; an owner's Mac that keeps the archive in `~/lean-x86_64` is not
asked to download it again.

**A build per pull request.** With `preview-version` (and `upload: true`) the same workflow uploads a build
of something not released, so a pull request can be tried on a phone before it is merged: it goes to
TestFlight's internal group under the version given, with no tag, no GitHub release, and no CI run looked for
(the caller makes the job `needs` its tests). Give each pull request a version of its own, since App Store
Connect wants a build number above the last one of the same version and a build number here is the calling
workflow's run number:

```yaml
  testflight:
    needs: [tests]
    if: github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name == github.repository
    permissions: { contents: write, actions: read }
    uses: LeanNative/leannative/.github/workflows/ios-release.yml@<commit>
    with:
      # … as above …
      upload: true
      preview-version: 0.2.${{ github.event.pull_request.number }}
      notes-line: echo "This build is pull request ${{ github.event.pull_request.number }}, not a release."
    secrets: { … }
```

A pull request from a fork has no secrets, hence the `if`. What to Test is the app's file, with `notes-line`'s
paragraph after it.

## What is trusted

| Layer | Status | How it is checked |
|---|---|---|
| Framework properties of `Html`, `Wire`, `toWire`, `dispatch`, `Session`, `Spec`, and `CmdSpec` | **Proven** | the framework's proof gate |
| An app's `update`/`view`/`cmds` | Application-specific | the app's supplied invariants, proofs, and proof gate; using the framework alone does not prove them |
| JSON codecs, the CLI loop, `LeanNative.Native` (the C entry points), the native support modules (`LeanNative.Native.*`) | Trusted, tested | `selftest`; `protocol_test.py`, itself validated against `framework/scripts/fake_cli.py`, an independent implementation of the protocol, and run against a small app on each Lean shell |
| The shell's agreement with the UI grammar (node decoding, dispatch, enums, events) | Checked as it builds | `LeanNativeShell/Check.lean`: the kernel and the build evaluate every row against `Wire.toJson` and `Event.fromJson?` |
| The shell itself (renderer, store, capabilities, C shim) and the retargeted libraries | Trusted, driven in the simulator and under Mac Catalyst | the apps' UI tests |
| An app's `perform` | the app's | that app's own tests |
| Lean's compiler and runtime, UIKit, iOS, and macOS | Trusted | — |

## Repository layout

```
README.md, PROTOCOL.md      this file; the wire protocol (nodes, events, seq, errors)
ROADMAP.md                  near-term and 2027 milestones (planned: pixel QA, post-link binary measurement, Mac Catalyst workbench)
Makefile                    check: the framework's checks
docs/JOURNEYS.md            visible-English VoiceOver selectors, hybrid English DSL, SPEC.md, and journey-qa
docs/ISSUES.md              issues moved from posix4e/elmlean
docs/BRIDGES.md             capabilities that need an app-owned bridge (Swift-only frameworks, ML), and their tests
docs/RUNTIME.md             runtime limitations of the toolchain framework/ pins (Lean 4.35 TCP close race)
.github/workflows/
  ios-app.yml               the reusable CI workflow for an app
  ios-release.yml           the reusable release workflow for an app (TestFlight, GitHub release)
  check.yml                 this repository's own CI in tiers (docs/CI.md): on a pull request, make check, every
                            example's builds and `simple`'s journey as a simulator smoke test; on `main`, also every
                            UI test and journey and the media; nightly, native-demo's UI tests under Mac Catalyst;
                            and ln/'s build and tests when it changes
framework/
  lean/                     Lake package `leannative`
    LeanNative/                Html, Wire, Erase, Program, Spec, Cmd (proven core); Json, Cli, CmdCli, Selftest,
                            Native (trusted shell); Gate; Proofs/ and Proofs.lean (the framework's gate);
                            Native/ (optional native support: BackgroundRun, the typed capability clients, EffectScope)
    LeanNativeTest/            the native support modules' tests and fixtures, the journey DSL and its text patterns,
                            Html's decorations, and a small app on each CLI shell (`make check`)
    LeanNativeRelease/         the release tool, `leannative-release` (ios-release.yml's steps)
    LeanNativeShell/               the native shell as Lean data; `lake exe leannative-shell <dir>` prints its Objective-C
  native/                   README (the shell, capabilities, Mac Catalyst, UI tests), c/ (the C shim), scripts/
                            (ios_lean_sources.sh, retarget_ar.py, …), ci/ (the workflow's scripts),
                            testkit/ (Objective-C XCTest helpers for an app's UI-test target only)
  scripts/                  check-axioms.sh, protocol_test.py, fake_cli.py, fake_asc.py
  Makefile                  the framework's own checks
examples/
  simple/                   the smallest useful app, one capability
  bluetooth-auth/           Face ID, Bluetooth LE and the keychain, with a scripted sensor for test mode
  native-demo/              every capability in one app, no Swift
ln/                         the rewrite, started beside framework/ on a newer compiler: its pins, test framework
                            and `lntool doctor`; no app uses it yet (ln/README.md)
```

Until 2026-10-28 the framework also had a generated mode: `elmgen` printed a SwiftUI app from the proven
definitions, held to the Lean CLI by lockstep tests and an independent LCNF translator, with the Todo,
Counter and Send examples. Native mode runs the proven definitions themselves, so that machinery was
removed; the tag `generated-mode` is its last commit.

## Notes

* A toggle event's `value` is authoritative: the app sets a flag, it does not flip one, so a retried
  toggle is harmless.
* `seq` and path elements are checked by value: `1.0` and `1e0` are accepted, `1.5` is `bad-json`.
  Literals with huge exponents or millions of digits are a known limit of Lean's JSON parser
  (PROTOCOL.md, "Shell limits").
* `lake` says "no default toolchain": run it inside a package (the toolchain is pinned there).
* A CLI appears to hang under the harness: it must print nothing but protocol lines on stdout; use
  `IO.eprintln` for diagnostics.
