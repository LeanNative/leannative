# Journeys v2 and the 3-Layer App Abstraction

LeanNative Journey v2 (`Hybrid H`) replaces the v1 inline English macro DSL, Vision OCR audit (`journey-qa`), regex selectors, and committed `SPEC.md` prose diffs with a compact, structurally honest driver protocol and deterministic execution trace. It shares one core model across Apple UIKit / Mac Catalyst and bare-metal / host-compiled LeanNative Unikernel framebuffer targets.

## Core Principles

1. **Zero untrusted prose claims.** There is no `claim : String` parameter anywhere in Journey v2. `trace.md` and `trace.json` are rendered strictly from executed driver actions, verifications, visual audits, captures, and `oracleCheck` results.
2. **Visible-label / VoiceOver surface first.** Elements are addressed strictly by `(role, label, scope)` (`Target`) with exact multiplicity (`count == 1`). There is **no general `.id` constructor**.
3. **Audited `Scope.rowKey` policy.** Dynamic collections whose visible text collides may scope targets with `Scope.rowKey domain key` (wire `rowKey` stripped of any leading `"rowKey:"`). Using `Scope.rowKey` on a non-row/static control is refused both by Lean (`Snapshot.resolve`) and by the driver (`LNDriver.m`), and every `rowKey` used during a run is printed visibly under `### Audited Row Keys` in `trace.md`.
4. **Per-phase non-vacuity.** `RunTrace.validate` rejects any phase (unless explicitly marked `allowEmpty := true`) that completes without at least one verification/audit/oracle check or one mutating `acted` event where `afterHash != beforeHash`.
5. **Honest target-specific visual audits.** Zero OCR and zero fragile median/quantile screenshot text-contrast heuristics. On UIKit, a strictly read-only `#if DEBUG` inspector (`LNDebugInspector`) reports geometry, clipping, truncation, 5-point `hitTest:withEvent:` occlusion, and resolved WCAG contrast; Release builds strip it completely and are gated by `check-debug-clean`.

## The 10-Op Wire Protocol (`LeanNative.Journey.Protocol`)

JSON-lines over `127.0.0.1:<port>` (`\n`-terminated UTF-8; replies are `{"ok":true,...}` or `{"ok":false,"error":"..."}`).

| Op | Purpose | Key fields |
|---|---|---|
| `launch` | Launch the app with verbatim `env` | `env` (no implicit `LEAN_COV_*` forwarding in `Journey.launch`) |
| `snapshot` | Atomic accessibility/layout snapshot | `includeHidden` → `frameId`, `viewport`, `safeArea`, `nodes[]`, `frameHash` |
| `act` | Execute an action on a unique visible target | `frameId` (stale rejected), `target` (strict `count == 1`), `action` (`tap`, `press`, `drag`, `type`, `toggle`, `choose`, `key`, `scroll`, `swipeLeading`, `swipeTrailing`, `contextMenu`), `timeoutMs` → `frameId`, `hitPoint`, `beforeHash`, `afterHash` |
| `waitIdle` | Wait for two matching idle frames | `timeoutMs` → `frameId`, `frameHash` |
| `pixels` | Hash/region-first pixel readback and PNG capture | `region?`, `saveTo?`, `prevHash?` → `frameId`, `width`, `height`, `sha256`, `blank`, `changedPct`, `pngPath?` |
| `auditVisual` | Structural visual audit (`LNDebugInspector` / `ownerId` + glyph ring) | `rules` (`safeTop`, `safeBottom`, `minContrastX10 := 25` default / `45` strict WCAG AA, checks) → `frameId`, `issues[]` |
| `configure` | Appearance, text scale, locale | `appearance?`, `textScale?`, `locale?` (on Simulator, `Journey.configure` runs `/usr/bin/xcrun simctl ui <udid> appearance <mode>` when `LEANNATIVE_SIMULATOR_UDID` is set) |
| `lifecycle` | App/device lifecycle transitions | `background`, `foreground`, `lock`, `powerBtn`, `terminate` |
| `log` | Emit diagnostic log line | `message` |
| `fail` | Record failure screenshot and fail XCTest | `message` |
| `end` | Close session cleanly | — |

