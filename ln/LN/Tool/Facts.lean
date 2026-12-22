module

import Lean.Data.Json.FromToJson.Basic
import Lean.Data.Json.Parser
public import LN.Tool.Doctor

/-! Collects `doctor`'s facts by asking the machine. It decides nothing: see `LN.Tool.Doctor`. -/

public section

namespace LN.Tool

open System (FilePath)
open Lean (Json)

/-- What a command printed. One that is not installed is `missing`; one that fails is `failed` of its last words. -/
def ask (cmd : String) (args : List String) (failed : String → Probe String := .broken) : IO (Probe String) := do
  let line := " ".intercalate (cmd :: args)
  try
    let out ← IO.Process.output { cmd, args := args.toArray }
    if out.exitCode == 0 then return .found out.stdout.trimAscii.copy
    let words := (out.stderr ++ out.stdout).trimAscii.copy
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

def collect (root : FilePath) (lock : Lock) (headless : Bool) : IO Facts := do
  let host := (← ask "uname" ["-s", "-m"]).bind fun s =>
    match s.splitOn " " with
    | [os, arch] => .found { os, arch }
    | _ => .broken s!"`uname -s -m` printed {repr s}"
  let mac := match host with | .found h => h.os == "Darwin" | _ => false
  return {
    host
    toolchain := ← try .found <$> (·.trimAscii.copy) <$> IO.FS.readFile (root / lock.toolchainFile)
      catch _ => pure (.missing s!"{lock.toolchainFile} cannot be read")
    leanVersion := ← ask "lean" ["--version"]
    leanGithash := ← ask "lean" ["--githash"]
    lakeVersion := ← ask "lake" ["--version"]
    elanVersion := ← ask "elan" ["--version"]
    silicon := ← collectSilicon
    apple := ← if mac && !headless then some <$> collectApple else pure none }

end LN.Tool
