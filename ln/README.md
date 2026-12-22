# ln: the new LeanNative tree

`ln/` is where LeanNative is being rewritten, next to `framework/`, which every app still uses. So far it holds
the ground the rest is built on: the pins (`ln.lock`), the test framework (`LN.Test`), `lntool doctor`, and the UI
language (`LN.UI`). There is no runtime, host or capability here yet, so nothing draws a view.

It is a Lake package of its own, on a different compiler from `framework/`: the release of
[leanplusplus/lean4](https://github.com/leanplusplus/lean4) that [`lean-toolchain`](lean-toolchain) names. Every
Lean file is a `module` from its first line.

## Build and test

In `ln/`:

```
lake build
lake exe lntest
lake exe lntool doctor
```

With elan installed, the first command installs the toolchain. `ln.lock` has each release archive's checksum
(`pending` for an artifact not published yet); nothing compares one with a download yet, and what `doctor`
checks of the installed compiler is its commit. To use a compiler you built
yourself, link it (`elan toolchain link my-lean <its stage1 directory>`) and run `lake +my-lean build`; `doctor`
then fails its `lean.githash` check, as it should, unless that compiler is the pinned commit.

## Tests

A test is a `Case` in the list `Tests.cases`: an id that never changes, and a kind.

| Kind | Fails when |
|---|---|
| `test` | its `IO` throws |
| `prop` | a generated value breaks the property (100 values by default; no shrinking) |
| `golden` | its text differs from `golden/<id>.txt` |
| `bench` | never: nothing measures one yet, so it is reported as skipped |

A failure is followed by the command that runs it again exactly:

```
lake exe lntest --only <id> --seed <s>
```

A panic ends the run at once, with exit status 1 and Lean's message on stderr. (Lean itself would go on with a
default value, and the case could pass.) No summary or repro line follows; the case that panicked is the one after
the last line of `--ndjson`, in the order of `--list`.

Seeds come from [`seeds.lock`](seeds.lock), so every run is the same run; `--fresh-seeds` takes a new one from the
clock and prints it. `--ndjson <path>` writes one JSON object a case. Two runs write the same bytes, unless
`--stamp` adds times or a failure's own message holds something that changes, such as a temporary file's name.
`--update` rewrites goldens. `lake exe lntest --help` lists the rest.

## The UI language

| Module | Has |
|---|---|
| `LN.UI` | the 29 kinds of node, `Html Msg`, decorations. All an app imports |
| `LN.Core.Tree` | one tree for every language: a view, the wire a host gets, finding a node by ids, events |
| `LN.Core.Check` | the rules a tree keeps (ids, which kinds may stand where, 256 levels), and where one is broken |
| `LN.Core.Wire`, `LN.Core.Codec` | the bytes, each with one form; equality; a hash |
| `LN.Core.Sat` | `ui_sat`: proving what a view's messages may be |
| `LN.Meta.UiSchema` | `ui_schema`, which makes a language from its declaration; `LN/UI.lean` is one |

Each module's own documentation says how to use it. `Tests/Simple.lean` is a small app's view with its proof, and
`golden/ui.wire-format.txt` has one node of each kind with its number, its bytes in hex and its hash, to check a host
written in another language against.

An app's link must take its start from `runtime_initialize_<module>`, as Lean's own `main` does, and leave out the
object of `LN.Meta.UiSchema`, with `-dead_strip`. The linker then drops the functions that name it, and with them
Lean's elaborator. The case `ui.no-command-in-an-app` checks the initializers, not a link.

## doctor

`lake exe lntool doctor` holds the machine to [`ln.lock`](ln.lock): the compiler's commit, the tools, Xcode, its
SDKs and an iOS simulator runtime. `--headless` leaves out what only an Apple build needs, `--require-pinned`
refuses a `pending` checksum, `--json` prints one object. It exits 0 when nothing failed, 1 when a check failed,
2 for wrong usage, and 4 when `ln.lock` or a fact could not be read. `doctor` changes nothing.

## The runtime bundle

An app links Lean's own libraries, which a release has only for macOS. `lntool runtime make` writes them for each
Apple target, from the ARM64 and the x86_64 macOS archives of the pinned release:

```
lake exe lntool runtime make --arm64 <toolchain> --x86_64 <toolchain> --out <new directory>
lake exe lntool runtime check <directory>
```

It changes one thing in each object, the platform its `LC_BUILD_VERSION` names; Lean does not support this. The
targets are `ios-arm64`, `iossim-arm64`, `catalyst-arm64`, `catalyst-x86_64`, `macos-arm64` and `macos-x86_64`.
`make` refuses two toolchains that are not of one release. The same release always gives the same bytes, and
`runtime.sha256` in `ln.lock` is the sha256 of the bundle's
`manifest.txt`, which `check` compares.

To move to another compiler release, change `lean-toolchain`, and `compiler.githash` and the checksums in
`ln.lock`, `runtime.sha256` included. Nothing else names them.

CI builds and tests this tree in the job `ln-headless` ([../docs/CI.md](../docs/CI.md)). Licences are in
[LICENSES.md](LICENSES.md).
