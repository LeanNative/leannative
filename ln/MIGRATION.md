# Migrating apps from `framework/` to `ln/`

`ln/` replaces `framework/`'s JSON/simulator-first runtime with a schema-driven UI tree (`LN.UI`), a pure proven runtime step (`LN.Core.Rt`), typed capabilities locked in `caps.lock` (`LN.Core.Cap`), and deterministic headless testing (`LN.Host.Mem`, `LN.Host.Line`, `LN.Test.World`, `LN.Test.Journey`).

## Module mapping

| `framework/` | `ln/` | Notes |
|---|---|---|
| `LeanNative.Html` | `LN.UI` (`LN.Core.Tree`, `LN.Core.Check`, `LN.Core.Wire`) | Generic `Tree σ F`; `Html Msg := View UI Msg`, `Wire UI` drops closures |
| `LeanNative.Cmd` + `Effects.cap` (JSON) | `LN.Core.Cmd` + `LN.Core.Cap` | Flat `Cmd Msg` list, `ScopeId`, single monotonic `Book`, typed `Cap Req Resp` + `caps.lock` |
| Ad-hoc `Task`/`IO` helper code | `LN.Core.Worker` | Pure `Worker` monad (files, streams, sleep, caps) run off the main loop |
| `LeanNative.Native.App` | `LN.App UI Model Msg` | `init : Model × Cmd Msg`, `update : Msg → Model → Model × Cmd Msg`, `view : Env → Model → Html Msg`, `subs` |
| `LeanNative.Gate` / `Erase` | `LN.Core.Rt.step` / `Rt.admit` | Single safe late-event gate tied to `e.path` and compact `ActTree` frame spans |
| `LeanNative.Proofs` | `LN.Core.RtProofs` + `LN.Core.Sat` | `ui_sat`, `Tree.sat_guarded`, `Spec.trace_origin` |
| Simulator-only `LeanNative.Journey` | `LN.Host.Mem`, `LN.Host.Line`, `LN.Test.World`, `LN.Test.Journey` | Fast pure host with virtual clock, fakes, line protocol, and seeded replay |

## 1. Views: `identified`, `decorated`, root-only `split`/`tabs`

- `identified` and `decorated` are **functions**, not constructors:
  ```lean
  .identified "counter" <| .section "Counter" "" [...]
  (Html.button "Done" .plain (some .done)).decor { key := "cmd+d" }
  ```
- Pattern match on `.node` with the kind first (constructor functions are not patterns):
  ```lean
  def label? : Html Msg → Option String
    | .node .button (props := ⟨label, _⟩) .. => some label
    | .node .text (props := p) .. => some p.s
    | _ => none
  ```
- `tabs` and `split` are **root-only** (`Fault.notRoot` if nested inside `col`, `screen`, `list`, etc.).
- **Id rules** (`Tree.fault?`):
  - Empty ids (`""`) are refused anywhere (`Fault.emptyId`).
  - Siblings cannot share an id (`Fault.sameId`).
  - Every `screen`, `sheet`, `alert`, every child of `list`/`section`, every editable control (`field`, `input`, `toggle`, `picker`, `stepper`, `disclosure`), and—below the root—**every ancestor of any such node** needs an id (`Fault.noId` / `Fault.ancestorNoId`).
  - As a result, edit event paths contain only non-empty `.id` steps (`Tree.path_of_edit`).

## 2. Commands, scopes, and subscriptions (`LN.Core.Cmd` & `LN.Core.Rt`)

Replace `cmds : Msg → Model → List Cmd` and `perform : Cmd → Effects Host → IO Unit` with a pure `update : Msg → Model → Model × Cmd Msg`.

- `Cmd Msg` is a flat list of `Act Msg` (`call`, `send`, `withSecret`, `after`, `cancel`).
- `Book` assigns one monotonic counter across calls, `withSecret`, timers, and subscriptions; numbers are never reused.
- Group related calls and timers under a `ScopeId` and emit `[.cancel scope]` to stop them together.
- `Sub.dup?` checks for duplicate `(cap, req)` subscription keys; `RtState.heard` refuses to deliver ambiguous duplicate subscriptions.
- **Late-event rule (`Rt.admit`)**:
  - `.act` slots (buttons, submit, dismiss, back, refresh, tab select, document link) run only when `e.frame` is still kept, the target is found by id, and the message now equals the message on the touched frame.
  - `.edit` slots (field, input, toggle, picker, stepper, disclosure) run whenever the target node is found by id with the same kind, regardless of `e.frame`.
  - Refusals emit `Out.reject why frame wire` so the host redraws to match the model.
  - **Next-frame double taps**: once a tap updates the model and draws frame `f + 1`, a second tap stamped `f + 1` is a fresh tap. Guard in-flight actions with a busy flag in `Model` (e.g., `opening : Bool` in [Examples/Simple.lean](Examples/Simple.lean) disabling the button while true).

