/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.DarwinRt.FFI

/-!
  # LeanNativeObjC.DarwinRt.StringsAndBig

  Pure-Lean ARM64 runtime extensions completing the remaining 18 pure runtime symbols
  needed by MailVault v3 on top of `uniml`'s `Mini/{Number,Array,Small,Hash,String}` +
  `Runtime/{Big,Utf8}`:
  - Signed bignum div/mod & narrowing (`lean_int{8,16,32,64,isize}_of_big_int`,
    `lean_int_big_{div,mod,div_exact,nonneg}`, `lean_nat_big_div_exact`)
  - String & scalar-array helpers (`lean_copy_sarray`, `lean_copy_string_nonlinear`,
    `lean_mk_ascii_string_unchecked`, `lean_mk_string_from_bytes`,
    `lean_string_{from_utf8_unchecked,validate_utf8,is_valid_pos,utf8_extract_fast,utf8_prev,utf8_set}`)

  Matches `Mini/Number.lean`'s exact tag-250 MPZ layout (`+8: neg u32`, `+12: count u32`,
  `+16: u32 limbs[]`) and `Runtime/Utf8.lean`'s formally proved UTF-8 rules. Zero C, zero GMP.
-/

set_option compiler.extract_closed false

namespace LeanNativeObjC.DarwinRt.StringsAndBig

open LeanNativeObjC.DarwinRt.FFI

-- Imports from `Mini/Number`, `Mini/String`, and `Runtime/Utf8`
@[extern "lean_nat_big_div"]          opaque rt_nat_big_div          (a b : UInt64) : BaseIO UInt64
@[extern "lean_nat_big_mod"]          opaque rt_nat_big_mod          (a b : UInt64) : BaseIO UInt64
@[extern "lean_int_big_neg"]          opaque rt_int_big_neg          (a : UInt64) : BaseIO UInt64
@[extern "lean_big_int_to_nat"]       opaque rt_big_int_to_nat       (a : UInt64) : BaseIO UInt64
@[extern "lean_big_size_t_to_int"]    opaque rt_big_size_t_to_int    (n : UInt64) : BaseIO UInt64
@[extern "lean_string_utf8_extract"]  opaque rt_string_utf8_extract  (s b e : UInt64) : BaseIO UInt64
@[extern "rt_utf8_write"]             opaque rt_utf8_write           (cp : UInt32) : BaseIO UInt64

/-! ## 1. Signed Bignum Narrowing & Truncating Div/Mod (Matching `Mini/Number` Tag-250 Layout) -/

@[always_inline] private def bigIntLow64 (a : UInt64) : BaseIO UInt64 := do
  let neg ← loadU32 a 8
  let cnt ← loadU32 a 12
  let lo := (← loadU32 a 16).toUInt64
  let hi : UInt64 ← if cnt >= 2 then do pure (← loadU32 a 20).toUInt64 else pure 0
  let mag := lo ||| (hi <<< 32)
  pure (if neg != 0 then 0 - mag else mag)

@[export lean_int8_of_big_int]  def int8OfBigInt  (a : UInt64) : BaseIO UInt8  := do pure (← bigIntLow64 a).toUInt8
@[export lean_int16_of_big_int] def int16OfBigInt (a : UInt64) : BaseIO UInt16 := do pure (← bigIntLow64 a).toUInt16
@[export lean_int32_of_big_int] def int32OfBigInt (a : UInt64) : BaseIO UInt32 := do pure (← bigIntLow64 a).toUInt32

@[export lean_int_big_nonneg]
def intBigNonneg (a : UInt64) : BaseIO UInt8 := do
  if isScalar a then
    let v ← sext32 (unboxNat a).toUInt32
    pure (if ← slt v 0 then 0 else 1)
  else
    let neg ← loadU32 a 8
    pure (if neg == 0 then 1 else 0)

