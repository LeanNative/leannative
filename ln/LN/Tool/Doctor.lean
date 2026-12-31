module

public import Lean.Data.Json.Printer
public import LN.Tool.Lock

/-!
`lntool doctor`'s judgement: a pure function of `ln.lock` and the facts about this machine. `LN.Tool.Facts`
collects the facts; the tests give made-up ones.
-/

public section

namespace LN.Tool

open Lean (Json)

/-- The answer to one question about the machine. -/
inductive Probe (α : Type) where
  | found (value : α)
  /-- The thing asked about is not installed. -/
  | missing (why : String)
  /-- The question could not be answered. -/
  | broken (why : String)

structure Host where
  /-- As `uname -s` prints it. -/
  os : String
  /-- As `uname -m` prints it. -/
  arch : String

def Host.platform? (h : Host) : Option Platform :=
  match h.os, h.arch with
  | "Darwin", "arm64" => some .darwin_aarch64
  | "Darwin", "x86_64" => some .darwin
  | "Linux", "x86_64" => some .linux
  | _, _ => none

structure AppleFacts where
  rosetta : Probe Unit
  xcode : Probe String
  /-- SDK name and its version. -/
  sdks : List (String × Probe String)
  /-- The usable iOS simulator runtimes. -/
  iosRuntimes : Probe (List String)

structure Silicon where
  path : String
  sha256 : Probe String

structure Facts where
  host : Probe Host
  /-- The line of the lock's toolchain file. -/
  toolchain : Probe String
  leanVersion : Probe String
  leanGithash : Probe String
  lakeVersion : Probe String
  elanVersion : Probe String
  /-- What `LEAN_SILICON` names, if it is set. -/
  silicon : Option Silicon
  /-- In-tree `lean-bincheck` in the toolchain prefix, if installed. -/
  bincheck : Probe String
  /-- `none` with `--headless`: they were not collected. -/
  apple : Option AppleFacts

structure Policy where
  /-- Skip what only building an Apple app needs. -/
  headless : Bool := false
  /-- A pending sha256 fails instead of warning. -/
  requirePinned : Bool := false

inductive Level where
  | ok | skip | warn | fail
  /-- Not judged, because the fact could not be collected. -/
  | unknown
  deriving BEq, Repr

def Level.name : Level → String
  | .ok => "ok" | .skip => "skip" | .warn => "warn" | .fail => "fail" | .unknown => "unknown"

structure Finding where
  check : String
  level : Level
  message : String
  deriving BEq, Repr

/-- The version in a toolchain id: what follows `:v` in `<owner>/<repo>:v<version>`. -/
def versionOf? (toolchain : String) : Option String :=
  match toolchain.splitOn ":v" with
  | [origin, version] => if (origin.splitOn "/").length == 2 && !version.isEmpty then some version else none
  | _ => none

/-- Judges a found fact; one that is missing gets the level `absent`, and one that is broken is unknown. -/
def judgeProbe {α : Type} (check : String) (p : Probe α) (absent : Level) (f : α → Level × String) : Finding :=
  match p with
  | .found a => let (level, message) := f a; { check, level, message }
  | .missing why => { check, level := absent, message := why }
  | .broken why => { check, level := .unknown, message := why }

def judgePin (policy : Policy) (check what : String) (sha : Sha256) : Finding :=
  match sha with
  | .pinned hex => { check, level := .ok, message := s!"{what}: sha256 {hex}" }
  | .unavailable => { check, level := .skip, message := s!"{what}: not published for this release" }
  | .pending =>
    { check, level := if policy.requirePinned then .fail else .warn, message := s!"{what}: its sha256 is still pending in ln.lock" }

def judgeApple (host : Probe Host) (a : AppleFacts) : List Finding :=
  let intel := match host with | .found h => h.arch == "x86_64" | _ => false
  let rosetta : Finding :=
    if intel then { check := "apple.rosetta", level := .skip, message := "this is an Intel Mac" }
    else judgeProbe "apple.rosetta" a.rosetta .warn fun () => (.ok, "x86_64 programs run")
  [ rosetta, judgeProbe "apple.xcode" a.xcode .fail fun v => (.ok, v) ]
  ++ a.sdks.map (fun (name, v) => judgeProbe s!"apple.sdk.{name}" v .fail fun v => (.ok, v))
  ++ [ judgeProbe "apple.ios-runtime" a.iosRuntimes .fail fun names =>
        if names.isEmpty then (.fail, "no iOS simulator runtime is installed") else (.ok, ", ".intercalate names) ]

