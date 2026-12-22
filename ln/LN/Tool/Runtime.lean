module

public import Init.System.IO
public import LN.Tool.Archive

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

def run (cmd : String) (args : Array String) (cwd : Option FilePath := none) : IO String := do
  let out ← IO.Process.output { cmd, args, cwd }
  if out.exitCode != 0 then throw (IO.userError s!"{cmd} failed: {out.stderr.trimAscii}")
  return out.stdout

def sha256 (file : FilePath) : IO String := do
  return ((← run "/usr/bin/shasum" #["-a", "256", file.toString]).take 64).toString

/-- Where a release keeps `library`; a compiler built from source has all of them in `lib/lean`. -/
def locate (toolchain library : FilePath) : IO FilePath := do
  let asReleased := toolchain / "lib" / library
  if ← asReleased.pathExists then return asReleased
  let inLean := toolchain / "lib" / "lean" / library.fileName.get!
  if ← inLean.pathExists then return inLean
  throw (IO.userError s!"{asReleased} does not exist")

/-- Writes the libraries of every target whose architecture `toolchain` has, and then the manifest. `out` must not
exist. Gives the manifest's sha256, and says what it does through `log`. -/
def make (toolchain : Arch → Option FilePath) (out : FilePath) (log : String → IO Unit) : IO String := do
  if ← out.pathExists then throw (IO.userError s!"{out} exists already")
  -- beside `out`, and given its name only once it is whole
  let part := out.addExtension s!"part-{← IO.Process.getPID}"
  IO.FS.createDirAll part
  try
    let mut manifest := ""
    for t in targets do
      let some prefix_ := toolchain t.arch | continue
      IO.FS.createDirAll (part / t.name)
      for library in libraries do
        let source ← locate prefix_ library
        let name := s!"{t.name}/{library.fileName.get!}"
        let bytes ← IO.FS.readBinFile source
        -- also for macOS, where only the checks are wanted
        match relabel t.arch (t.build.getD ⟨1, 0⟩) bytes with
        | .error e => throw (IO.userError s!"{source}: {e}")
        | .ok (relabelled, n) =>
          if t.build.isSome then IO.FS.writeBinFile (part / name) relabelled
          else discard <| run "/bin/cp" #[source.toString, (part / name).toString]
          log s!"{name}: {n.objects} objects, {n.unlabelled} without a platform"
        manifest := manifest ++ s!"{← sha256 (part / name)}  {name}\n"
    IO.FS.writeFile (part / "manifest.txt") manifest
    let sha ← sha256 (part / "manifest.txt")
    IO.FS.rename part out
    return sha
  catch e =>
    IO.FS.removeDirAll part
    throw e

/-- Holds the files of a bundle to its manifest; gives the manifest's sha256. -/
def verify (dir : FilePath) : IO String := do
  discard <| run "/usr/bin/shasum" #["-a", "256", "--strict", "-c", "manifest.txt"] dir
  sha256 (dir / "manifest.txt")

end LN.Tool.Runtime
