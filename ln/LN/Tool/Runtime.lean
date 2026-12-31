module

public import Init.System.IO
public import LN.Tool.Archive
public import LN.Tool.Lock

/-!
The runtime bundle: Lean's own libraries for each Apple target, made from the two macOS archives of one release.
`manifest.txt` lists every file's sha256, and the bundle's is the manifest's own, so `ln.lock` pins all of it with
one line and anyone can make the same bundle again from the release.
-/

public section

namespace LN.Tool.Runtime

open System (FilePath)
open Archive

structure Target where
  name : String
  arch : Arch
  /-- `none` for macOS, whose libraries are the release's as they are. -/
  build : Option Build

def ios17 : UInt32 := version 17 0

def targets : List Target := [
  { name := "ios-arm64", arch := .arm64, build := some ⟨2, ios17⟩ },
  { name := "iossim-arm64", arch := .arm64, build := some ⟨7, ios17⟩ },
  { name := "catalyst-arm64", arch := .arm64, build := some ⟨6, ios17⟩ },
  { name := "catalyst-x86_64", arch := .x86_64, build := some ⟨6, ios17⟩ },
  { name := "macos-arm64", arch := .arm64, build := none },
  { name := "macos-x86_64", arch := .x86_64, build := none } ]

/-- What an app links, from a release's `lib/`. The runtime starts CaDiCaL, and `Lean.Data.Json` is in libLean. -/
def libraries : List FilePath :=
  ["lean" / "libLean.a", "lean" / "libStd.a", "lean" / "libInit.a", "lean" / "libleanrt.a", "lean" / "libcadical.a",
   "libuv.a", "libgmp.a"]

/-- The files of a whole bundle (or arm64-only bundle when `includeX86` is `false`), in the manifest's order. -/
def targetSet (includeX86 : Bool := true) : List Target :=
  if includeX86 then targets else targets.filter (·.arch == .arm64)

def names (includeX86 : Bool := true) : List String :=
  (targetSet includeX86).flatMap fun t => libraries.map fun l => s!"{t.name}/{l.fileName.get!}"

