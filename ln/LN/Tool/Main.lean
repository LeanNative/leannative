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

def runtimeMake (a : Runtime.MakeArgs) : IO UInt32 := do
  try
    let from_ : Archive.Arch → Option System.FilePath
      | .arm64 => a.arm64.map .mk | .x86_64 => a.x86_64.map .mk
    let sha ← Runtime.make from_ (a.out.getD "") IO.println
    if a.arm64.isSome then IO.println s!"runtime.sha256 = {sha}"
    else IO.println "one architecture only: not a bundle ln.lock can pin"
    return 0
  catch e => IO.eprintln s!"lntool: {e}"; return 4

def runtimeCheck (dir : String) : IO UInt32 := do
  try
    let some root ← findRoot | throw (IO.userError "there is no ln.lock here or in a directory above")
    let lock ← IO.ofExcept ((Lock.parse (← IO.FS.readFile (root / "ln.lock"))).mapError (s!"ln.lock: {·}"))
    match ← Runtime.check dir lock.runtimeSha256 (includeX86 := lock.darwin.sha256 != .unavailable) with
    | [] => IO.println s!"ok: runtime {lock.runtimeVersion}, {lock.runtimeSha256.render}"; return 0
    | wrong => for w in wrong do IO.eprintln s!"lntool: {dir}: {w}"
               return 1
  catch e => IO.eprintln s!"lntool: {e}"; return 4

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
    match Runtime.parseMake rest {} with
    | .ok a => runtimeMake a
    | .error e => wrong "runtime" e
  | ["runtime", "check", dir] => runtimeCheck dir
  | "runtime" :: _ => wrong "runtime" "runtime takes `make` or `check <directory>`"
  | [] => wrong "" "no command given"
  | other :: _ => wrong "" s!"{repr other} is not a command"