### Modules

- `LeanNative.Journey.Protocol`: `Role`, `Scope`, `Target`, `Rect` (`Rect.parse`), `NodeState`, `NodeAction`, `NodeView`, `Snapshot` (`findAll`, `resolve`), `VisualIssue`, `AuditRules`, `PixelStats`, `ActResult`, `ActKind`, `ConfigureOpts`, `LifecycleAction`, `parseKey`, `WireRequest`, and JSON codecs.
- `LeanNative.Journey.Slot`: opt-in typed `ValueSlot α` (`label`, `scope`, `role`, `format`, `parse?`) and localized `StringKey` (`key`, `resolve`, `.ofTable`).
- `LeanNative.Journey.Trace`: `TraceEvent` (zero prose fields), `PhaseRecord`, `RowKeyAudit`, `RunTrace`, `RunTrace.validate`, `tracesToJson`, and `renderMarkdown`.
- `LeanNative.Journey`: `DriverBackend`, `tcpBackend` (preserving Lean 4.35 `awaitSocket` polling), `Flow := ReaderT Session IO`, `LeanNative.Journey`, verbs (`phase`, `launch`, `snapshot`, `waitIdle`, `tap`, `press`, `drag`, `enter`, `setToggle`, `choose`, `scrollTo`, `swipeLeading`, `swipeTrailing`, `contextMenu`, `pressKey`, `readValue`, `expect`, `expectValue`, `expectValueContains`, `expectValuePrefix`, `expectSlot`, `expectKey`, `expectAbsent`, `expectEnabled`, `frame`, `focused`, `auditVisual`, `configure`, `lifecycle`, `capture`, `oracle`, `oracleCheck`, `waitUntil`, `pause`, `log`, `expectBool`, `expectEq`, `digits`), and `Journey.main`.

## UIKit Inspector and Release Safety

- `LeanNativeShell/Grammar.lean` and `Render.lean` expose VoiceOver labels for `stepper` (`accessibilityLabel`), `disclosure` (`accessibilityValue`: `"expanded"` / `"collapsed"`), and row swipe/menu/pointer custom actions.
- `LNDebugInspector` is wrapped completely in `#if DEBUG ... #endif` and connects outbound to `127.0.0.1:<LEANNATIVE_INSPECTOR_PORT>` (no listening socket inside the app). It performs strictly read-only main-thread checks: clipping, truncation, effective alpha, 5-point `hitTest:withEvent:` occlusion, and resolved WCAG relative-luminance contrast (default `AuditRules.minContrastX10 := 25` / `2.5:1`, since stock iOS 27.2 `systemBlue` on `grayButtonConfiguration` measures `2.9:1` and `secondaryLabelColor` measures `3.3:1`, while `2.5:1` still catches `fg == bg` `1.0:1` and wrong-theme regressions; pass `{ minContrastX10 := 45 }` explicitly for strict WCAG AA on Unikernel framebuffer or custom palettes).
- Disabled controls (`!enabled`), private UIKit nav-bar fade chrome, zero-alpha ancestors (and their descendants), and `UIButton.titleLabel` (already checked on the button itself) are skipped to avoid duplicate or false-positive alerts.
- `framework/native/ci/check-debug-clean <path>` scans Mach-O binaries / `.app` bundles (including `*.debug.dylib`) with `nm` and `strings`, failing if `LNDebugInspector` or `LEANNATIVE_INSPECTOR_PORT` is present. CI workflows run it on Release simulator, device, and archive builds.

## 3-Layer App / Renderer / Host (Unikernel) Abstraction

LeanNative separates portable app metadata and runtime logic from Apple UIKit/Xcode and from EL2 hardware policy:

1. **App (`LeanNative.AppSpec`, `LeanNative.HostRuntime`)**:
   - `AppVersion` (`.fixed`, `.settings`) and portable `AppSpec` (`name`, `displayName`, `bundleId`, `version`, `uses`, `unlisted`) with zero UIKit/Xcode/EL1/EL2 fields.
   - `HostEffects`, `HostApp` (extending `CmdApp`), and single-threaded **`CooperativeRuntime`** (`IO.Ref`-only, zero `Std.Mutex`/`Std.Condvar`/`IO.asTask`) exposing `start`, `event`, `system`, `drain`, `capResult`, `pendingCaps`, and `stepOnce` — runnable in a bare-metal EL1 Unikernel poll loop or deterministic host harness with exception isolation.
   - `LeanNative.Native` stays backward-compatible via `Effects.toHostEffects` and `App.toHostApp`.
