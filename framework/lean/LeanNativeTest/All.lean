/-! # Lake `testDriver` for `framework/lean`: builds and runs every Lean test suite (none needs a simulator). -/

def suites : List String :=
  [ "background-run-test"
  , "clients-test"
  , "effect-scope-test"
  , "manifest-test"
  , "regex-test"
  , "html-test"
  , "native-runtime-test"
  , "host-runtime-test"
  , "english-journey-test" ]

def main : IO UInt32 := do
  let binDir := (← IO.appPath).parent.getD (System.FilePath.mk ".lake/build/bin")
  let build ← IO.Process.spawn ({ cmd := "lake", args := #["build"] ++ suites.toArray } : IO.Process.SpawnArgs)
  let bCode ← build.wait
  if bCode != 0 then return bCode
  for s in suites do
    let child ← IO.Process.spawn { cmd := (binDir / s).toString }
    let code ← child.wait
    if code != 0 then
      IO.eprintln s!"leannative-test: {s} failed (exit {code})"
      return code
  return 0
