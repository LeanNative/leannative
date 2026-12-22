module

import Lean.Data.Json.FromToJson.Basic
import Lean.Data.Json.Parser
public import LN.Tool.Doctor

/-! Collects `doctor`'s facts by asking the machine. It decides nothing: see `LN.Tool.Doctor`. -/

public section

namespace LN.Tool

open System (FilePath)
open Lean (Json)

/-- The one line that says why a command failed: its first `error:` line (elan prints notices around it), or else
its last line. -/
def lastWords (stderr stdout : String) : String :=
  let lines := ((stdout ++ "\n" ++ stderr).splitOn "\n").map (·.trimAscii.copy) |>.filter (!·.isEmpty)
  (lines.find? (·.startsWith "error:")).getD (lines.getLastD "")

/-- What a command printed. One that is not installed is `missing`; one that fails is `failed` of its last words. -/
def ask (cmd : String) (args : List String) (failed : String → Probe String := .broken)
    (cwd : Option FilePath := none) : IO (Probe String) := do
  let line := " ".intercalate (cmd :: args)
  try
    let out ← IO.Process.output { cmd, args := args.toArray, cwd }
    if out.exitCode == 0 then return .found out.stdout.trimAscii.copy
    let words := lastWords out.stderr out.stdout
    return failed s!"`{line}` exited {out.exitCode}{if words.isEmpty then "" else ": " ++ words}"
  catch
    | .noFileOrDirectory .. => return .missing s!"{cmd} is not on PATH"
    | e => return .broken s!"`{line}`: {e}"

/-- The usable iOS runtimes in the output of `simctl list runtimes -j`. -/
def iosRuntimes (json : String) : Except String (List String) := do
  let runtimes ← (← (← Json.parse json).getObjVal? "runtimes").getArr?
  let mut names := []
  for r in runtimes do
    let ios := (r.getObjValAs? String "platform").toOption == some "iOS"
    if ios && (r.getObjValAs? Bool "isAvailable").toOption == some true then
      names := names ++ [← r.getObjValAs? String "name"]
  return names

def Probe.map {α β : Type} (f : α → β) : Probe α → Probe β
  | .found a => .found (f a) | .missing why => .missing why | .broken why => .broken why

def Probe.bind {α β : Type} (p : Probe α) (f : α → Probe β) : Probe β :=
  match p with | .found a => f a | .missing why => .missing why | .broken why => .broken why

def collectApple : IO AppleFacts := do
  let sdk (name : String) : IO (String × Probe String) := do
    return (name, ← ask "xcrun" ["--sdk", name, "--show-sdk-version"] .missing)
  let runtimes ← ask "xcrun" ["simctl", "list", "runtimes", "-j"] .missing
  return {
    rosetta := (← ask "arch" ["-x86_64", "/usr/bin/true"] .missing).map fun _ => ()
    xcode := (← ask "xcodebuild" ["-version"] .missing).map (·.replace "\n" ", ")
    sdks := [← sdk "macosx", ← sdk "iphonesimulator", ← sdk "iphoneos"]
    iosRuntimes := runtimes.bind fun text =>
      match iosRuntimes text with
      | .ok names => .found names
      | .error e => .broken s!"`xcrun simctl list runtimes -j`: {e}" }

def collectSilicon : IO (Option Silicon) := do
  let some path ← IO.getEnv "LEAN_SILICON" | return none
  if path.isEmpty then return none
  if !(← FilePath.pathExists path) then
    return some { path, sha256 := .missing s!"LEAN_SILICON names {path}, which does not exist" }
  let sum ← ask "shasum" ["-a", "256", path]
  return some { path, sha256 := sum.map fun s => (s.splitOn " ").headD "" }

def collectBincheck (root : FilePath) : IO (Probe String) := do
  match ← ask "lean" ["--print-prefix"] (cwd := some root) with
  | .found pfx =>
    let bin := (FilePath.mk pfx) / "bin" / "lean-bincheck"
    if !(← bin.pathExists) then
      return .missing s!"lean-bincheck is not installed in {pfx}/bin (included in leanplusplus/lean4)"
    match ← ask "test" ["-x", bin.toString] .missing with
    | .found _ => return .found bin.toString
    | .missing _ => return .missing s!"{bin} is not executable"
    | .broken why => return .broken why
  | .missing why => return .missing why
  | .broken why => return .broken why

def collect (root : FilePath) (lock : Lock) (headless : Bool) : IO Facts := do
  let host := (← ask "uname" ["-s", "-m"]).bind fun s =>
    match s.splitOn " " with
    | [os, arch] => .found { os, arch }
    | _ => .broken s!"`uname -s -m` printed {repr s}"
  let mac := match host with | .found h => h.os == "Darwin" | _ => false
  -- elan chooses the toolchain by the directory, so ask in the one that holds the toolchain file
  let inTree (cmd arg : String) := ask cmd [arg] (cwd := some root)
  return {
    host
    toolchain := ← try .found <$> (·.trimAscii.copy) <$> IO.FS.readFile (root / lock.toolchainFile)
      catch _ => pure (.missing s!"{lock.toolchainFile} cannot be read")
    leanVersion := ← inTree "lean" "--version"
    leanGithash := ← inTree "lean" "--githash"
    lakeVersion := ← inTree "lake" "--version"
    elanVersion := ← ask "elan" ["--version"]
    silicon := ← collectSilicon
    bincheck := ← collectBincheck root
    apple := ← if mac && !headless then some <$> collectApple else pure none }

end LN.Tool
