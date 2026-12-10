# Roadmap

Concrete milestones for LeanNative beyond the current iOS / Mac Catalyst shell, reusable CI/release workflows, and
proven `Html`/`Session`/`Spec` core. Day-to-day defects and narrower tasks live in
[GitHub Issues](https://github.com/LeanNative/leannative/issues).

## Near-term: Journeys and pixel-level QA

- **Merge PR #112 (`english-journeys-and-qa`).** Land visible-English VoiceOver selectors (`Find.{field, toggle,
  picker, labeled}`), the hybrid inline English DSL (`LeanNative.Journey.English`), deterministic `--spec` living
  specifications (`SPEC.md`), and `framework/native/ci/journey-qa` with mandatory sabotaged negative controls
  ([docs/JOURNEYS.md](docs/JOURNEYS.md)).
- **Adopt across examples and reusable CI.** Migrate `examples/bluetooth-auth` and `examples/native-demo` to the
  visible-English journey DSL and expose an opt-in `journey-qa` step in `.github/workflows/ios-app.yml` alongside
  `wire-journeys` and `journey-media`.
- **Pixel-level visual negative controls in `journey-qa`.** Extend the mandatory negative-control suite beyond
  text-claim and hollow-step mutations to pixel-level sabotage: cropped, blank, clipped, off-screen, and
  checkpoint-swapped Simulator PNGs. The auditor must trip on layout defects (a button pushed off screen or a
  truncated readout) even when the accessibility tree still contains the underlying label string.

## Post-link binary measurement (`Lean → C → Asm → Lean`)

`leannative-release verify-app` and `framework/native/ci/check-frameworks` check bundle identity, entitlements,
signatures, Swift closure, and linked frameworks, but do not yet inspect the machine code compiled into the shipped
app binary.

- **Standalone post-link measurement tool.** Build a CLI tool paired with `verify-app` and `check-frameworks` that
  consumes compiler-emitted `.secret.json` metadata alongside the shipped **iOS ARM64 Mach-O** binary inside an
  `.app`/`.ipa` (and companion server or enclave **x86-64 ELF** binaries).
- **Round-trip lifting back into Lean.** Lift linked machine code back into Lean (`Lean → C → Asm → Lean`) to audit
  constant-time discipline and secret hygiene on the final binary rather than only at the Lean source level:
  - secret-dependent branches and short-circuit comparisons;
  - cold-path allocator spills leaving secret limbs unwiped on the stack at function return;
  - Clang `-O3` dead-store elimination deleting naive `memset` wipes before `free`;
  - stray debug assertions inflating binary size and introducing extra branches when `-DNDEBUG` is omitted.
- **ARM64 `PSTATE.DIT` enforcement.** Verify that ARM64 secret-handling entry points execute with Data Independent
  Timing (`PSTATE.DIT`) enabled and restored cleanly on Apple silicon.

## 2027: Unified native Mac Catalyst developer workbench

Build a native Mac Catalyst desktop workbench with LeanNative itself that unifies source-level testing telemetry
and post-link binary inspection in one application, governed by LeanNative's own `Spec` invariants:

- **`leancov` source lens.** Source-level branch coverage across `ite` and `match` arms, McCabe and Cognitive CRAP
  scores, differential fuzzing counts against reference oracles, and surviving AST mutants.
- **Lifted assembly taint and stack-residue lens.** Synchronized three-pane view linking Lean 4 source (`@[secret]`,
  `@*`, `@&`, `declassify%`), emitted C, and a lifted assembly instruction scrubber with live register taint
  (`Pub`, `Sec`, `ObjPtr`, `Cleared`) and stack-frame / heap-payload residue heatmaps marking every secret spill
  and every surviving zeroing store.
- **Proved UI truthfulness (`LeanNative.Spec`).** State and prove the workbench's own UI invariant via
  `LeanNative.Spec` (`Spec.reachable_inv`) so a positive verification badge can only appear when every underlying
  conjunct holds: clean binary secrecy audit, tripped negative controls, bounded timing statistic (`|t|`), complete
  branch coverage, and zero surviving mutants.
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