2. **Renderer (`LeanNativeShell.Manifest`, `Render.lean`, `Grammar.lean`)**:
   - `Manifest` bridges to `AppSpec` via `Manifest.toAppSpec`, `Version.toAppVersion` / `ofAppVersion`, and `abbrev AppleManifest := Manifest`.
3. **Host / Unikernel (`LeanNativeShell.HvcTable`)**:
   - Derives a compact binary `hvcTable` (47 entries, opcodes `0x0100..0x012E`) 1:1 from `LeanNativeShell.capabilities` with `#guard HvcTable.problems == []`.
   - Maps each capability to a least-privilege `S2mpuDomain` bitmask (`modem`, `wifi`, `bt`, `camera`, `ufs`, `vault`, `usb`, `display`, `none`).
   - `UnikernelManifest.validate` rejects unmapped-block violations (`0..7`), `sharedBlock` overlaps, bad safe areas, unknown capabilities, and any `fixedBaseAddr?` colliding with `0x86000000..0x86BFFFFF` (`MODEM_RFCFG_RAW_BASE` + `MODEM_RFCFG_GZ_BASE`).
   - `compilePolicy` resolves exact and `family.*` capability grants into a `HvcPolicy`; `renderHvcHeader` emits freestanding C (`LNHvcCaps.h`, `<stdint.h>` only, zero JSON/heap/libc).

## Running Tests and CI

### Framework checks (no simulator)

```bash
make check
cd framework/lean && lake test
```

Runs `build` (including `LeanNative.AppSpec`, `LeanNative.HostRuntime`, `LeanNativeShell.HvcTable`, `LeanNative.Journey.{Protocol,Slot,Trace}`), `axioms`, `protocol`, `native-support` (including `journey-v2-test` and `app-abstraction-test`), `release`, and `scripts` (including `test_export_evidence.py`, `test_journey_media.py`, and `test_check_debug_clean.py`).

`LeanNativeTest/Journey.lean` (`journey-v2-test`) exercises all 10+1 wire ops and includes 5 planted-defect negative tests:
- hollow phases rejected by `RunTrace.validate` (empty, capture-only, and no-op `act`),
- occluded control rejected by `auditVisual`,
- `fg == bg` low contrast (`1.0:1`) rejected by `auditVisual` under default `minContrastX10 := 25`, and `3.0:1` rejected under explicit strict `{ minContrastX10 := 45 }`,
- duplicate button rejected by `act` (`count != 1`),
- `Scope.rowKey` on a static control rejected.

### Simulator journeys

```bash
(cd examples/simple && lake build journeys)
APP_DIR=examples/simple APP_ROOT=Simple SCHEME=Simple \
  UI_JOURNEY="$PWD/examples/simple/.lake/build/bin/journeys" \
  UI_RECORDING=none framework/native/ci/ui-tests
```

- CLI usage: `<journeys> [journey slugs...] <evidence dir>` (no `--spec-out` flag and no `LEANNATIVE_DRIVER` gate).
- On a passing, validated run, writes `journeys.json`, `trace.json`, and `trace.md` into `$UI_OUT` (plus `screenshots/<name>.png`). Nothing is written if any journey fails or fails `RunTrace.validate`.
- `ui-tests` forwards caller (or `test-env`) `LEAN_COV_FILE` (resolved to an absolute path against host cwd) and `LEAN_COV_SITES` directly to the test runner as `TEST_RUNNER_LEAN_COV_FILE` / `TEST_RUNNER_LEAN_COV_SITES` — never `LEAN_COV_DEFER_INIT`.
- `export-evidence` hashes `journeys.json`, `trace.json`, and `trace.md` into `artifacts_sha256` when present; `journey-media` remains optional and decoupled.

### Release cleanliness check

```bash
framework/native/ci/check-debug-clean path/to/Release.app
```
