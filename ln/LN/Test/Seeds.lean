module

public import LN.LockFile

/-! `seeds.lock`: the seed of every case when `--seed` gives none. -/

public section

namespace LN.Test

def parseSeed (s : String) : Except String UInt64 :=
  match s.toNat? with
  | some n => if n < UInt64.size && toString n == s then .ok n.toUInt64 else bad
  | none => bad
where
  bad := .error s!"{repr s} is not a seed: a decimal number below 2^64"

structure Seeds where
  default : UInt64
  /-- Cases with a seed of their own. -/
  cases : List (String × UInt64) := []
  deriving BEq, Repr

namespace Seeds

def of (s : Seeds) (id : String) : UInt64 := (s.cases.lookup id).getD s.default

def parse (text : String) : Except String Seeds := do
  let mut common := none
  let mut cases := #[]
  for e in ← LockFile.parse text do
    let seed ← (parseSeed e.value).mapError (s!"line {e.line}: " ++ ·)
    if e.key == "default" then common := some seed else cases := cases.push (e.key, seed)
  let some default := common | throw "there is no `default` line"
  return { default, cases := cases.toList }

end Seeds

end LN.Test
