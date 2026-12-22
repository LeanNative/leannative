module

public import Init.System.IO
import LN.ExitOnPanic -- first: see there
import LN.Root
import Tests

public def main (args : List String) : IO UInt32 := do
  -- the child process of the case `runner.panic-ends-the-run`
  if let ["panic-sample", dir] := args then
    return ← LN.Test.runIn dir IO.print Tests.panicSamples ["--ndjson", s!"{dir}/out.ndjson"]
  let some root ← LN.findRoot | IO.eprintln "lntest: there is no ln.lock here or in a directory above"; return 2
  LN.Test.runIn root IO.print Tests.cases args
