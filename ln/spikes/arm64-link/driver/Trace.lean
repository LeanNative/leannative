import Simple.App

/-! Drives LeanNative's examples/simple exactly as its iOS shell does, through the functions
`LeanNative.Native` exports (start, event, system, drain, cap_result), and prints every reply. -/

open LeanNative LeanNative.Native Lean

/-- Every object of a reply, in key order. -/
partial def nodes (j : Json) : Array Json :=
  match j with
  | .obj kvs => #[j] ++ kvs.toList.toArray.flatMap fun (_, v) => nodes v
  | .arr xs => xs.flatMap nodes
  | _ => #[]

def request (seq : Nat) (path : Array Nat) (event : Json) : String :=
  (Json.mkObj [("seq", toJson seq), ("path", toJson path), ("event", event)]).compress

/-- Arithmetic, strings and arrays beyond the app's own: bignums, floats, UTF-8, sorting, hashing. -/
def kernel : List String :=
  let fact := (List.range 30).foldl (fun a i => a * (i + 1)) 1
  let words := #["delta", "alpha", "échelle", "charlie", "βeta", "bravo"]
  let sorted := words.qsort (· < ·)
  let fib := (Id.run do
    let mut a := 0
    let mut b := 1
    for _ in [0:200] do (a, b) := (b, a + b)
    return a : Nat)
  let sum := (Array.range 1000).foldl (fun (s : UInt64) i => s * 31 + i.toUInt64) 7
  [ s!"30! = {fact}", s!"30! mod 1000003 = {fact % 1000003}, gcd = {Nat.gcd fact (2^40 * 7^3)}"
  , s!"fib 200 = {fib}", s!"sorted = {sorted}", s!"poly = {sum}"
  , s!"int = {(-(fact : Int)) / 12345678901}, {(-17 : Int) % 5}, {(-17 : Int).tdiv 5}"
  , s!"float = {Float.sqrt 2.0}, {(2.5 : Float).floor}, {(1.0 : Float) / 3.0}, {(-3.7 : Float).toInt64}"
  , s!"i8 = {(-128 : Int8) - 1}, {(100 : Int8) + 100}, u16 = {(65535 : UInt16) + 2}, shr = {(-64 : Int32) >>> 3}"
  , s!"upper = {"straße café".toUpper}, len = {"straße café".length}, bytes = {"straße café".utf8ByteSize}"
  , s!"hash = {hash "leannative"}, {mixHash 1 2}" ]

/-- `trace [n]`: `n` messages in the loop near the end (300). -/
def main (args : List String) : IO UInt32 := do
  let n := (args.head?.bind (·.toNat?)).getD 300
  for l in kernel do IO.println l
  let mut seq := 0
  let say (label reply : String) : IO Nat := do
    IO.println s!"{label} -> {reply}"
    let j ← IO.ofExcept (Json.parse reply)
    IO.println s!"  nodes: {(nodes j).size}"
    return (j.getObjValAs? Nat "seq").toOption.getD 0
  seq ← say "start" (← exportStart ())
  let click := Json.mkObj [("k", "click")]
  let input (s : String) := Json.mkObj [("k", "input"), ("value", Json.str s)]
  let plus := #[0, 0, 1, 2]
  let steps : Array (String × Array Nat × Json) :=
    #[ ("+1", plus, click), ("+1", plus, click), ("-1", #[0, 0, 1, 0], click), ("-1", #[0, 0, 1, 0], click)
     , ("-1", #[0, 0, 1, 0], click)
     , ("name", #[0, 1, 0], input "Zoë \"Z\" 🦎"), ("add disabled", #[0, 2, 1, 0], click)
     , ("draft", #[0, 2, 0], input "  buy milk  "), ("add", #[0, 2, 1, 0], click)
     , ("draft", #[0, 2, 0], input "Übung"), ("add", #[0, 2, 1, 0], click)
     , ("open", #[0, 3, 0], click), ("bad path", #[9, 9], click) ]
  for (label, path, e) in steps do
    seq ← say label (← exportEvent (request seq path e))
  exportCapResult "{\"id\":0,\"result\":{\"ok\":true}}"
  exportWait ()
  seq ← say "drain" (← exportDrain ())
  seq ← say "clear" (← exportEvent (request seq #[0, 2, 1, 2] click))
  discard <| say "stale" (← exportEvent (request (seq + 7) plus click))
  discard <| say "bad json" (← exportEvent "{nope")
  discard <| say "system" (← exportSystem "{\"scene\":\"active\"}")
  -- many more messages: reference counts and allocation under a real loop
  for i in [0:n] do
    let r ← exportEvent (request seq (if i % 3 == 0 then #[0, 0, 1, 0] else plus) click)
    let j ← IO.ofExcept (Json.parse r)
    seq := (j.getObjValAs? Nat "seq").toOption.getD 0
  discard <| say "after the loop" (← exportDrain ())
  -- a task on Lean's thread pool, and an exception caught
  let t ← IO.asTask (do return (List.range 1000).foldl (· + ·) 0)
  IO.println s!"task: {(← IO.ofExcept (← IO.wait t))}"
  try throw (IO.userError "expected") catch e => IO.println s!"caught: {e}"
  return 0