/-- `file`'s sha256. It is named relative to `dir`, so that no character of `dir` means anything to `shasum`. -/
def sha256 (dir : FilePath) (file : String) : IO String := do
  let out ← IO.Process.output { cmd := "/usr/bin/shasum", args := #["-a", "256", file], cwd := dir }
  if out.exitCode != 0 then throw (IO.userError s!"shasum failed: {out.stderr.trimAscii}")
  return (out.stdout.take 64).toString

/-- Where a release keeps `library`; a compiler built from source has all of them in `lib/lean`. -/
def locate (toolchain library : FilePath) : IO FilePath := do
  let asReleased := toolchain / "lib" / library
  if ← asReleased.pathExists then return asReleased
  let inLean := toolchain / "lib" / "lean" / library.fileName.get!
  if ← inLean.pathExists then return inLean
  throw (IO.userError s!"{asReleased} does not exist")

/-- What a toolchain says of its version; two of one release differ only in the platform, which is left out. -/
def release (toolchain : FilePath) : IO (List String) := do
  let text ← IO.FS.readFile (toolchain / "include" / "lean" / "version.h")
  return (text.splitOn "\n").filter fun l => l.startsWith "#define" && !l.startsWith "#define LEAN_PLATFORM_TARGET"

/-- The directory `out` goes in, and its name there. A path without a name of its own, such as `a/..`, is refused:
the unfinished bundle is made, and on failure removed, under a name derived from it. -/
def place (out : FilePath) : Except String (FilePath × String) := do
  let trimmed : FilePath := (out.toString.dropEndWhile (· == '/')).toString
  let some name := trimmed.fileName | throw s!"{out} does not name a new directory"
  return (trimmed.parent.getD ".", name)

/-- Writes the libraries of every target whose architecture `toolchain` has, and then the manifest. `out` must not
exist, and the directory it is in must. Gives the manifest's sha256, and says what it does through `log`. -/
def make (toolchain : Arch → Option FilePath) (out : FilePath) (log : String → IO Unit) : IO String := do
  let (parent, name) ← IO.ofExcept ((place out).mapError IO.userError)
  let out := parent / name
  if ← out.pathExists then throw (IO.userError s!"{out} exists already")
  if let (some a, some b) := (toolchain .arm64, toolchain .x86_64) then
    if (← release a) != (← release b) then throw (IO.userError s!"{a} and {b} are not of one release")
  -- beside `out`, and given its name only once it is whole; `createDir` fails if it is there, so it is ours to remove
  let part := parent / s!".{name}.part-{← IO.Process.getPID}"
  IO.FS.createDir part
  try
    let mut manifest := ""
    for t in targets do
      let some prefix_ := toolchain t.arch | continue
      IO.FS.createDir (part / t.name)
      for library in libraries do
        let source ← locate prefix_ library
        let file := s!"{t.name}/{library.fileName.get!}"
        let bytes ← IO.FS.readBinFile source
        -- also for macOS, where only the checks are wanted
        match relabel t.arch (t.build.getD ⟨1, 0⟩) bytes with
        | .error e => throw (IO.userError s!"{source}: {e}")
        | .ok (relabelled, n) =>
          IO.FS.writeBinFile (part / file) (if t.build.isSome then relabelled else bytes)
          log s!"{file}: {n.objects} objects, {n.unlabelled} without a platform"
        manifest := manifest ++ s!"{← sha256 part file}  {file}\n"
    IO.FS.writeFile (part / "manifest.txt") manifest
    let sha ← sha256 part "manifest.txt"
    IO.FS.rename part out
    return sha
  catch e =>
    IO.FS.removeDirAll part
    throw e

/-- What is wrong with the bundle in `dir`, whose manifest should have the sha256 `pinned`. Nothing the manifest
says is used before it is known to be the pinned one. Throws when there is no manifest to read. -/
def check (dir : FilePath) (pinned : Sha256) (includeX86 : Bool := true) : IO (List String) := do
  let manifest ← IO.FS.readFile (dir / "manifest.txt")
  let sha ← sha256 dir "manifest.txt"
  if pinned != .pinned sha then return [s!"its manifest is {sha}, but ln.lock pins {pinned.render}"]
  let wantTargets := targetSet includeX86
  let wantNames := names includeX86
  let lines := (manifest.splitOn "\n").filter (!·.isEmpty)
  if lines.map (fun l => (l.drop 66).toString) != wantNames then return ["its manifest does not list the files of a bundle"]
  let mut wrong := []
  for (line, file) in lines.zip wantNames do
    if !(← (dir / file).pathExists) then wrong := wrong ++ [s!"{file} is missing"]
    else if (← sha256 dir file) != (line.take 64).toString then wrong := wrong ++ [s!"{file} is not the pinned one"]
  let known := (wantNames ++ ["manifest.txt"] ++ wantTargets.map (·.name)).map fun (n : String) => dir / n
  for path in (← dir.walkDir).toList.mergeSort (·.toString ≤ ·.toString) do
    unless known.contains path do wrong := wrong ++ [s!"{path} is not part of it"]
  return wrong

structure MakeArgs where
  arm64 : Option String := none
  x86_64 : Option String := none
  out : Option String := none
  deriving BEq, Repr

def parseMake : List String → MakeArgs → Except String MakeArgs
  | [], a =>
    if a.out.isNone then .error "runtime make needs --out"
    else if a.arm64.isNone && a.x86_64.isNone then .error "runtime make needs --arm64 or --x86_64"
    else .ok a
  | "--arm64" :: v :: rest, a => parseMake rest { a with arm64 := some v }
  | "--x86_64" :: v :: rest, a => parseMake rest { a with x86_64 := some v }
  | "--out" :: v :: rest, a => parseMake rest { a with out := some v }
  | other :: _, _ => .error s!"unknown argument, or one without its value: {repr other}"

end LN.Tool.Runtime