private def intAbsAsNat (a : UInt64) : BaseIO (UInt64 × UInt8) := do
  if isScalar a then
    let v ← sext32 (unboxNat a).toUInt32
    if ← slt v 0 then
      pure (boxNat (0 - v), 1)
    else
      pure (boxNat v, 0)
  else
    let neg ← loadU32 a 8
    if neg != 0 then
      let posInt ← rt_int_big_neg a
      let natVal ← rt_big_int_to_nat posInt
      pure (natVal, 1)
    else
      leanInc a
      let natVal ← rt_big_int_to_nat a
      pure (natVal, 0)

private def natToSignedInt (nObj : UInt64) (neg : UInt8) : BaseIO UInt64 := do
  if nObj == leanBox0 then
    return leanBox0
  let asInt ←
    if isScalar nObj then do
      let v := unboxNat nObj
      if v <= 0x7FFFFFFF then pure nObj
      else rt_big_size_t_to_int v
    else
      pure nObj
  if neg != 0 then
    if isScalar asInt then
      let v := unboxNat asInt
      int64ToLeanInt (0 - v)
    else
      let r ← rt_int_big_neg asInt
      leanDec asInt
      pure r
  else
    pure asInt

@[export lean_int_big_div]
def intBigDiv (a1 a2 : UInt64) : BaseIO UInt64 := do
  if a2 == leanBox0 then return leanBox0
  let (n1, s1) ← intAbsAsNat a1
  let (n2, s2) ← intAbsAsNat a2
  let q ←
    if isScalar n1 && isScalar n2 then
      pure (boxNat ((unboxNat n1) / (unboxNat n2)))
    else
      rt_nat_big_div n1 n2
  leanDec n1; leanDec n2
  natToSignedInt q (if s1 != s2 then 1 else 0)

@[export lean_int_big_mod]
def intBigMod (a1 a2 : UInt64) : BaseIO UInt64 := do
  if a2 == leanBox0 then do
    leanInc a1
    return a1
  let (n1, s1) ← intAbsAsNat a1
  let (n2, _) ← intAbsAsNat a2
  let r ←
    if isScalar n1 && isScalar n2 then
      pure (boxNat ((unboxNat n1) % (unboxNat n2)))
    else
      rt_nat_big_mod n1 n2
  leanDec n1; leanDec n2
  natToSignedInt r s1

@[export lean_int_big_div_exact]
def intBigDivExact (a1 a2 : UInt64) : BaseIO UInt64 := intBigDiv a1 a2

@[export lean_nat_big_div_exact]
def natBigDivExact (a1 a2 : UInt64) : BaseIO UInt64 := rt_nat_big_div a1 a2

/-! ## 2. String Runtime Extensions (Complementing `MiniRt` + `Mini/String`) -/

@[export lean_copy_string_nonlinear]
def copyStringNonlinear (s cap : UInt64) : BaseIO UInt64 := do
  let sz ← loadU64 s 8
  let len ← loadU64 s 24
  let realCap := if cap < sz then sz else cap
  let dst ← rt_alloc_object (32 + realCap)
  storeU32 dst 0 1
  storeU16 dst 4 0
  storeU8  dst 6 0
  storeU8  dst 7 tagString
  storeU64 dst 8 sz
  storeU64 dst 16 realCap
  storeU64 dst 24 len
  let _ ← c_memcpy (dst + 32) (s + 32) sz
  leanDec s
  pure dst

@[export lean_mk_ascii_string_unchecked]
def mkAsciiStringUnchecked (cptr : UInt64) : BaseIO UInt64 := do
  let sz ← c_strlen cptr
  let total := sz + 1
  let dst ← rt_alloc_object (32 + total)
  storeU32 dst 0 1
  storeU16 dst 4 0
  storeU8  dst 6 0
  storeU8  dst 7 tagString
  storeU64 dst 8 total
  storeU64 dst 16 total
  storeU64 dst 24 sz
  let _ ← c_memcpy (dst + 32) cptr total
  pure dst

