module

public import Init.System.IO
import LN.ExitOnPanic -- first: see there
import LN.Root
import Tests
import Tests.UI

public def main (args : List String) : IO UInt32 := do
  -- the child process of the case `runner.panic-ends-the-run`
  if let ["panic-sample", dir] := args then
    return ← LN.Test.runIn dir IO.print Tests.panicSamples ["--ndjson", s!"{dir}/out.ndjson"]
  -- and those of `ui.long-lists-on-a-small-stack`
  if args == ["wide-sample"] then return ← Tests.wideSample
  if args == ["deep-sample"] then return ← Tests.deepSample
  let some root ← LN.findRoot | IO.eprintln "lntest: there is no ln.lock here or in a directory above"; return 2
  LN.Test.runIn root IO.print Tests.cases args