## 3. Typed capabilities and append-only `caps.lock` (`LN.Core.Cap`)

Instead of passing untyped `Json` to `fx.cap "open" ...`, declare each capability once as `Cap Req Resp`:

```lean
def openUrl : Cap String Bool where
  id := ⟨0x0101⟩
  name := "open"
  layout := "string->bool"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := "https://leannative.com"
  sampleResp := true
  fake url := .ok (url.startsWith "https://" || url.startsWith "http://")
```

One declaration generates:
- canonical wire codecs (`encodeReq`/`decodeReq`/`encodeResp`/`decodeResp`)
- typed commands/subscriptions (`Caps.openUrl.call`, `.send`, `.sub`)
- deterministic fake handler (`Caps.openUrl.defaultFake`, overridable via `.fakeWith`)
- golden bytes and FNV-1a layout hash locked in [`caps.lock`](caps.lock)

`Cap.checkAppendOnly` refuses removing, reordering, renaming, or changing the layout/hash/golden bytes of any locked `CapId`. When a capability's wire layout changes, keep the old row untouched and append a new `CapId`.

## 4. Off-main-loop Lean capability code (`LN.Core.Worker`)

Write multi-step Lean-side file, streaming, delay, and capability logic in the pure `Worker` monad (`readFile`, `writeFile`, `openStream`, `readChunk`, `closeStream`, `withStream`, `emit`, `sleep`, `callCap`). `Worker.withStream` guarantees `closeStream` runs on both success and failure. `LN.Core.Worker` has no `IO`, `Task`, `Float`, or `Lean.Json` dependencies, so it runs deterministically on `MemHost` and maps directly onto a background thread in a native host.

## 5. Side-by-side: `examples/simple` → `ln/Examples/Simple.lean`

`framework/` (`examples/simple/Simple/App.lean`):
- `view` omits ids on `screen`, `list`, `section`, `input`, and note rows.
- `perform` calls `fx.cap "open" (Json.mkObj [("url", Json.str url)]) ...`.
- Journeys require booting an iOS simulator.

`ln/` ([Examples/Simple.lean](Examples/Simple.lean)):
- `view` adds ids on `screen`, `list`, `section`, `input`, controls, and rows (`note-{i}`).
- `update` returns `Caps.openUrl.call site (fun r => .opened (r.toOption == some true))` and tracks `opening : Bool`.
- `spec` uses `ui_sat [view, Fits]` to get `Spec.trace_origin`.
- `tour : UIJourney Model Msg` runs directly in `lake exe lntest` via `MemHost` (recorded with `--stamp` in CI).

## 6. Choosing a proof style

- **`ui_sat`** (`Examples/Simple.lean`, `Tests/Simple.lean`): prove exact preconditions over the view when disabled controls enforce invariants.
- **Zero separate view proof** (`Examples/NoProofCounter.lean`): wrap an arbitrary `Html RawMsg` via `.mapMsg (guard m)` where `guard : RawMsg → Msg` maps out-of-range actions to `.ignored`. `Tree.sat_guarded` discharges `Spec.view_sat` in one line regardless of how `rawView` changes.

## 7. Headless testing: `Mem`, `Line`, `World`, and `Journey`

1. Run journeys on `MemHost`: define a `UIJourney Model Msg` (or schema-generic `Journey σ Model Msg`) and register `j.toCase "mem.my-app" app` in `Tests.lean`. Run with `lake exe lntest --only mem.my-app --stamp` to record elapsed time.
2. Explore advertised events: call `exploreAll` to walk every event a view advertises (`Tree.advertises`), and `explore` / `exploreMany` for `SplitMix`-seeded walks covering stale replays, capability replies, virtual clock advances, subscriptions, and environment changes. Re-running with the reported failing `seed` replays the exact same `ExploreFailure`.
3. Cross-language smoke tests: drive any `App` through `LN.Host.Line` (`START`, `TOUCH`, `EVENT`, `REPLY`, `TICK`, `DRAIN`, `ENV`, `STATE`, `QUIT`) with hex-encoded payloads and deterministic line-by-line output.
4. Keep `ln/` core modules pure: run `check-imports.lean` and `check-axioms.lean` after adding `LN.Core.*` modules, and verify `ln/caps.lock` stays append-only (`mem.caps-lock`).
