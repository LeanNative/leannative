module

public import Init.System.IO
import LN.ExitOnPanic -- first: see there
import LN.Root
import LN.Tool.Facts
import LN.Tool.Runtime

open LN LN.Tool

def usage : String :=
"usage: lake exe lntool doctor [--headless] [--require-pinned] [--json]
       lake exe lntool runtime make --arm64 <toolchain> --x86_64 <toolchain> --out <new directory>
       lake exe lntool runtime check <directory>
  doctor            hold this machine to ln.lock
  --headless        skip Xcode, its SDKs, the simulator runtime and Rosetta
  --require-pinned  a sha256 still pending in ln.lock fails instead of warning
  --json            one JSON object instead of a table
  runtime make      write Lean's libraries for each Apple target, from the two macOS toolchains of one release;
                    with only one of the two, the targets of that architecture, which ln.lock does not pin
  runtime check     hold such a directory to its manifest, and the manifest to ln.lock
exit status: 0 nothing failed (warnings allowed), 1 a check failed, 2 wrong usage,
             4 ln.lock, a library or a fact about the machine could not be read
"

structure DoctorArgs where
  policy : Policy := {}
  json : Bool := false

def parseDoctor : List String → DoctorArgs → Except String DoctorArgs
  | [], a => .ok a
  | "--headless" :: rest, a => parseDoctor rest { a with policy.headless := true }
  | "--require-pinned" :: rest, a => parseDoctor rest { a with policy.requirePinned := true }
  | "--json" :: rest, a => parseDoctor rest { a with json := true }
  | other :: _, _ => .error s!"unknown argument {repr other}"

def doctor (a : DoctorArgs) : IO UInt32 := do
  let unread (e : String) : IO UInt32 := do
    if a.json then IO.println (envelope "doctor" 4 (some e) []) else IO.eprintln s!"lntool: {e}"
    return 4
  let some root ← findRoot | unread "there is no ln.lock here or in a directory above"
  let text ← try IO.FS.readFile (root / "ln.lock") catch e => return ← unread (toString e)
  match Lock.parse text with
  | .error e => unread s!"ln.lock: {e}"
  | .ok lock =>
    let findings := judge a.policy lock (← collect root lock a.policy.headless)
    if a.json then IO.println (doctorJson findings) else IO.print (report findings)
    return exitCode findings

structure MakeArgs where
  arm64 : Option String := none
  x86_64 : Option String := none
  out : Option String := none

def parseMake : List String → MakeArgs → Except String MakeArgs
  | [], a =>
    if a.out.isNone then .error "runtime make needs --out"
    else if a.arm64.isNone && a.x86_64.isNone then .error "runtime make needs --arm64 or --x86_64"
    else .ok a
  | "--arm64" :: v :: rest, a => parseMake rest { a with arm64 := some v }
  | "--x86_64" :: v :: rest, a => parseMake rest { a with x86_64 := some v }
  | "--out" :: v :: rest, a => parseMake rest { a with out := some v }
  | other :: _, _ => .error s!"unknown argument, or one without its value: {repr other}"

def runtimeMake (a : MakeArgs) : IO UInt32 := do
  try
    let from_ : Archive.Arch → Option System.FilePath
      | .arm64 => a.arm64.map .mk | .x86_64 => a.x86_64.map .mk
    let sha ← Runtime.make from_ (a.out.getD "") IO.println
    if a.arm64.isSome && a.x86_64.isSome then IO.println s!"runtime.sha256 = {sha}"
    else IO.println "one architecture only: not a bundle ln.lock can pin"
    return 0
  catch e => IO.eprintln s!"lntool: {e}"; return 4

def runtimeCheck (dir : String) : IO UInt32 := do
  let some root ← findRoot | IO.eprintln "lntool: there is no ln.lock here or in a directory above"; return 4
  match Lock.parse (← IO.FS.readFile (root / "ln.lock")) with
  | .error e => IO.eprintln s!"lntool: ln.lock: {e}"; return 4
  | .ok lock =>
    let sha ← try Runtime.verify dir catch e => IO.eprintln s!"lntool: {dir}: {e}"; return 1
    if lock.runtimeSha256 == .pinned sha then IO.println s!"ok: runtime {lock.runtimeVersion}, {sha}"; return 0
    IO.eprintln s!"lntool: {dir} is {sha}, but ln.lock pins {lock.runtimeSha256.render}"
    return 1

public def main (args : List String) : IO UInt32 := do
  let wrong (command e : String) : IO UInt32 := do
    if args.contains "--json" then IO.println (envelope command 2 (some e) []) else IO.eprint s!"lntool: {e}\n{usage}"
    return 2
  match args with
  | ["--help"] | ["doctor", "--help"] => IO.print usage; return 0
  | "doctor" :: rest =>
    match parseDoctor rest {} with
    | .ok a => doctor a
    | .error e => wrong "doctor" e
  | "runtime" :: "make" :: rest =>
    match parseMake rest {} with
    | .ok a => runtimeMake a
    | .error e => wrong "runtime" e
  | ["runtime", "check", dir] => runtimeCheck dir
  | "runtime" :: _ => wrong "runtime" "runtime takes `make` or `check <directory>`"
  | [] => wrong "" "no command given"
  | other :: _ => wrong "" s!"{repr other} is not a command"
