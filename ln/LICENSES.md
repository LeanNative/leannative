# Licences

What `ln/` is made of, under which licence, and what ends up inside an app that ships. This records facts and
open questions; it is not legal advice.

| Part | Licence | Where that is stated | Inside a shipped app? |
|---|---|---|---|
| This repository, `ln/` included | AGPL-3.0 | [`LICENSE`](../LICENSE), added in #138, whose description says "or later" | yes: an app links the framework |
| lean-silicon | AGPL-3.0-or-later | its `LICENSE` and SPDX headers | see "lean-silicon" below |
| lean-silicon's vendored X86 and Arm64 models | Apache-2.0 | its `vendor/*/LICENSE`, `vendor/x86/NOTICE` | no |
| The compiler, `leanplusplus/lean4` | Apache-2.0 | its `LICENSE` | its libraries, yes (Init, Std, the runtime); the compiler, no |
| GMP, with the compiler's release | LGPL-3.0 | the compiler's `LICENSES` | yes, where an app links the runtime with GMP (`framework/` does) |
| libuv, with the compiler's release | MIT, with parts under BSD-2-Clause and ISC | [libuv](https://github.com/libuv/libuv)'s `LICENSE` and `LICENSE-extra`; **the compiler's `LICENSES` does not list it** | yes, where an app links it (`framework/` does) |
| mimalloc, inside the compiler's runtime library | MIT | [mimalloc](https://github.com/microsoft/mimalloc)'s `LICENSE`; **the compiler's `LICENSES` does not list it** | yes, unless the runtime was built without it |
| OpenSSL, with the compiler's release | Apache-2.0 | [OpenSSL](https://github.com/openssl/openssl)'s `LICENSE.txt`; **the compiler's `LICENSES` does not list it** | only where an app links it (`framework/` does not) |
| What else the compiler's release bundles (LLVM, glibc, CaDiCaL, ...) | as its `LICENSES` says | its `LICENSES`, not checked here for further gaps | by what is linked |
| leanmeter `rt/` (planned) | Apache-2.0 | not written yet | Debug builds only |
| leanmeter, the rest (planned) | AGPL-3.0-or-later | not written yet | no: a separate program |

## Boundaries

- **`ln/` links into every app.** Its licence is therefore the one that decides what an app built on it may do.
- **lean-silicon stays a separate artifact.** `ln/` neither contains its source nor imports it; `ln.lock` pins a
  binary, which `lntool` will run as a program. If a runtime it supplies is linked into an app (`framework/`'s
  `lean-silicon` builds do this), that code is in the app, and its licence applies to it.
- **The runtime bundle** (`runtime.*` in `ln.lock`) is built from the compiler's sources, and is linked into apps.
- **`Tests/` and `LN/Test`** are never linked into an app.

## Decisions and Open Items

- **LeanNative stays strict AGPL-3.0 (no linking exception).** This repository (`ln/` included) remains under GNU AGPL-3.0 as stated in [`LICENSE`](../LICENSE), with no permissive linking exception for apps. Apps that link `ln/` or the framework must comply with AGPL-3.0.
- **Winnow (`winnowwallet/winnow-lean`) is switching from MIT to GNU AGPL-3.0** to align with LeanNative's AGPL-3.0 licence (while preserving third-party notices for its permissive dependencies).
- **uniml** (`posix4e/uniml`, AGPL-3.0), whose runtime the phone builds use: absorb the runtime or relicense it,
  before `ln/` links any of it. Nothing here does yet.
- **Notices.** libuv and mimalloc ask that their copyright notices go with every copy. The compiler's `LICENSES` has
  neither, so an app's list of notices cannot be made from it alone; the fork is adding them along with OpenSSL's.
- **"Or later".** The repository's `LICENSE` is the text of version 3; only `LeanNativeObjC/` and some scripts say
  "or later" in the files themselves.
