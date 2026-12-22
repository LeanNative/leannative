import Simple.App

/-! LeanNative's own command-line entry points over examples/simple: selftest, view and the JSON-lines server, in
both the plain and the command form. They reach Selftest, Wire, Cli and CmdCli, which the trace in Trace.lean does not. -/

-- The CLI wants a JSON form for the host's answers. The app does not declare one.
deriving instance Lean.FromJson, Lean.ToJson for Simple.Host
open LeanNative Lean

def every : Html Nat := .screen "S" none [ .text "a" .title, .button "b" .plain (some 1), .spacer ]

def main (args : List String) : IO UInt32 := do
  let a := Simple.app.toCmdApp
  match args with
  | ["pure"] => LeanNative.Cli.main a.toApp ["selftest"]
  | ["pureserve"] => LeanNative.Cli.main a.toApp []
  | _ => do
    IO.println every.toWire.toJson.compress
    IO.println s!"{every.toWire.paths} {Selftest.sameWire every.toWire every.toWire}"
    LeanNative.CmdCli.main a args { samples := fun _ => [] }
