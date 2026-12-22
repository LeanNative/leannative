module

public import LN.Test
public import LN.Tool.Archive

namespace Tests

open LN LN.Test LN.Tool.Archive

def le32 (v : UInt32) : ByteArray := putU32 (ByteArray.mk #[0, 0, 0, 0]) 0 v

def words (l : List UInt32) : ByteArray := l.foldl (fun b v => b ++ le32 v) .empty

/-- An object with an unrelated load command, then an `LC_BUILD_VERSION` when given one, then four bytes of code. -/
def object (cpu : UInt32) (build : Option Build) : ByteArray :=
  let commands := words [0x2, 24, 1, 2, 3, 4] ++ match build with
    | some b => words [0x32, 24, b.platform, b.minos, b.minos, 0]
    | none => .empty
  words [0xfeedfacf, cpu, 0, 1, if build.isSome then 2 else 1, commands.size.toUInt32, 0, 0] ++ commands
    ++ words [0x32]

def pad (width : Nat) (s : String) : String := s.pushn ' ' (width - s.length)

/-- A member as `ar` on macOS writes it, `long` putting the name in front of the contents. -/
def member (name : String) (long : Bool) (contents : ByteArray) : ByteArray :=
  let body := if long then name.toUTF8 ++ contents else contents
  let header := pad 16 (if long then s!"#1/{name.length}" else name) ++ pad 32 "0" ++ pad 10 (toString body.size) ++ "`\n"
  header.toUTF8 ++ body ++ (if body.size % 2 == 1 then "\n".toUTF8 else .empty)

def library (members : List ByteArray) : ByteArray := members.foldl (· ++ ·) "!<arch>\n".toUTF8

public def macos : Build := ⟨1, version 15 0⟩
def ios : Build := ⟨2, version 17 0⟩

/-- An archive whose objects are for `build`, with every shape of member a release has. -/
public def sample (arch : Arch) (build : Build) (long : List Bool) : ByteArray :=
  library <| member "__.SYMDEF SORTED" true (words [7, 0x32]) ::
    member "asm.o" false (object arch.cpu none) ::
    long.zipIdx.map fun (l, i) => member s!"m{i}.o" l (object arch.cpu (some build))

def refusesArchive (b : ByteArray) (why : String) : Except String Unit :=
  match relabel .arm64 ios b with
  | .ok _ => .error s!"accepted, expected an error with {repr why}"
  | .error e => check ((e.splitOn why).length > 1) s!"the error {repr e} does not contain {repr why}"

public def archive : List Case := [
  -- the relabelled library is the one that would have been built for the other platform, byte for byte
  prop "archive.relabels-only-the-platform"
      (do return (← Gen.bool, ← (List.range (1 + (← Gen.bool).toNat * 3)).mapM fun _ => Gen.bool)) fun (intel, long) =>
    let arch := if intel then Arch.x86_64 else .arm64
    match relabel arch ios (sample arch macos long) with
    | .error e => .error e
    | .ok (b, n) => do
      checkEq "bytes" b.data (sample arch ios long).data
      checkEq "counts" n { objects := long.length + 1, unlabelled := 1 },

  test "archive.refuses" do
    refusesArchive "hello".toUTF8 "not a static library"
    refusesArchive (library []) "none of its objects names a platform"
    refusesArchive (library [member "a.o" true (object Arch.arm64.cpu none)]) "none of its objects names a platform"
    refusesArchive (sample .x86_64 macos [true]) "is not arm64"
    refusesArchive (library [member "a.bc" true (words [1, 2, 3, 4, 5, 6, 7, 8])]) "a.bc is not a 64-bit Mach-O object"
    let whole := sample .arm64 macos [true]
    refusesArchive (whole.extract 0 (whole.size - 1)) "runs past the end"
    refusesArchive (whole ++ "x".toUTF8) "a member header"
    refusesArchive (library [member "old.o" true
      (words [0xfeedfacf, Arch.arm64.cpu, 0, 1, 1, 16, 0, 0, 0x24, 16, 0, 0])]) "LC_VERSION_MIN"
    refusesArchive (library [member "bad.o" true
      (words [0xfeedfacf, Arch.arm64.cpu, 0, 1, 1, 16, 0, 0, 0x2, 4000, 0, 0])]) "a load command of 4000 bytes"
    let one (commands : List UInt32) := library [member "bad.o" true (words ([0xfeedfacf, Arch.arm64.cpu, 0, 1, 1, 16, 0, 0] ++ commands))]
    refusesArchive (one [0x2, 4, 0, 0]) "a load command of 4 bytes"
    refusesArchive (one [0x32, 16, 1, 0]) "an LC_BUILD_VERSION of 16 bytes"
    refusesArchive (one [0x2]) "its load commands run past its end"
    refusesArchive (library [member "short.o" true (words [0xfeedfacf, Arch.arm64.cpu])]) "short.o is not a 64-bit"
    refusesArchive ("!<arch>\n".toUTF8 ++ (pad 16 "#1/99" ++ pad 32 "0" ++ pad 10 "4" ++ "`\nabcd").toUTF8)
      "a name longer than itself",
]

end Tests
