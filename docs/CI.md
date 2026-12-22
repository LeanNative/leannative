# This repository's CI: what runs where

`check.yml` runs this repository's own checks in tiers. A pull request runs everything that needs no simulator
plus one short simulator smoke test. The slow simulator suites, the evidence and the media run once a change is
on `main`, and the Mac Catalyst UI tests run nightly.

## Tiers

| Job | When | What |
|---|---|---|
| `changes` | every pull request and push (Linux, seconds) | what the pull request touched; a pull request that changes only documentation (Markdown other than a `JOURNEYS_SPEC.md`, `docs/`, `LICENSE`) runs nothing else |
| `old-stack` | every pull request that changes code, every push to `main`, every manual run | `make check` (the framework's build, proofs and axiom gate, protocol harness, unit suites, release and scripts tests); each example's journeys executable; each example's Debug simulator build, checked for Swift and for the frameworks its manifest's `uses` decides; native-demo for Mac Catalyst with its UI tests built for it and no app linking XCTest; **the smoke**: `simple`'s journey `tour` on a simulator the job creates and deletes, judged by journey-qa and held to `examples/simple/JOURNEYS_SPEC.md` |
| `old-stack`, also | push to `main`, a manual run, or a pull request labelled `full-check` | native-demo's UI tests on the simulator (the selftest through the shell among them), native-demo's and bluetooth-auth's journeys, every run's evidence, and the media leannative.com publishes (`journey-media-simple`, `journey-media-bluetooth-auth`) |
| `old-stack`, also | a pull request touching `examples/native-demo/` or `examples/bluetooth-auth/` | that example's journeys and its `JOURNEYS_SPEC.md` check, without a recording or media |
| `ln-headless` | a pull request that changes `ln/` (other than its Markdown) or `check.yml`, every push to `main`, every manual run (Linux) | the new tree, [`ln/`](../ln/README.md), on the toolchain `ln/lean-toolchain` names: `lake build` with warnings as errors, `lake exe lntest` (the results are the artifact `ln-headless-<run>-<attempt>`), `lake exe lntool doctor --headless` |
| `check` | always | the status the ruleset requires: passes only when `changes` passed and `old-stack` and `ln-headless` each passed, or were skipped because the change has nothing for them to check |
| `ui-catalyst` | nightly at 07:17 UTC, and a manual run | native-demo's UI tests under Mac Catalyst on a GitHub-hosted runner (it needs the runner's own mouse and keyboard) |

To run every tier on a pull request before merging, add the `full-check` label or start the workflow by hand on
the branch (`gh workflow run check.yml --ref <branch>`; a manual run includes `ui-catalyst`).

## Where each UI test runs

The pull-request gate no longer runs the simulator's Objective-C UI tests. Each one still runs, here:

| Test or suite | Pull request | `main` | Nightly |
|---|---|---|---|
| `simple`'s journey `tour` (the smoke) | yes | yes, recorded, with media | |
| native-demo's journeys | when `examples/native-demo/` changes | yes, recorded, with media | |
| bluetooth-auth's journeys | when `examples/bluetooth-auth/` changes | yes, recorded, with media | |
| native-demo's `NativeDemoUITests` on the iOS simulator (all of them) | | yes | |
| `testSelftestThroughTheShell` (HTTP redirects and `maxBytes`, Keychain, CloudKit and push refusals, BackgroundRun, EffectScope, through the real shell) | | yes (simulator) | yes (Mac Catalyst) |
| `testARowsClickWithAModifierKey` | | yes (simulator) | yes (Mac Catalyst: the real click with command, shift, control) |
| `testScrollingToTheEndOfTheLog` | | yes (simulator: a drag) | yes (Mac Catalyst: the scroll wheel) |
| native-demo's `NativeDemoUITests` under Mac Catalyst | | | yes |

The three tests #145 removed from CI are back: they cost about 3 minutes on the self-hosted Mac (102 s, 53 s and
38 s in run 50669652176), which `main` and the nightly run can afford.

## When `main` is red

A pull request now merges before the simulator suites run, so `main` can go red where a pull request was green.

- A failure that is the runner's, not the code's (no simulator runtime, a runner that never started, a network
  download), is re-run once.
- A real failure is fixed, or the change that caused it reverted, within one working day. Until then nothing is
  released from `main`; merging other pull requests is not blocked.
- leannative.com takes its media from the newest successful push run of `check.yml`, so a red `main` leaves the
  site on the last green run's media.
