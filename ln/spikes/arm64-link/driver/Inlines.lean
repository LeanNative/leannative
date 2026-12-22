/-! Calls the lean.h inlines of the Init and Std survey that Ints.lean does not, from code lean-silicon compiled, and
`lean_is_exclusive_obj`, which that survey missed because Init.Util does not compile. Prints no addresses. -/

@[noinline] unsafe def exclU (a : Array Nat) : Bool := isExclusiveUnsafe a
@[implemented_by exclU] opaque excl (a : Array Nat) : Bool
@[noinline] unsafe def sameU (a b : Array Nat) : Bool := ptrAddrUnsafe a == ptrAddrUnsafe b
@[implemented_by sameU] opaque same (a b : Array Nat) : Bool
@[noinline] unsafe def scalarU (n : Nat) : Bool := isScalarObj n
@[implemented_by scalarU] opaque scalar (n : Nat) : Bool
@[noinline] def fl (a b : Float) : List Float := [max a b, min a b, a.maximumNumber b, a.minimumNumber b]
@[noinline] def fl32 (a b : Float32) : List Float32 := [max a b, min a b, a.maximumNumber b, a.minimumNumber b]
@[noinline] def atEnd (s : String) (p : String.Pos.Raw) : Bool := p.atEnd s
@[noinline] def dv (a b : Nat) (h : b ∣ a) : Nat := Nat.divExact a b h
@[noinline] def dvi (a b : Int) (h : b ∣ a) : Int := Int.divExact a b h
@[noinline] def nsi (n : Nat) : Int := Int.negSucc n
@[noinline] def lt (a b : ByteArray) : Bool := @decide (a < b) (ByteArray.decidableLT a b)
@[noinline] def mix (a b : UInt32) : UInt32 := mixHash32 a b
@[noinline] def mulMod (a b m : UInt64) : UInt64 := UInt64.mulMod a b m
@[noinline] def hold (a : Array Nat) : BaseIO Unit := Runtime.hold a

def main (args : List String) : IO Unit := do
  let k := args.length
  let nan := 0.0 / Float.ofNat k
  for (a, b) in [(1.5, 2.5), (-0.0, 0.0), (nan, 1.0), (1.0, nan), (nan, nan), (Float.ofNat k, -3.0)] do
    IO.println s!"{fl a b} {(fl a b).map (·.toBits)} {(fl32 a.toFloat32 b.toFloat32).map (·.toBits)}"
  let arr := Array.range (k + 3)
  IO.println s!"{excl arr} {same arr arr} {same arr (Array.range (k + 4))} {scalar k} {scalar (2 ^ 63 + k)}"
  IO.println s!"{atEnd "héllo" ⟨k⟩} {atEnd "héllo" ⟨k + 6⟩} {atEnd "héllo" ⟨2 ^ 70 + k⟩}"
  IO.println s!"{dv ((k + 1) * 2 ^ 80) (2 ^ 80) (Nat.dvd_mul_left _ _)} {dvi ((k + 1 : Int) * 2 ^ 80) (2 ^ 80) (Int.dvd_mul_left _ _)}"
  IO.println s!"{nsi k} {nsi (2 ^ 64 + k)} {nsi (2 ^ 31 - 1 + k)}"
  let bytes (s : String) := s.toUTF8
  IO.println s!"{lt (bytes "ab") (bytes "b")} {lt (bytes "b") (bytes "ab")} {lt (bytes "a") (bytes "ab")} {lt (bytes "") (bytes "")}"
  IO.println s!"{mix 1 2} {mix 4294967295 k.toUInt32} {mulMod 18446744073709551557 18446744073709551533 1000000007} {mulMod 3 5 0}"
  hold arr
  IO.println s!"{Lean.version.getIsRelease ()} [{Lean.version.getSpecialDesc ()}] {System.Platform.getTarget ()} {Lean.Internal.isStage0 ()}"
