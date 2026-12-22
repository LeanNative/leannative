module

public import Init.System.IO
import LN.Root
import Tests

public def main (args : List String) : IO UInt32 := do
  let some root ← LN.findRoot | IO.eprintln "lntest: there is no ln.lock here or in a directory above"; return 2
  LN.Test.runIn root IO.print Tests.cases args
