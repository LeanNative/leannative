module

public import LN.LockFile

/-! `ln.lock`: the compiler, lean-silicon and the runtime bundle that `ln/` is built with. -/

public section

namespace LN.Tool

def isHex (digits : Nat) (s : String) : Bool :=
  s.length == digits && s.all fun c => c.isDigit || ('a' ≤ c && c ≤ 'f')

inductive Sha256 where
  /-- Not published yet. -/
  | pending
  /-- Not shipped for this platform in this release. -/
  | unavailable
  | pinned (hex : String)
  deriving BEq, Repr

def Sha256.render : Sha256 → String
  | .pending => "pending"
  | .unavailable => "none"
  | .pinned hex => hex

/-- A release archive of the compiler. -/
structure Asset where
  /-- With `{version}` where the toolchain's version goes. -/
  name : String
  sha256 : Sha256
  deriving BEq, Repr

/-- The machines the compiler is released for, named as its release assets are. -/
inductive Platform where
  | darwin_aarch64 | darwin | linux
  deriving BEq, Repr

def Platform.name : Platform → String
  | .darwin_aarch64 => "darwin_aarch64" | .darwin => "darwin" | .linux => "linux"

structure Lock where
  toolchainFile : String
  githash : String
  darwinAarch64 : Asset
  darwin : Asset
  linux : Asset
  siliconRepo : String
  siliconVersion : String
  siliconCommit : String
  siliconDarwinAarch64Sha256 : Sha256
  siliconLinuxSha256 : Sha256
  runtimeVersion : String
  runtimeSha256 : Sha256
  deriving BEq, Repr

namespace Lock

def asset (l : Lock) : Platform → Asset
  | .darwin_aarch64 => l.darwinAarch64 | .darwin => l.darwin | .linux => l.linux

def siliconSha256? (l : Lock) : Platform → Option Sha256
  | .darwin_aarch64 => some l.siliconDarwinAarch64Sha256
  | .linux => some l.siliconLinuxSha256
  | .darwin => none

/-- Every key, in the file's order. -/
def entries (l : Lock) : List (String × String) :=
  [ ("version", "1"),
    ("compiler.toolchain-file", l.toolchainFile),
    ("compiler.githash", l.githash) ]
  ++ [Platform.darwin_aarch64, .darwin, .linux].flatMap (fun p =>
    [ (s!"compiler.{p.name}.asset", (l.asset p).name),
      (s!"compiler.{p.name}.sha256", (l.asset p).sha256.render) ])
  ++ [ ("lean-silicon.repo", l.siliconRepo),
    ("lean-silicon.version", l.siliconVersion),
    ("lean-silicon.commit", l.siliconCommit),
    ("lean-silicon.darwin_aarch64.sha256", l.siliconDarwinAarch64Sha256.render),
    ("lean-silicon.linux.sha256", l.siliconLinuxSha256.render),
    ("runtime.version", l.runtimeVersion),
    ("runtime.sha256", l.runtimeSha256.render) ]

/-- The file without its comments. -/
def render (l : Lock) : String := LockFile.render l.entries

def parse (text : String) : Except String Lock := do
  let found ← LockFile.parse text
  let get {α : Type} (key : String) (read : String → Except String α) : Except String α := do
    let some e := found.find? (·.key == key) | throw s!"{key} is missing"
    (read e.value).mapError (s!"line {e.line}: {key}: " ++ ·)
  let hex (digits : Nat) (s : String) : Except String String :=
    if isHex digits s then .ok s else .error s!"{repr s} is not {digits} lower-case hex digits"
  let sha (s : String) : Except String Sha256 :=
    if s == "pending" then .ok .pending
    else if s == "none" then .ok .unavailable
    else if isHex 64 s then .ok (.pinned s)
    else .error s!"{repr s} is neither 64 lower-case hex digits nor `pending`"
  let asset (p : Platform) : Except String Asset := do
    return { name := ← get s!"compiler.{p.name}.asset" .ok, sha256 := ← get s!"compiler.{p.name}.sha256" sha }
  get "version" fun v => if v == "1" then .ok () else .error s!"{repr v} is not 1, the only one this reads"
  let lock : Lock := {
    toolchainFile := ← get "compiler.toolchain-file" .ok
    githash := ← get "compiler.githash" (hex 40)
    darwinAarch64 := ← asset .darwin_aarch64
    darwin := ← asset .darwin
    linux := ← asset .linux
    siliconRepo := ← get "lean-silicon.repo" .ok
    siliconVersion := ← get "lean-silicon.version" .ok
    siliconCommit := ← get "lean-silicon.commit" (hex 40)
    siliconDarwinAarch64Sha256 := ← get "lean-silicon.darwin_aarch64.sha256" sha
    siliconLinuxSha256 := ← get "lean-silicon.linux.sha256" sha
    runtimeVersion := ← get "runtime.version" .ok
    runtimeSha256 := ← get "runtime.sha256" sha }
  for e in found do
    if (lock.entries.lookup e.key).isNone then throw s!"line {e.line}: {e.key} is not a key of ln.lock"
  return lock

end Lock

end LN.Tool
