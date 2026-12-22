module

public import Init.System.IO
import LN.ExitOnPanic -- first: see there
import LN.Root
import LN.Tool.Facts

open LN LN.Tool

def usage : String :=
"usage: lake exe lntool doctor [--headless] [--require-pinned] [--json]
  doctor            hold this machine to ln.lock
  --headless        skip Xcode, its SDKs, the simulator runtime and Rosetta
  --require-pinned  a sha256 still pending in ln.lock fails instead of warning
  --json            one JSON object instead of a table
exit status: 0 nothing failed (warnings allowed), 1 a check failed, 2 wrong usage,
             4 ln.lock or a fact about the machine could not be read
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
  | [] => wrong "" "no command given"
  | other :: _ => wrong "" s!"{repr other} is not a command"
