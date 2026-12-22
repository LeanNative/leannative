/-! Every fixed-width signed integer operation and conversion, over edge values read at run time, so the calls into
the shim (one per `lean.h` inline) are exercised and compared with clang's build of the same code. -/

def vals : List Int := [0, 1, -1, 2, -2, 5, -7, 63, 100, 127, 128, -128, -129, 255, 256, 32767, -32768, 65535,
  2147483647, -2147483648, 4294967296, 9223372036854775807, -9223372036854775808, 9223372036854775808, -123456789012345678901234567890]

@[noinline] def input (k : Int) (args : List String) : Int := k + args.length

def binInt8 (a b : Int8) : String :=
  s!"{a + b} {a - b} {a * b} {a / b} {a % b} {a &&& b} {a ||| b} {a ^^^ b} {a <<< b} {a >>> b} {a == b} {decide (a < b)} {decide (a ≤ b)}"
def unInt8 (a : Int8) (n : Nat) (p : Bool) : String :=
  s!"{-a} {~~~a} {a.abs} {a.toInt} {Int8.ofNat n} {p.toInt8} | {a.toInt16} {a.toInt32} {a.toInt64} {a.toISize}"
def allInt8 (args : List String) : IO Unit := do
  for x in vals do
    let a := Int8.ofInt (input x args)
    IO.println s!"Int8 {x}: {unInt8 a (input x args).toNat (x > 3)}"
    let mut h : UInt64 := 7
    for y in vals do
      let r := binInt8 a (Int8.ofInt (input y args))
      h := mixHash h (hash r)
      if y == 5 || y == -1 || y == 0 then IO.println s!"  {y}: {r}"
    IO.println s!"  all: {h}"

def binInt16 (a b : Int16) : String :=
  s!"{a + b} {a - b} {a * b} {a / b} {a % b} {a &&& b} {a ||| b} {a ^^^ b} {a <<< b} {a >>> b} {a == b} {decide (a < b)} {decide (a ≤ b)}"
def unInt16 (a : Int16) (n : Nat) (p : Bool) : String :=
  s!"{-a} {~~~a} {a.abs} {a.toInt} {Int16.ofNat n} {p.toInt16} | {a.toInt8} {a.toInt32} {a.toInt64} {a.toISize}"
def allInt16 (args : List String) : IO Unit := do
  for x in vals do
    let a := Int16.ofInt (input x args)
    IO.println s!"Int16 {x}: {unInt16 a (input x args).toNat (x > 3)}"
    let mut h : UInt64 := 7
    for y in vals do
      let r := binInt16 a (Int16.ofInt (input y args))
      h := mixHash h (hash r)
      if y == 5 || y == -1 || y == 0 then IO.println s!"  {y}: {r}"
    IO.println s!"  all: {h}"

def binInt32 (a b : Int32) : String :=
  s!"{a + b} {a - b} {a * b} {a / b} {a % b} {a &&& b} {a ||| b} {a ^^^ b} {a <<< b} {a >>> b} {a == b} {decide (a < b)} {decide (a ≤ b)}"
def unInt32 (a : Int32) (n : Nat) (p : Bool) : String :=
  s!"{-a} {~~~a} {a.abs} {a.toInt} {Int32.ofNat n} {p.toInt32} | {a.toInt8} {a.toInt16} {a.toInt64} {a.toISize}"
def allInt32 (args : List String) : IO Unit := do
  for x in vals do
    let a := Int32.ofInt (input x args)
    IO.println s!"Int32 {x}: {unInt32 a (input x args).toNat (x > 3)}"
    let mut h : UInt64 := 7
    for y in vals do
      let r := binInt32 a (Int32.ofInt (input y args))
      h := mixHash h (hash r)
      if y == 5 || y == -1 || y == 0 then IO.println s!"  {y}: {r}"
    IO.println s!"  all: {h}"

def binInt64 (a b : Int64) : String :=
  s!"{a + b} {a - b} {a * b} {a / b} {a % b} {a &&& b} {a ||| b} {a ^^^ b} {a <<< b} {a >>> b} {a == b} {decide (a < b)} {decide (a ≤ b)}"
def unInt64 (a : Int64) (n : Nat) (p : Bool) : String :=
  s!"{-a} {~~~a} {a.abs} {a.toInt} {Int64.ofNat n} {p.toInt64} | {a.toInt8} {a.toInt16} {a.toInt32} {a.toISize}"
def allInt64 (args : List String) : IO Unit := do
  for x in vals do
    let a := Int64.ofInt (input x args)
    IO.println s!"Int64 {x}: {unInt64 a (input x args).toNat (x > 3)}"
    let mut h : UInt64 := 7
    for y in vals do
      let r := binInt64 a (Int64.ofInt (input y args))
      h := mixHash h (hash r)
      if y == 5 || y == -1 || y == 0 then IO.println s!"  {y}: {r}"
    IO.println s!"  all: {h}"

def binISize (a b : ISize) : String :=
  s!"{a + b} {a - b} {a * b} {a / b} {a % b} {a &&& b} {a ||| b} {a ^^^ b} {a <<< b} {a >>> b} {a == b} {decide (a < b)} {decide (a ≤ b)}"
def unISize (a : ISize) (n : Nat) (p : Bool) : String :=
  s!"{-a} {~~~a} {a.abs} {a.toInt} {ISize.ofNat n} {p.toISize} | {a.toInt8} {a.toInt16} {a.toInt32} {a.toInt64}"
def allISize (args : List String) : IO Unit := do
  for x in vals do
    let a := ISize.ofInt (input x args)
    IO.println s!"ISize {x}: {unISize a (input x args).toNat (x > 3)}"
    let mut h : UInt64 := 7
    for y in vals do
      let r := binISize a (ISize.ofInt (input y args))
      h := mixHash h (hash r)
      if y == 5 || y == -1 || y == 0 then IO.println s!"  {y}: {r}"
    IO.println s!"  all: {h}"

def main (args : List String) : IO UInt32 := do
  allInt8 args
  allInt16 args
  allInt32 args
  allInt64 args
  allISize args
  for x in vals do
    let n := (input x args).toNat
    IO.println s!"log2 {n.toUInt8.log2} {n.toUInt16.log2} {n.toUInt32.log2} {n.toUInt64.log2} {n.toUSize.log2} pred {n.pred} div {(n * 12) / 4}"
  return 0
