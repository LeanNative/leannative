module
prelude
public import Init.Util
public import Init.Data.ByteArray.Basic
public import Init.Data.String.Basic
public import Init.Data.List.Basic

/-!
Freestanding execution probe (`scripts/check-freestanding.sh`): uses `prelude` + targeted pure
`Init.*` modules (181 transitive modules with real initializers, no `--no-init`) so it links
solely against `lean-silicon emit-mini-rt --small-nat` + `rt/mini_supp.c` + system libc with zero
`libleanrt`, `libInit`, `libStd`, `libgmp`, `libuv`, or `libc++`.

Expanding freestanding execution from this probe to full `LN.Core` + `LN.UI` is tracked in
<https://github.com/leanplusplus/lean-silicon/issues/7>.
-/

public section

namespace Tests.FreestandingProbe

/-- Non-trivial top-level boxed string constant initialized at module load. -/
def banner : String := "ln-freestanding"

/-- Non-trivial top-level boxed list constant initialized at module load. -/
def magicChars : List Char := ['O', 'K', '!']

/-- Minimal canonical LEB128 unsigned varint encoder (9-byte cap, mirroring `LN.Core.Codec`). -/
def putVarint (n : Nat) (acc : ByteArray) : ByteArray :=
  go 9 n acc
where
  go : Nat → Nat → ByteArray → ByteArray
  | 0, _, b => b
  | fuel + 1, k, b =>
    let lo : UInt8 := UInt8.ofNat (k % 128)
    let rest := k / 128
    if rest == 0 then b.push lo
    else go fuel rest (b.push (lo ||| 0x80))

/-- Minimal canonical LEB128 unsigned varint decoder. -/
def getVarint (b : ByteArray) (pos : Nat) : Option (Nat × Nat) :=
  go 9 pos 0 1
where
  go : Nat → Nat → Nat → Nat → Option (Nat × Nat)
  | 0, _, _, _ => none
  | fuel + 1, i, acc, mult =>
    if i < b.size then
      let byte := (b.get! i).toNat
      let val := acc + (byte % 128) * mult
      if byte < 128 then some (val, i + 1)
      else go fuel (i + 1) val (mult * 128)
    else none

/-- FNV-1a 64-bit hash over a `ByteArray` (built from 32-bit halves to stay within `--small-nat`). -/
def fnv1a (b : ByteArray) : UInt64 :=
  let offsetBasis : UInt64 := ((0xcbf29ce4 : UInt64) <<< 32) ||| 0x84222325
  let prime : UInt64 := ((0x00000100 : UInt64) <<< 32) ||| 0x000001b3
  go b.size 0 offsetBasis prime
where
  go : Nat → Nat → UInt64 → UInt64 → UInt64
  | 0, _, h, _ => h
  | rem + 1, i, h, prime =>
    let x := h ^^^ (b.get! i).toUInt64
    go rem (i + 1) (x * prime) prime

/-- Build a deterministic payload exercising `Init.Util`, `String`, `List`, `ByteArray`, and boxed constants. -/
def buildPayload (tag : UInt8) : ByteArray :=
  let suffix := String.ofList (magicChars.reverse.reverse)
  let s := banner ++ "-" ++ suffix
  Lean.effectThen s fun _ =>
    let _ := Lean.keepEffect tag
    let utf8 := s.toUTF8
    let header := putVarint (utf8.size * 300 + tag.toNat) (ByteArray.empty.push 0x55)
    let combined := ByteArray.copySlice utf8 0 header header.size utf8.size
    combined.push tag

/-- Runs 6 independent freestanding checks and returns bitmask `0x3F` (63) when all pass. -/
@[export ln_fs_run]
def runCheck (tag : UInt8) : UInt64 :=
  let suffix := String.ofList (magicChars.reverse.reverse)
  let s := banner ++ "-" ++ suffix
  let strOk : UInt64 := if s == "ln-freestanding-OK!" then 1 else 0
  let nums : List Nat := [1, 2, 3, 4, 5].map (· * 2)
  let listSum := nums.foldl (· + ·) 0
  let listOk : UInt64 := if nums.length == 5 && listSum == 30 then 2 else 0
  let payload := buildPayload tag
  let headOk : UInt64 := if payload.size > 2 && payload.get! 0 == 0x55 then 4 else 0
  let tailOk : UInt64 := if payload.size > 0 && payload.get! (payload.size - 1) == tag then 8 else 0
  let varOk : UInt64 :=
    match getVarint payload 1 with
    | some (v, nextPos) =>
      let want := s.toUTF8.size * 300 + tag.toNat
      if v == want && nextPos + s.toUTF8.size + 1 == payload.size then 16 else 0
    | none => 0
  let utf8Ok : UInt64 :=
    let b := s.toUTF8
    if b.size == 19 && b.get! 0 == 'l'.toNat.toUInt8 && b.get! 18 == '!'.toNat.toUInt8 then 32 else 0
  strOk + listOk + headOk + tailOk + varOk + utf8Ok

/-- Deterministic FNV-1a digest of `buildPayload tag`. -/
@[export ln_fs_digest]
def digest (tag : UInt8) : UInt64 :=
  fnv1a (buildPayload tag)

end Tests.FreestandingProbe
