module

/-!
Deterministic generators: a `Gen α` is a function of a SplitMix64 state and nothing else, so a seed always
produces the same values, on every machine.
-/

public section

namespace LN.Test

/-- SplitMix64 (Steele, Lea, Flood 2014). -/
structure SplitMix where
  state : UInt64

def SplitMix.next (g : SplitMix) : UInt64 × SplitMix :=
  let s := g.state + 0x9E3779B97F4A7C15
  let z := (s ^^^ (s >>> 30)) * 0xBF58476D1CE4E5B9
  let z := (z ^^^ (z >>> 27)) * 0x94D049BB133111EB
  (z ^^^ (z >>> 31), ⟨s⟩)

abbrev Gen := StateM SplitMix

namespace Gen

def run {α : Type} (g : Gen α) (seed : UInt64) : α := (StateT.run g ⟨seed⟩).1

def u64 : Gen UInt64 := modifyGet SplitMix.next

/-- Between `lo` and `hi`, both included; `lo` when `hi < lo`. -/
def nat (lo hi : Nat) : Gen Nat := do return lo + (← u64).toNat % (hi - lo + 1)

def bool : Gen Bool := do return (← u64) >>> 63 == 1

/-- One of `first :: rest`. -/
def oneOf {α : Type} (first : α) (rest : List α) : Gen α := do
  return (first :: rest).getD (← nat 0 rest.length) first

def list {α : Type} (lo hi : Nat) (g : Gen α) : Gen (List α) := do
  let mut out := []
  for _ in [0:← nat lo hi] do out := (← g) :: out
  return out

/-- `lo` to `hi` characters of `alphabet`, which must not be empty (an empty one gives spaces). -/
def string (alphabet : String) (lo hi : Nat) : Gen String := do
  let chars := alphabet.toList.toArray
  return String.ofList (← list lo hi do return chars.getD (← nat 0 (chars.size - 1)) ' ')

end Gen

end LN.Test
