module

/-!
The line format of `ln.lock` and `seeds.lock`: one `key = value` a line, with exactly one space on each side of
the `=`. A line that is empty or starts with `#` is a comment. Everything else is refused with its line number:
no quoting, no sections, no comment after a value, no key twice.
-/

public section

namespace LN.LockFile

/-- One `key = value` line. -/
structure Entry where
  /-- Counted from 1. -/
  line : Nat
  key : String
  value : String
  deriving BEq, Repr

def keyChar (c : Char) : Bool := c.isAlphanum || c == '.' || c == '-' || c == '_'

def validKey (s : String) : Bool := !s.isEmpty && s.all keyChar

/-- A value is printable ASCII without a space, so a stray word, tab or carriage return never becomes part of it. -/
def validValue (s : String) : Bool := !s.isEmpty && s.all fun c => '!' ≤ c && c ≤ '~'

def parseLine (line : Nat) (text : String) : Except String Entry :=
  match text.splitOn " = " with
  | [key, value] =>
    if !validKey key then .error s!"line {line}: {repr key} is not a key"
    else if !validValue value then .error s!"line {line}: {repr value} is not a value"
    else .ok { line, key, value }
  | _ => .error s!"line {line}: expected `key = value`, got {repr text}"

/-- The entries in file order. -/
def parse (text : String) : Except String (List Entry) := do
  let mut entries : Array Entry := #[]
  let mut line := 0
  for raw in text.splitOn "\n" do
    line := line + 1
    if raw.isEmpty || raw.startsWith "#" then continue
    let e ← parseLine line raw
    if let some first := entries.find? (·.key == e.key) then
      throw s!"line {line}: {e.key} was already given on line {first.line}"
    entries := entries.push e
  return entries.toList

def render (entries : List (String × String)) : String :=
  String.join (entries.map fun (k, v) => s!"{k} = {v}\n")

end LN.LockFile