def judge (policy : Policy) (lock : Lock) (facts : Facts) : List Finding :=
  let version? := match facts.toolchain with | .found id => versionOf? id | _ => none
  let asset (p : Platform) := (lock.asset p).name.replace "{version}" (version?.getD "{version}")
  let pin (p : Platform) := judgePin policy s!"pin.compiler.{p.name}" (asset p) (lock.asset p).sha256
  [ judgeProbe "host" facts.host .fail fun h =>
      match h.platform? with
      | some p => (.ok, s!"{h.os} {h.arch}, compiler asset {asset p}")
      | none => (.fail, s!"{h.os} {h.arch}: ln.lock has no compiler for it"),
    judgeProbe "elan" facts.elanVersion .warn fun v => (.ok, v),
    judgeProbe "toolchain" facts.toolchain .fail fun id =>
      if (versionOf? id).isSome then (.ok, id)
      else (.fail, s!"{lock.toolchainFile} says {repr id}, which is not <owner>/<repo>:v<version>"),
    judgeProbe "lean.githash" facts.leanGithash .fail fun hash =>
      if hash == lock.githash then (.ok, hash)
      else (.fail, s!"the lean on PATH was built from {hash}, but ln.lock pins {lock.githash}"),
    judgeProbe "lean.version" facts.leanVersion .fail fun v =>
      match version? with
      | none => (.ok, v)
      | some want =>
        if (v.splitOn s!"(version {want},").length == 2 then (.ok, v)
        else (.warn, s!"{lock.toolchainFile} names version {want}, but this is {v}"),
    judgeProbe "lake" facts.lakeVersion .fail fun v => (.ok, v),
    pin .darwin_aarch64, pin .darwin, pin .linux,
    judgePin policy "pin.lean-silicon.darwin_aarch64"
      s!"{lock.siliconRepo} {lock.siliconVersion} (darwin_aarch64)" lock.siliconDarwinAarch64Sha256,
    judgePin policy "pin.lean-silicon.linux"
      s!"{lock.siliconRepo} {lock.siliconVersion} (linux)" lock.siliconLinuxSha256,
    judgePin policy "pin.runtime" s!"runtime bundle {lock.runtimeVersion}" lock.runtimeSha256,
    match facts.silicon with
    | none => { check := "lean-silicon", level := .skip, message := "LEAN_SILICON is not set" }
    | some s => judgeProbe "lean-silicon" s.sha256 .fail fun got =>
      let hostPlat? := match facts.host with | .found h => h.platform? | _ => none
      match hostPlat?.bind lock.siliconSha256? with
      | none => (.warn, s!"{s.path} has sha256 {got}, and ln.lock has no lean-silicon pin for this host")
      | some .unavailable => (.warn, s!"{s.path} has sha256 {got}, and ln.lock has no lean-silicon pin for this host")
      | some .pending => (.warn, s!"{s.path} has sha256 {got}, and ln.lock has none to compare it with")
      | some (.pinned want) =>
        if got == want then (.ok, s!"{s.path} is the pinned binary")
        else (.fail, s!"{s.path} has sha256 {got}, but ln.lock pins {want}"),
    judgeProbe "lean-bincheck" facts.bincheck .warn fun path => (.ok, path) ]
  ++ match policy.headless, facts.apple with
    | true, _ => [{ check := "apple", level := .skip, message := "--headless" }]
    | false, some a => judgeApple facts.host a
    | false, none =>
      [{ check := "apple", level := .fail, message := "this is not a Mac: pass --headless where no Apple app is built" }]

/-- 4 when a fact could not be collected, for the report is then incomplete; else 1 when a check failed; else 0. -/
def exitCode (findings : List Finding) : UInt32 :=
  if findings.any (·.level == .unknown) then 4 else if findings.any (·.level == .fail) then 1 else 0

def report (findings : List Finding) : String :=
  let pad (n : Nat) (s : String) := s ++ "".pushn ' ' (n - s.length)
  let count (l : Level) := (findings.filter (·.level == l)).length
  String.join (findings.map fun f => s!"{pad 8 f.level.name}{pad 33 f.check}{f.message}\n")
  ++ s!"{count .fail} failed, {count .unknown} unknown, {count .warn} warnings\n"

/-- Every `lntool … --json` answer: one object on one line. `error` is there when the command could not start,
and `command` is empty when the arguments name none. -/
def envelope (command : String) (exit : UInt32) (error : Option String) (data : List (String × Json)) : String :=
  Json.compress <| Json.mkObj <| [
    ("format", .num 1), ("tool", .str "lntool"), ("command", .str command), ("exit", .num exit.toNat),
    ("ok", .bool (exit == 0))
  ] ++ (error.toList.map fun e => ("error", .str e)) ++ data

def Finding.json (f : Finding) : Json :=
  Json.mkObj [("check", .str f.check), ("level", .str f.level.name), ("message", .str f.message)]

def doctorJson (findings : List Finding) : String :=
  envelope "doctor" (exitCode findings) none [("findings", .arr (findings.map Finding.json).toArray)]

end LN.Tool
