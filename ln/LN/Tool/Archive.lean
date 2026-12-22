module

/-!
Relabelling a static library for another Apple platform. A Lean release has its libraries for macOS; the same
ARM64 or x86_64 code links into an iOS, simulator or Mac Catalyst app once every object says it was built for that
platform, in its `LC_BUILD_VERSION`. Nothing else in the object changes, so its size and offsets do not either.
-/

public section

namespace LN.Tool.Archive

inductive Arch where
  | arm64 | x86_64
  deriving BEq, Repr

def Arch.name : Arch → String
  | .arm64 => "arm64" | .x86_64 => "x86_64"

/-- `cputype` in a Mach-O header. -/
def Arch.cpu : Arch → UInt32
  | .arm64 => 0x0100000c | .x86_64 => 0x01000007

/-- What an `LC_BUILD_VERSION` says: a platform's number in `mach-o/loader.h`, and the oldest system. -/
structure Build where
  platform : UInt32
  minos : UInt32
  deriving BEq, Repr

/-- `major.minor` as Mach-O writes it. -/
def version (major minor : UInt32) : UInt32 := (major <<< 16) ||| (minor <<< 8)

structure Counts where
  objects : Nat := 0
  /-- Objects without a platform, as assembly sources can give: `ld` links them for any, with a warning. -/
  unlabelled : Nat := 0
  deriving BEq, Repr

def u32 (b : ByteArray) (i : Nat) : UInt32 :=
  b[i]!.toUInt32 ||| (b[i + 1]!.toUInt32 <<< 8) ||| (b[i + 2]!.toUInt32 <<< 16) ||| (b[i + 3]!.toUInt32 <<< 24)

def putU32 (b : ByteArray) (i : Nat) (v : UInt32) : ByteArray :=
  (((b.set! i v.toUInt8).set! (i + 1) (v >>> 8).toUInt8).set! (i + 2) (v >>> 16).toUInt8).set! (i + 3) (v >>> 24).toUInt8

/-- The ASCII bytes from `i` up to `j`, without trailing spaces and zeros. -/
def ascii (b : ByteArray) (i j : Nat) : String :=
  let s := (b.extract i j).foldl (init := "") fun s c => s.push (Char.ofNat c.toNat)
  (s.dropEndWhile fun c => c == ' ' || c == '\x00').toString

/-- Relabels one object, the bytes from `start` up to `stop`; whether it had a platform. -/
def relabelObject (arch : Arch) (to : Build) (name : String) (start stop : Nat) (b : ByteArray) :
    Except String (ByteArray × Bool) := do
  if start + 32 > stop || u32 b start != 0xfeedfacf then throw s!"{name} is not a 64-bit Mach-O object"
  if u32 b (start + 4) != arch.cpu then throw s!"{name} is not {arch.name}"
  let mut b := b
  let mut at_ := start + 32
  let mut labelled := false
  for _ in [0:(u32 b (start + 16)).toNat] do
    if at_ + 8 > stop then throw s!"{name}: its load commands run past its end"
    let cmd := u32 b at_
    let size := (u32 b (at_ + 4)).toNat
    if size < 8 || at_ + size > stop then throw s!"{name}: a load command of {size} bytes"
    if cmd == 0x32 then -- LC_BUILD_VERSION: platform, minos, sdk
      if size < 24 then throw s!"{name}: an LC_BUILD_VERSION of {size} bytes"
      b := putU32 (putU32 (putU32 b (at_ + 8) to.platform) (at_ + 12) to.minos) (at_ + 16) to.minos
      labelled := true
    else if [0x24, 0x25, 0x2f, 0x30].contains cmd then -- LC_VERSION_MIN_*
      throw s!"{name} names its platform in an LC_VERSION_MIN command, which this does not rewrite"
    at_ := at_ + size
  return (b, labelled)

/-- The library with every object relabelled. Refuses a member that is neither an object for `arch` nor the
symbol table, and a library whose objects name no platform at all. -/
def relabel (arch : Arch) (to : Build) (b : ByteArray) : Except String (ByteArray × Counts) := do
  if ascii b 0 (min 8 b.size) != "!<arch>\n" then throw "not a static library"
  let size := b.size
  let mut b := b
  let mut at_ := 8
  let mut n : Counts := {}
  while at_ < size do
    if at_ + 60 > size then throw s!"a member header at {at_} runs past the end"
    let some length := (ascii b (at_ + 48) (at_ + 58)).toNat? | throw s!"the member at {at_} has no size"
    let stop := at_ + 60 + length
    if stop > size then throw s!"the member at {at_} runs past the end"
    let short := ascii b at_ (at_ + 16)
    -- BSD's long names: `#1/<length>`, the name being the first bytes of the member
    let (name, start) ←
      if short.startsWith "#1/" then do
        let some long := (short.drop 3).toNat? | throw s!"the member at {at_} has no name"
        if long > length then throw s!"the member at {at_} has a name longer than itself"
        pure (ascii b (at_ + 60) (at_ + 60 + long), at_ + 60 + long)
      else pure (short, at_ + 60)
    unless name.startsWith "__.SYMDEF" do
      let (b', labelled) ← relabelObject arch to name start stop b
      b := b'
      n := { objects := n.objects + 1, unlabelled := n.unlabelled + if labelled then 0 else 1 }
    at_ := stop + stop % 2
  if n.objects == n.unlabelled then throw "none of its objects names a platform"
  return (b, n)

end LN.Tool.Archive
