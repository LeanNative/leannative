# Spike: one release for six Apple targets (P0b)

**Verdict: yes.** `examples/simple`'s app code, compiled through Lean's C and clang, links with 0 undefined symbols and
0 linker warnings against the libraries `lntool runtime make` takes from one Lean++ release, for all six targets.
On the five that run on a Mac the output is the same, byte for byte (22,888 bytes).

| Target | Links | Ran on |
|---|---|---|
| macos-arm64 | yes | the Mac |
| macos-x86_64 | yes | the Mac, under Rosetta |
| catalyst-arm64 | yes | the Mac |
| catalyst-x86_64 | yes | the Mac, under Rosetta |
| iossim-arm64 | yes | iOS 27.0 simulator (iOS 26.5 too, by hand) |
| ios-arm64 | yes | **not run**: that needs a device |

The Intel compiler itself works under Rosetta: with it, `lake build --wfail` of `ln/` takes 27 s and all 36 cases of
`lntest` pass as x86_64. Its first start takes 35 s, while macOS translates it.

## What was built

- Toolchains: the macOS arm64 and x86_64 archives of the release leanplusplus/lean4 v4.38.0-lnpp.2, and the runtime
  bundle `ln.lock` pins, made from them. (The iOS 26.5 run was by hand, on CI's builds of the same source.)
- Program: the driver of `../arm64-link`, which calls what the iOS shell calls (start, event, system, drain, cap_result,
  wait) on `Simple.App` and prints every reply, after some bignum, string, float and fixed-width integer lines.
- Apple M4, macOS 27.3, Xcode's clang.

    ./run.sh NEW_WORK_DIR LEANNATIVE_REPO ARM64_TOOLCHAIN X86_64_TOOLCHAIN BUNDLE

It takes about 70 s.

## Limits

- This is the app's Lean code with a command-line driver, not the app: no UIKit, no app bundle, no signing.
- The simulator runs the program with `simctl spawn`, not as an installed app.
- Rosetta is not an Intel Mac.
- `lean_initialize` must come from the program, as it does in `framework/native/c/leannative.c`: the one in the
  release's libleancpp starts the whole compiler, and the bundle leaves that library out.
