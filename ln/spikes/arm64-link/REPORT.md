# Spike: mixed arm64 link (P0b)

**Verdict: yes on arm64 macOS.** LeanNative's own Lean code compiled by lean-silicon, the fork's C-built
libInit/libStd/libLean/libleanrt, and one clang shim TU link with 0 undefined symbols, run, and print the same bytes as
the same program built through Lean's C and clang. The same objects also link for iOS device and simulator with
0 undefined symbols and 0 linker warnings; those two binaries were **not run**.

Two limits on that verdict. The test programs run 111 of the 898 functions in LeanNative's 11 modules; the rest compile
and link but were not executed. And the recipe covers code that uses `Lean.Data.Json` and the like, not code that uses
`Lean.Expr` or the elaborator, which needs libleancpp.

Use the shim that exports **all 609** `lean.h` inlines (`gen_shim.py --all`), not a list of 157 names: 157 is a count
from a survey, not an upper bound.

## Question

Can lean-silicon arm64 objects for real LeanNative code, plus the fork's C-built archives, plus one shim TU for the
`lean.h` static inlines lean-silicon does not lower, link into a working arm64 macOS executable? Gate: 0 undefined.

## Setup

- Apple M4, macOS 27.3, Apple clang 21.0.0, SDK 27.3. Two other agents shared the machine; times vary with load.
- Toolchain: the fork's `build/release/stage1`, elan name `lnpp-local` (reports 4.38.0-pre, commit 259d89b5; its tree
  equals the release commit). Not the published release, which does not exist yet.
- lean-silicon `origin/ci/first` = ec9ecb1. LeanNative `origin/main` = d8049b1.
- Program: `examples/simple` in native mode. LeanNative pins stock v4.35.0, but **its modules built on the fork's 4.38
  without a source change**, so no fallback was needed. Thirteen modules: 11 `LeanNative.*`, `Simple.App`, and a driver
  (`driver/Trace.lean`) that calls the functions the iOS shell calls (start, event, system, drain, cap_result, wait)
  and prints every reply, after some bignum, string, float, sorting and fixed-width integer lines.
- A second driver (`driver/Commands.lean`) runs LeanNative's own `selftest`, `view` and `serve` commands on the same app.
- Only that import closure was built, not the rest of LeanNative (its shell generator, tests, release tool, capability
  clients, CryptoKit).

## Reproduce

    ./run.sh NEW_WORK_DIR LEAN_SILICON_REPO LEANNATIVE_REPO STAGE1_PREFIX lnpp-local V4.35_TOOLCHAIN/lib

`run.sh` refuses an existing work directory, removes nothing, and stops with an error if a full program does not link or
an output differs. It uses `compile.sh`, `more_part.sh`, `gen_shim.py`, `cover.py`, `driver/` and the name list in
`survey/` beside it. The current script ran once from an empty directory (`repro3/`, log in `logs/repro3.log`) and
exited 0. The first version ran twice before that (`repro/`, `repro2/`), and a reviewer ran it once more, with the same
undefined counts, object sizes and traces. In `repro/` and `repro2/`, `shim.c` is the 10-name version; in `repro3/` it
is the full one.

The survey of the toolchain's own modules is separate:

    survey.py SPIKE_DIR STAGE1_PREFIX LEAN4_SRC lnpp-local OUT_DIR JOBS Init Std

It compiles each module and writes `OUT_DIR/missing-inlines.txt`. With JOBS 0 it only lists the names from objects that
are already there. The first version compiled but did not write the list; run on the objects of that survey, the
corrected script gives the same 157 names.

