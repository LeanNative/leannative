# Roadmap

Concrete milestones for LeanNative beyond the current iOS / Mac Catalyst shell, reusable CI/release workflows, and
proven `Html`/`Session`/`Spec` core. Day-to-day defects and narrower tasks live in
[GitHub Issues](https://github.com/LeanNative/leannative/issues).

## Near-term: Journeys and pixel-level QA

- **Merge PR #112 (`english-journeys-and-qa`).** Land visible-English VoiceOver selectors (`Find.{field, toggle,
  picker, labeled}`), the hybrid inline English DSL (`LeanNative.Journey.English`), deterministic `--spec` living
  specifications (`SPEC.md`), and `framework/native/ci/journey-qa` ([docs/JOURNEYS.md](docs/JOURNEYS.md)). With its
  default heuristic backend `journey-qa` matches the quoted strings, numbers and approval/refusal words of each
  English claim against that claim's own snapshot text or step trace, does not judge screenshot or video images,
  and fails a run with a claim it cannot judge unless `--allow-unjudged` is given
  ([#113](https://github.com/LeanNative/leannative/issues/113)); judging the images needs an external model
  backend to be configured. Its negative control sabotages a checkpoint's claim text (two ways) and one step's
  action list, so it shows only that those text mutations do not pass.
- **Adopt across examples and reusable CI.** Migrate `examples/bluetooth-auth` and `examples/native-demo` to the
  visible-English journey DSL and expose an opt-in `journey-qa` step in `.github/workflows/ios-app.yml` alongside
  `wire-journeys` and `journey-media`.
- **Pixel-level visual negative controls in `journey-qa` (planned).** Extend the negative-control suite beyond
  text-claim and hollow-step mutations to pixel-level sabotage: cropped, blank, clipped, off-screen, and
  checkpoint-swapped Simulator PNGs. The auditor should then trip on layout defects (a button pushed off screen or a
  truncated readout) even when the accessibility tree still contains the underlying label string.

## Planned: post-link binary checking via standalone `lean-bincheck`

Status today: nothing in this section runs in LeanNative. [`lean-bincheck`](https://github.com/posix4e/lean-bincheck)
is an early, unproved linter over `objdump -d` text. It is not a lift into Lean and has no decoder, and it reports
CLEAN on four functions that branch on a secret (lean-bincheck #1). ARM64 Mach-O is untested in its CI, its
`dudect` oracle is not run in CI, and its manifest is hand-written; no compiler emits `.secret.json` yet. The
two-tier gate, the DOIT/DIT allowlist enforcement in apps, and the three-oracle scheme below are a design, partly
implemented.

`leannative-release verify-app` and `framework/native/ci/check-frameworks` check bundle identity, entitlements,
signatures, Swift closure, and linked frameworks, but do not yet inspect the machine code compiled into the shipped
app binary. Rather than embedding heavy ISA lifters inside `lean4` or forcing every LeanNative app to maintain
per-app Valgrind or bare-metal timing harnesses, the plan is for `verify-app` and `verify-ipa` to invoke standalone
**`lean-bincheck`** consuming compiler-emitted `.secret.json` metadata (also planned) alongside the shipped **iOS/macOS ARM64
Mach-O** binary (and companion server or enclave **x86-64 ELF** binaries):

- **Tier 1 — Fast PR gate (planned):** A static check of the disassembly of every `@[secret]` symbol in
  `.secret.json`, intended to enforce:
  - the **ARMv8.4 DIT (ARM64) / Intel DOIT (x86-64) opcode allowlist** on `.sec` operands (rejecting variable-latency
    `udiv`/`sdiv`/`div`/`idiv`, atomics/`lock`, and NEON/SSE/AVX vector ops);
  - freedom from secret-dependent branches and secret memory addresses (including rare `2^-224` carry paths dynamic
    runs miss);
  - zero unwiped `sp`/`%rsp` cold-path allocator stack spills surviving at function return;
  - surviving explicit heap zeroing stores defeating Clang `-O3` dead-store elimination before `free`;
  - `-DNDEBUG` hygiene (catching stray debug assertions and outlined fragments inflating the shipped Mach-O binary).
- **Tier 2 — Opt-in / release kernel equivalence (planned):** Machine-checked Lean kernel equivalence proofs
  (`LiftedBinary = LeanSpec`) on high-value cryptographic kernels prior to release tags and attested enclave builds.
- **No per-app Valgrind or `dudect` boilerplate (planned 3-oracle checks in `lean-bincheck`'s own CI):**
  The design is that LeanNative apps do not carry per-app Valgrind harnesses (Valgrind does not exist on iOS/macOS
  ARM64) or per-app `dudect` timing rigs. Instead, **Valgrind (`ctgrind` mutation corpus)**, **per-CPU-stepping
  `dudect`** (to test the ARMv8.4 DIT / Intel DOIT allowlist on Apple Silicon and Xeon steppings), and **runtime
  stack/heap sentinel canary probes** are to live one level up inside **`lean-bincheck`'s own CI** as oracles
  testing the linter and allowlist. Today the `dudect` oracle is not run in that CI, and Valgrind catches cases
  `lean-bincheck` misses (lean-bincheck #1).
- **ARM64 `PSTATE.DIT` & explicit hardware-only residual (planned):** Verify that ARM64 secret-handling entry points execute
  with Data Independent Timing (`PSTATE.DIT`) enabled and restored cleanly on Apple silicon, while explicitly
  documenting the software-unfixable hardware residual (an OS or hypervisor silently clearing `PSTATE.DIT`/`DOITM`,
  GoFetch/DMP data memory-dependent prefetchers, and Hertzbleed frequency scaling).

## 2027: Unified native Mac Catalyst developer workbench

Planned; none of it exists yet. Build a native Mac Catalyst desktop workbench with LeanNative itself that unifies source-level testing telemetry
and post-link binary inspection in one application, governed by LeanNative's own `Spec` invariants:

- **`leancov` source lens.** Source-level branch coverage across `ite` and `match` arms, McCabe and Cognitive CRAP
  scores, differential fuzzing counts against reference oracles, and surviving AST mutants.
- **Lifted assembly taint, DOIT/DIT allowlist, and stack-residue lens.** Synchronized three-pane view linking Lean 4
  source (`@[secret]`, `@*`, `@&`, `declassify%`), emitted C, and a lifted assembly instruction scrubber with live
  register taint (`Pub`, `Sec`, `ObjPtr`, `Cleared`), ARMv8.4 DIT / Intel DOIT opcode allowlist status (`DOIT-safe`
  vs. flagged `div`/`lock`/`xmm`/`neon`), and stack-frame / heap-payload residue heatmaps marking every secret spill
  and every surviving zeroing store.
- **Proved UI truthfulness (`LeanNative.Spec`).** State and prove the workbench's own UI invariant via
  `LeanNative.Spec` (`Spec.reachable_inv`) so a positive verification badge can only appear when every underlying
  conjunct holds: clean `lean-bincheck` binary secrecy audit, passing DOIT/DIT opcode allowlist (`doitAllowed`),
  tripped negative controls, per-stepping meta-oracle timing certification (`|t| < 4.50`), complete branch coverage,
  and zero surviving mutants.
- **Lean FRO 2027 compiler alignment.** Track the
  [Lean FRO Year 4 – Part 1 roadmap](https://lean-lang.org/fro/roadmap/y4-1/) (uniqueness annotations and
  stack-allocated objects scheduled for early 2027). Compile-time uniqueness (`@*`) makes unconditional secret
  zeroization and spill-free code generation sound without runtime reference-count branches.

## Related references

- **Interactive workbench preview (browser):**
  [Lean Developer Workbench Preview](https://posix4e.github.io/lean-unique/inspector.html)
- **Cross-project compiler and verification roadmap:**
  [Lean Uniqueness & Secrecy Roadmap](https://posix4e.github.io/lean-unique/roadmap.html)
- **Companion book (outside-in LeanNative and five-seam verification):**
  [Growing Verified Systems](https://posix4e.github.io/growing-verified-systems/)
- **Journeys and QA guide:** [docs/JOURNEYS.md](docs/JOURNEYS.md)
