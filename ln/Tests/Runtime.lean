module

public import LN.Test
import LN.Tool.Runtime
import Tests.Archive

namespace Tests

open LN LN.Test LN.Tool LN.Tool.Archive LN.Tool.Runtime
open System (FilePath)

/-- A toolchain with small libraries; `source` puts all of them in `lib/lean`, as a build from source does. -/
def toolchain (dir : FilePath) (arch : Arch) (version : String) (source : Bool := false) : IO FilePath := do
  IO.FS.createDirAll (dir / "lib" / "lean")
  IO.FS.createDirAll (dir / "include" / "lean")
  IO.FS.writeFile (dir / "include" / "lean" / "version.h")
    s!"#define LEAN_VERSION_STRING \"{version}\"\n#define LEAN_PLATFORM_TARGET \"{arch.name}\"\n"
  for l in libraries do
    let to := if source then ("lean" : FilePath) / l.fileName.get! else l
    IO.FS.writeBinFile (dir / "lib" / to) (sample arch macos [true, l.toString.length % 2 == 0])
  return dir

def failsWith (what : IO String) (why : String) : IO Unit := do
  let e ← try let _ ← what; pure none catch e => pure (some (toString e))
  match e with
  | none => throw (IO.userError s!"succeeded, expected an error with {repr why}")
  | some e => LN.Test.check ((e.splitOn why).length > 1) s!"the error {repr e} does not contain {repr why}"

def quiet (_ : String) : IO Unit := pure ()

/-- The names in `dir`, sorted. -/
def entries (dir : FilePath) : IO (List String) := do
  return ((← dir.readDir).toList.map (·.fileName)).mergeSort (· ≤ ·)

public def runtime : List Case := [
  -- the platform numbers are those of mach-o/loader.h
  test "runtime.targets" do
    checkEq "targets" (targets.map fun t => (t.name, t.arch, t.build.map fun b => (b.platform, b.minos)))
      [("ios-arm64", .arm64, some (2, 0x110000)), ("iossim-arm64", .arm64, some (7, 0x110000)),
       ("catalyst-arm64", .arm64, some (6, 0x110000)), ("catalyst-x86_64", .x86_64, some (6, 0x110000)),
       ("macos-arm64", .arm64, none), ("macos-x86_64", .x86_64, none)],

  test "runtime.place" do
    checkEq "a/b/" ((place "a/b//").toOption) (some ("a", "b"))
    checkEq "b" ((place "b").toOption) (some (".", "b"))
    for bad in ["", "/", ".", "..", "a/..", "a/../", "a/."] do
      LN.Test.check (place bad).toOption.isNone s!"{repr bad} was accepted",

  test "runtime.make-and-check" do
    IO.FS.withTempDir fun dir => do
      let arm ← toolchain (dir / "arm") .arm64 "1"
      let intel ← toolchain (dir / "intel") .x86_64 "1" (source := true)
      let from_ : Arch → Option FilePath | .arm64 => some arm | .x86_64 => some intel
      -- a name that means something to shasum, and a slash after it
      let sha ← make from_ (dir / "-b\\s/") quiet
      let b := dir / "-b\\s"
      checkEq "the same again" (← make from_ (dir / "again") quiet) sha
      checkEq "check" (← Runtime.check b (.pinned sha)) []
      checkEq "macos" (← IO.FS.readBinFile (b / "macos-arm64" / "libgmp.a")).data
        (← IO.FS.readBinFile (arm / "lib" / "libgmp.a")).data
      checkEq "nothing left behind" (← entries dir) ["-b\\s", "again", "arm", "intel"]
      failsWith (make from_ b quiet) "exists already"
      checkEq "another pin" (← Runtime.check b .pending) [s!"its manifest is {sha}, but ln.lock pins pending"]
      IO.FS.writeFile (b / "ios-arm64" / "libExtra.a") ""
      IO.FS.writeFile (b / "ios-arm64" / "libuv.a") ""
      IO.FS.removeFile (b / "macos-x86_64" / "libStd.a")
      checkEq "three faults" (← Runtime.check b (.pinned sha))
        ["ios-arm64/libuv.a is not the pinned one", "macos-x86_64/libStd.a is missing",
         s!"{b / "ios-arm64" / "libExtra.a"} is not part of it"]
      let half ← make (fun | .arm64 => some arm | .x86_64 => none) (dir / "half") quiet
      checkEq "one architecture" (← Runtime.check (dir / "half") (.pinned half))
        ["its manifest does not list the files of a bundle"]
      checkEq "one architecture (arm64-only pin)" (← Runtime.check (dir / "half") (.pinned half) (includeX86 := false)) [],

  -- a failure removes what it made and nothing else
  test "runtime.make-fails-cleanly" do
    IO.FS.withTempDir fun dir => do
      let arm ← toolchain (dir / "arm") .arm64 "1"
      let other ← toolchain (dir / "other") .x86_64 "2"
      IO.FS.createDir (dir / "mine")
      IO.FS.writeFile (dir / "mine" / "keep") ""
      let both (a b : FilePath) : Arch → Option FilePath | .arm64 => some a | .x86_64 => some b
      failsWith (make (both arm other) (dir / "out") quiet) "are not of one release"
      failsWith (make (both arm arm) (dir / "out") quiet) "is not x86_64"
      failsWith (make (both arm arm) (dir / "mine" / "..") quiet) "does not name a new directory"
      failsWith (make (both arm arm) (dir / "no" / "out") quiet) "no such file"
      IO.FS.removeFile (arm / "lib" / "libuv.a")
      failsWith (make (fun | .arm64 => some arm | _ => none) (dir / "out") quiet) "libuv.a does not exist"
      checkEq "what is there" (← entries dir) ["arm", "mine", "other"]
      checkEq "mine" (← entries (dir / "mine")) ["keep"],

  test "runtime.arguments" do
    checkEq "both" (parseMake ["--out", "o", "--x86_64", "i", "--arm64", "a"] {}).toOption
      (some { arm64 := some "a", x86_64 := some "i", out := some "o" })
    for bad in [[], ["--out", "o"], ["--arm64", "a"], ["--arm64", "a", "--out"], ["--arm64", "a", "--out", "o", "x"]] do
      LN.Test.check (parseMake bad {}).toOption.isNone s!"{repr bad} was accepted" ]

end Tests