The link is

    xcrun clang -arch arm64 -mmacosx-version-min=27.3 -Wl,-dead_strip -o trace-mixed obj/*.o shim.o \
      libLean.a libStd.a libInit.a libleanrt.a libcadical.a libgmp.dylib -luv -lc++

## Numbers

### Undefined symbols

| Link | Undefined |
|---|---|
| 13 lean-silicon objects, linked by the fork's `leanc`, no shim | 10, all from the driver's `Int8`/`Int32`/`Int64` lines |
| same, against the archives above (no libleancpp), no shim | 11 (the 10 and `lean_initialize`) |
| same, with the 609-inline shim | **0** |
| same, without `-dead_strip`, so nothing is hidden | **0** |
| `driver/Commands.lean` and 12 module objects, with the shim | **0** |
| `driver/Ints.lean` (every fixed-width signed operation), no shim | 126 |
| `driver/Inlines.lean` (other inlines, below), no shim | 23 |
| each of those two, with the 609-inline shim | **0** |

- **LeanNative's 11 modules and `Simple.App` need no shim entry at all**: lean-silicon lowers every inline they use.
- **157 is not an upper bound.** It is the number of distinct `lean.h` inlines left undefined when 1188 of Init and
  Std's 1189 modules are compiled by lean-silicon. More names exist:

  | Compiled by lean-silicon | Names |
  |---|---|
  | Init and Std, without `Init.Util` | 157 |
  | plus `lean_is_exclusive_obj`, which `Init.Util` declares and `driver/Inlines.lean` calls | 158 |
  | plus the `Lean` package (1522 of 1522 modules, 7 names beyond the 157) | 165 |

  The 7 are `lean_expr_data`, `lean_get_max_ctor_num_objs`, `lean_get_max_ctor_scalars_size`, `lean_get_max_ctor_tag`,
  `lean_get_usize_size`, `lean_manual_get_root` and `lean_nat_hash`. 165 is still only what these modules call.
- **A shim made from the 157 names fails on valid code.** `driver/LeanExpr.lean` linked with it leaves
  `lean_is_exclusive_obj` and `lean_expr_data` undefined, among others; the 609-inline shim supplies both.
- `Init.Util` does not compile: "unsupported inline @[extern] C pattern for Lean.keepEffect: lean_box(0)", a construct
  the fork added. This does not matter while Init is C-built, as here.

### Differential runs

| Comparison | Result |
|---|---|
| `Trace`, mixed vs `leanc` build of Lean's C | identical, 22,888 bytes |
| Same, linked without `-dead_strip`, and with the 10-name shim | identical |
| Same with 20,000 loop messages | identical |
| `Commands`, mixed vs clang: selftest, view, serve, and the plain form of selftest and serve | all 5 identical, same exit codes |
| `Ints.lean`, mixed vs clang | identical, 650 lines |
| `Inlines.lean`, mixed vs clang | identical, 13 lines |

`selftest` explored 2,000 steps, plus 2,000 with host answers. `serve` read 12 lines, including a stale sequence number,
malformed JSON and a bad path.

### How much of LeanNative that covers

Functions in each lean-silicon object, those that survive dead stripping in `Trace` or `Commands`, and those entered at
least once. The last column is from a clang build with profile counters on the same inputs, since lean-silicon has no
instrumentation; it is inferred for the lean-silicon build from the identical output.

| Module | Functions | Linked | Run |
|---|---|---|---|
| LeanNative.Html | 417 | 23 | 21 |
| LeanNative.Native | 100 | 18 | 18 |
| LeanNative.Wire | 88 | 5 | 5 |
| LeanNative.Program | 64 | 4 | 4 |
| LeanNative.CmdCli | 49 | 5 | 5 |
| LeanNative.Selftest | 48 | 21 | 21 |
| LeanNative.Cli | 36 | 12 | 12 |
| LeanNative.Json | 35 | 25 | 15 |
| LeanNative.Event | 26 | 4 | 3 |
| LeanNative.Cmd | 24 | 4 | 4 |
| LeanNative.Erase | 11 | 3 | 3 |
| **LeanNative, all 11** | **898** | **124** | **111** |
| Simple.App | 184 | 112 | 101 |

So "the program runs" covers 12% of LeanNative's functions and 55% of the app's. The first version of this report ran
`Trace` alone, which links only 89 of the 898, and did not say so.

### Which shim functions ran

`Ints.lean` calls 126 of the 157 names and `Inlines.lean` 22 more, plus `lean_is_exclusive_obj`. The other 9 were only
compiled: `lean_sarray_mark_linear`, `lean_sarray_propagate_mark`, `lean_string_mark_linear`,
`lean_string_propagate_mark`, `lean_string_uget_byte_fast`, `lean_version_get_major`, `lean_version_get_minor`,
`lean_version_get_patch` and `lean_void_mk`.

### Size, speed, memory

| | Mixed | Lean's C + clang, same link |
|---|---|---|
| Executable | 3,476,824 bytes | 3,349,944 bytes |
| 13 module objects | 1,214,216 bytes | 1,025,032 bytes |
| 20,000 messages, user time, two runs each, loaded machine | 0.56, 0.62 s | 0.62, 0.62 s |
| 20,000 messages, wall time, same runs | 0.64, 0.68 s | 0.70, 0.88 s |
| Peak footprint, same runs | 2.65, 2.57 MB | 2.56, 2.54 MB |
| `leaks --atExit`, 300 messages | 22 leaks, 688 bytes | 22 leaks, 688 bytes |

- Shim object: 1,632 bytes for the 10 names, 68,800 bytes for all 609 inlines. With `-dead_strip` the executable using
  the full shim is within 8 bytes of the other. Without `-dead_strip` it is 19,338,064 bytes.
- Speed and memory are the same within the noise: earlier runs gave 1.07 to 1.28 s and 0.91 to 1.11 s of wall time, with
  neither build ahead every time.
- The `leanc`-linked reference is 126 MB because `leanc` links the whole compiler through libleancpp's `lean_initialize`.

### Times

| Step | Time |
|---|---|
| lean-silicon build from clean, `LEAN_NUM_THREADS=5` | 82 s (305 s user); 279 s while the other agents were building (load average 39 at the end of that run); 176 s in `repro2`; 399 s in `repro3` with the machine at a load average near 50 |
| App and driver, `.olean` and `.c` | 5.8 s; 7.2 s loaded |
| lean-silicon, per module, one at a time | 0.35 to 1.8 s, 9.3 s for 13; 0.48 to 2.2 s loaded |
| clang -O2 on the same modules' C | 0.08 to 2.0 s, 5.1 s for 13 |
| Mixed link | 0.18 to 0.29 s; up to 0.33 s without `-dead_strip`, loaded |
| Init and Std survey, 1189 modules, 5 jobs | 167 s |
| Lean survey, 1522 modules, 4 jobs, loaded | 740 s |

lean-silicon's times include elaborating the source again and starting `lake env`; clang's start from finished C.

## Undefined before the shim

```
_lean_int32_neg
_lean_int32_of_nat
_lean_int32_shift_right
_lean_int32_to_int
_lean_int64_to_int_sint
_lean_int8_add
_lean_int8_neg
_lean_int8_of_nat
_lean_int8_sub
_lean_int8_to_int
```

With the archives and no libleancpp, also `_lean_initialize`. The 157 for Init and Std are in
`survey/missing-inlines.txt`, those for the Lean package in `survey-lean/missing-inlines.txt`, and those for `Ints.lean`
and `Inlines.lean` in `repro3/out/macos/more/*.undefined.txt`.

## How the shim is made

`gen_shim.py LEAN_H OUT_C --all` writes one C file. It includes the system headers, then `lean.h` with `static` defined
away. That leaves C99 `inline` definitions, and one `extern` declaration turns each into an external definition:

    extern __typeof__(lean_int8_add) lean_int8_add;

No signature is copied and the bodies are `lean.h`'s own. **Build one such shim per toolchain and target, with every
inline.** A file of names can be passed instead of `--all`; that is for measuring only.

The shim also defines one function that is not a `lean.h` inline: `lean_initialize`, which replaces libleancpp's version
and only calls `lean_initialize_runtime_module`. `--no-lean-initialize` leaves it out.

## Where this recipe stops

The link leaves out libleancpp, the compiler's C++ part. These 11 modules do not need it, but code that uses `Lean.Expr` or
the elaborator does. `driver/LeanExpr.lean`, a few lines on `Lean.Expr`:

| Link of `LeanExpr.lean`, compiled by lean-silicon | Undefined |
|---|---|
| shim with the 157 names, no libleancpp | 6: the 4 below, `lean_expr_data` and `lean_is_exclusive_obj` |
| shim with all 609, no libleancpp | 4: `lean_expr_mk_data`, `lean_expr_mk_app_data`, `lean_level_mk_data`, `lean_expr_dbg_to_string` |
| shim with all 609 and `--no-lean-initialize`, linked by `leanc` (which adds libleancpp) | **0**; output identical to clang's |

So lean-silicon objects are not the obstacle; such code needs libleancpp, and the executable `leanc` makes with it is 126 MB. A dead-stripped link with libleancpp was
not tried.

## What the plan did not list

1. **libLean.a is needed**, because LeanNative uses `Lean.Data.Json`.
2. **libcadical.a is needed.** The fork's libleanrt initialises CaDiCaL at start-up, so without it the link leaves one
   more undefined symbol (`CaDiCaL::Solver::~Solver()`). `ios_lean_sources.sh` does not list this library, so it must
   be added when LeanNative moves to the fork.
3. **`lean_initialize` must be supplied** when libleancpp is not linked. The shim has the same one-line version
   as `framework/native/c/leannative.c`. An app that links that file must use `gen_shim.py --no-lean-initialize`, or the
   symbol is defined twice.

## iOS device and simulator

Linked with `--platform ios` / `iossim`, minimum version 17.0, archives relabelled by LeanNative's `retarget_ar.py`,
and libgmp.a/libuv.a from the stock v4.35.0 toolchain: 3,648,544 and 3,660,664 bytes. What would make it fail:

- **Archives not relabelled.** The fork's local archives say macOS with minimum 27.3; the linker needs iOS ones.
- **Homebrew gmp and libuv.** This local fork build links macOS dylibs. iOS needs static ones, which the published
  toolchain has to bundle.
- **libcadical.a missing** from the app's library list, as above.
- **A shim built for another target.** It must be compiled with the iOS target triple, and again per toolchain
  version, since the bodies come from that toolchain's `lean.h`.
- **Relabelling is not recompiling.** The C archives were compiled against the macOS SDK. The link shows that every
  symbol exists on iOS, not that each behaves the same there.
- **No unwind tables.** lean-silicon objects have no `__compact_unwind`; clang's do. A C++ exception crossing a
  lean-silicon frame could not unwind, and crash reports would have to rely on frame pointers. Not tested.

## Not checked

- Nothing ran on a simulator or device.
- 787 of LeanNative's 898 functions in these modules were compiled and linked but not run.
- The published release toolchain, x86_64, and Mac Catalyst.
- LeanNative's `LeanNativeObjC` adapters, CryptoKit, sockets and timers.
- The 9 shim functions listed above, when called from lean-silicon code, and the lean.h inlines no program here
  calls.
- C++ exceptions crossing lean-silicon frames, and crash-report backtraces.

## Corrections after review

1. **157 called an upper bound (major): fixed.** The report now says what 157 counts, adds the `Lean` package survey (165
   names in all), and `run.sh` uses the 609-inline shim everywhere, including the iOS links. `run.sh` also shows the
   157-name shim failing. The plan file was **not edited**; it still says 157 in two places (the P0b gate paragraph and
   row 7 of the table). Suggested wording: "one clang shim TU that exports every `lean.h` inline (609 in this toolchain;
   lean-silicon leaves at least 165 of them undefined across Init, Std and Lean)".
2. **Coverage not stated (minor): fixed.** `Commands.lean` runs selftest, view and serve; `cover.py` gives the table above.
3. **survey.py did not write the list (minor): fixed.** It does now, and reproduces the 157 names from the first survey's
   objects. The Init and Std modules were not compiled again.
4. **`lean_initialize` and the scope of the recipe (minor): fixed.** Stated under "How the shim is made" and "Where this
   recipe stops", with `driver/LeanExpr.lean` as the test in `run.sh`.