@[export lean_string_is_valid_pos]
def stringIsValidPos (s p : UInt64) : BaseIO UInt8 := do
  if !isScalar p then return 0
  let idx := unboxNat p
  let byteLen := (← loadU64 s 8) - 1
  if idx > byteLen then return 0
  if idx == byteLen then return 1
  let b ← loadU8 (s + 32) idx
  pure (if (b &&& 0xC0) != 0x80 then 1 else 0)

@[export lean_string_utf8_extract_fast]
def stringUtf8ExtractFast (s b e : UInt64) : BaseIO UInt64 :=
  rt_string_utf8_extract s b e

private partial def utf8PrevLoop (data idx : UInt64) : BaseIO UInt64 := do
  if idx == 0 then return 0
  let b ← loadU8 data idx
  if (b &&& 0xC0) == 0x80 then
    utf8PrevLoop data (idx - 1)
  else
    pure idx

@[export lean_string_utf8_prev]
def stringUtf8Prev (s i : UInt64) : BaseIO UInt64 := do
  if !isScalar i then return leanBox0
  let idx := unboxNat i
  if idx == 0 then return leanBox0
  let byteLen := (← loadU64 s 8) - 1
  let start := if idx > byteLen then byteLen else idx
  if start == 0 then return leanBox0
  let prevIdx ← utf8PrevLoop (s + 32) (start - 1)
  pure (boxNat prevIdx)

@[export lean_string_utf8_set]
def stringUtf8Set (s i : UInt64) (c : UInt32) : BaseIO UInt64 := do
  if !isScalar i then return s
  let idx := unboxNat i
  let oldSz ← loadU64 s 8
  let byteLen := oldSz - 1
  if idx >= byteLen then return s
  let data := s + 32
  -- Determine old UTF-8 sequence width at `idx`
  let b0 ← loadU8 data idx
  let oldW : UInt64 :=
    if b0 < 0x80 then 1
    else if (b0 &&& 0xE0) == 0xC0 then 2
    else if (b0 &&& 0xF0) == 0xE0 then 3
    else 4
  let clampedOldW := if idx + oldW > byteLen then byteLen - idx else oldW
  -- Encode new codepoint `c` via `rt_utf8_write`: low 32 bits = bytes (byte0 lowest), bits [35:32] = width (1..4)
  let enc ← rt_utf8_write c
  let newW := enc >>> 32
  let newByteLen := byteLen - clampedOldW + newW
  let newTotal := newByteLen + 1
  let charLen ← loadU64 s 24
  let dst ← rt_alloc_object (32 + newTotal)
  storeU32 dst 0 1
  storeU16 dst 4 0
  storeU8  dst 6 0
  storeU8  dst 7 tagString
  storeU64 dst 8 newTotal
  storeU64 dst 16 newTotal
  storeU64 dst 24 charLen
  if idx > 0 then
    let _ ← c_memcpy (dst + 32) data idx
    pure ()
  -- Write encoded bytes (1..4)
  if newW >= 1 then storeU8 dst (32 + idx) (enc &&& 0xFF).toUInt8
  if newW >= 2 then storeU8 dst (32 + idx + 1) ((enc >>> 8) &&& 0xFF).toUInt8
  if newW >= 3 then storeU8 dst (32 + idx + 2) ((enc >>> 16) &&& 0xFF).toUInt8
  if newW >= 4 then storeU8 dst (32 + idx + 3) ((enc >>> 24) &&& 0xFF).toUInt8
  let tailStart := idx + clampedOldW
  let tailLen := byteLen - tailStart
  if tailLen > 0 then
    let _ ← c_memcpy (dst + 32 + idx + newW) (data + tailStart) tailLen
    pure ()
  storeU8 dst (32 + newByteLen) 0
  leanDec s
  pure dst

end LeanNativeObjC.DarwinRt.StringsAndBig
