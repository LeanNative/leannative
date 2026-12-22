# This repository's CI: what runs where

`check.yml` runs this repository's own checks in tiers. A pull request runs everything that needs no simulator
plus one short simulator smoke test. The slow simulator suites, the evidence and the media run once a change is
on `main`, and the Mac Catalyst UI tests run nightly.
`downstream.yml` builds the apps that depend on this repository, nightly ([Downstream](#downstream)).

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

## Downstream

`downstream.yml` runs nightly at 09:41 UTC and by hand. It answers one question: does this repository's `main`
still build the apps that depend on it? Each consumer is built twice, one job each:

- **pin**: the consumer's HEAD as it is, with the LeanNative commit it pins.
- **main**: the same HEAD with LeanNative at this repository's `main`. Nothing the consumer tracks is edited: Lake's
  own `.lake/package-overrides.json` names the other commit, or, for a consumer that expects a LeanNative checkout
  beside its own, that checkout is at the other commit.

Only the headless part of each consumer's own checks runs: its Lean build and its test executables. No simulator, no
app build, no signing. The consumers, their commands and the runner each needs are `CONSUMERS` in
`framework/scripts/downstream.py`.

| Consumer | Repository | Pins LeanNative by | Runner |
|---|---|---|---|
| `mailvault` | posix4e/mailvault | a git `rev` in `app/lakefile.toml` | macOS (links CryptoKit) |
| `winnow` | winnowwallet/winnow-lean | a git `rev` in `LeanApp/lakefile.toml` | Linux |
| `deskpilot` | posix4e/deskpilot | nothing: a checkout at `../leannative`. Its pin leg builds `known_good` in `CONSUMERS`, a commit it was seen to pass at | macOS (Objective-C) |
| `book` | posix4e/growing-verified-systems | a git `rev` in `code/vouch/lakefile.toml` | Linux |

The run's summary is a table of consumer, leg, result, consumer SHA and LeanNative SHA. A cell is one of:

- `passed`.
- `failed`: Lake could not load the packages with LeanNative in place, or one of the consumer's checks failed.
- `known`: the main leg failed at the one command that the consumer's `known` entry in `CONSUMERS` names.
- `error`: the consumer could not be read or cloned, a toolchain or LeanNative did not download, or the job left no
  result. The other consumers still run.
- `skipped`: the consumer is private and there is no secret to read it with.

Any `failed` or `error` fails the run. What the two legs say together:

- pin passes, main fails: `main` broke the consumer, or lacks something the consumer's pin has. The nightly run opens
  one issue, `downstream: <consumer> breaks on main`, rewrites its text while the break lasts, and closes it once the
  main leg passes. Closed by hand before that, it is opened anew the next night.
- both fail: the consumer's HEAD is broken by itself, and no issue is opened here.
- pin fails, main passes: the consumer needs something newer than its pin. For `deskpilot`, whose pin is ours, move
  `known_good` forward to a `main` commit it passes at: while its pin leg fails, no break by `main` is reported.

**A known break** keeps its issue open and is named in the summary, but does not fail the run, so that the next break
does. It is not a pass. There is one: `deskpilot`'s journeys import `LeanNative.Journey.Wire` and
`LeanNative.TagDeriving`, which #127 removed; its app, tests and command-line tool still have to build. Its journeys
are its last check, so only a further break of the journeys themselves goes unseen. When the main leg passes again, the
summary says to remove the entry.

**The secret.** `DOWNSTREAM_READ_TOKEN` is needed only for a consumer marked `private` in `CONSUMERS`: a fine-grained
token that can read that repository's contents and nothing else. Without it, such a consumer is skipped, with a notice.
With it, the consumer's build output is still kept out of this repository's logs, which are public: the run says only
which command failed. The four consumers above are public, so the workflow needs no secret for them, and one that
can no longer be read is an `error`, not a skip.

**One consumer by hand**: `gh workflow run downstream.yml -f consumer=winnow`, or the same commands on your own
machine, where `--work` names an empty folder the consumer is cloned into:

```sh
python3 -I framework/scripts/downstream.py run winnow main --work /tmp/winnow-main
```
