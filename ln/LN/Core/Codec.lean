module
prelude
public import Init.Prelude
public import Init.Core
public import Init.Data.ByteArray.Basic
public import Init.Data.ByteSpan
public import Init.Data.String.Basic
public import Init.Data.List.Basic
public import Init.Data.UInt.Basic
import Init.Data.UInt.Lemmas
import Init.Data.UInt.Bitwise
public import Init.Data.Int.Basic
meta import Init

/-!
Values as bytes. `put` appends a value to a buffer, `get` reads one at a place. Every codec carries three laws:

- `grow`: `put` only appends.
- `law`: whatever starts with what `put` left, `get` reads the value back and stops where `put` stopped.
- `canon`: what `get` read is what `put` would have written. So a value has one form and any other is refused, a
  number padded with a zero byte for one.

Varints are capped at `maxVarintBytes` (9 bytes, 63 bits) so untrusted bytes cannot force big-`Nat` allocation before
length or range checks refuse them. A list's count is refused at once when fewer bytes than that are left, so memory
is bounded by the message.
-/

public section

namespace LN

/-- `s` starts with `b`. -/
@[expose] def Starts (b s : ByteArray) : Prop := ∃ c, s = b ++ c

namespace Starts

theorem refl (b : ByteArray) : Starts b b := ⟨.empty, by simp⟩
theorem trans {a b c : ByteArray} : Starts a b → Starts b c → Starts a c
  | ⟨x, hx⟩, ⟨y, hy⟩ => ⟨x ++ y, by rw [hy, hx, ByteArray.append_assoc]⟩
theorem append (b c : ByteArray) : Starts b (b ++ c) := ⟨c, rfl⟩
theorem push (b : ByteArray) (x : UInt8) : Starts b (b.push x) := ⟨[x].toByteArray, by simp⟩

theorem size_le {a b : ByteArray} : Starts a b → a.size ≤ b.size := by
  rintro ⟨c, rfl⟩; simp [ByteArray.size_append]

theorem extract {b s : ByteArray} : Starts b s → s.extract 0 b.size = b := by
  rintro ⟨c, rfl⟩; exact ByteArray.extract_append_eq_left rfl

end Starts

/-- One byte of 64-bit FNV-1a (`prime = 0x100000001b3`). -/
@[expose, inline] def fnvByte (h : UInt64) (x : UInt8) : UInt64 :=
  (h ^^^ x.toUInt64) * 0x100000001b3

/-- Logical specification of FNV-1a over all bytes of `b`. -/
@[expose] def fnvBytes (b : ByteArray) (h : UInt64) : UInt64 :=
  b.data.toList.foldl fnvByte h

theorem fnvBytes_empty (h : UInt64) : fnvBytes .empty h = h := rfl

theorem fnvBytes_emptyWithCapacity (c : Nat) (h : UInt64) :
    fnvBytes (.emptyWithCapacity c) h = h := by
  change (Array.emptyWithCapacity c).toList.foldl fnvByte h = h
  rfl

theorem fnvBytes_push (b : ByteArray) (x : UInt8) (h : UInt64) :
    fnvBytes (b.push x) h = fnvByte (fnvBytes b h) x := by
  cases b
  simp [fnvBytes, ByteArray.push, List.foldl_append]

theorem fnvBytes_append (a b : ByteArray) (h : UInt64) :
    fnvBytes (a ++ b) h = fnvBytes b (fnvBytes a h) := by
  simp [fnvBytes, ByteArray.data_append, List.foldl_append]

class Codec (α : Type) where
  put : α → ByteArray → ByteArray
  get : ByteArray → Nat → Option (α × Nat)
  fits : α → Prop := fun _ => True
  grow : ∀ a b, Starts b (put a b)
  law : ∀ a b s, fits a → Starts (put a b) s → get s b.size = some (a, (put a b).size)
  canon : ∀ s i a j, i ≤ s.size → get s i = some (a, j) →
    fits a ∧ i ≤ j ∧ j ≤ s.size ∧ put a (s.extract 0 i) = s.extract 0 j
  fnv : α → UInt64 → UInt64
  fnv_law : ∀ a b h, fnvBytes (put a b) h = fnv a (fnvBytes b h)

/-- A codec that writes at least one byte for every value: what a list's elements need, for its count to be held to
the bytes that are left. -/
class Codec.Solid (α : Type) [Codec α] : Prop where
  pos : ∀ (a : α) b, b.size < (Codec.put a b).size

namespace Codec

variable {α β : Type}

theorem Solid.lt [c : Codec α] [Solid α] {s : ByteArray} {i j : Nat} {a : α} (hi : i ≤ s.size)
    (h : c.get s i = some (a, j)) : i < j := by
  obtain ⟨_, _, hj, e⟩ := c.canon s i a j hi h
  have := Solid.pos a (s.extract 0 i)
  rw [e] at this; simp only [ByteArray.size_extract] at this; omega

/-! ## Bytes, and codecs made from others -/

instance byte : Codec UInt8 where
  put x b := b.push x
  get s i := if h : i < s.size then some (s[i], i + 1) else none
  grow x b := .push b x
  law x b s _ := by
    rintro ⟨c, rfl⟩
    have h : b.size < (b.push x ++ c).size := by simp [ByteArray.size_append]; omega
    rw [dite_eq_left h, ByteArray.getElem_append_left (by simp)]
    simp only [ByteArray.size_push, Option.some.injEq, Prod.mk.injEq, and_true]
    have : (b.push x)[b.size]'(by simp) = x := by
      cases b; simp only [ByteArray.getElem_eq_getElem_data, ByteArray.push, ByteArray.size]
      exact Array.getElem_push_eq
    exact this
  canon s i a j hi h := by
    split at h
    · next hlt =>
      simp only [Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      refine ⟨trivial, by omega, by omega, ByteArray.ext ?_⟩
      simp only [ByteArray.data_push, ByteArray.data_extract, ByteArray.getElem_eq_getElem_data]
      exact Array.push_extract_getElem hlt
    · cases h
  fnv x h := fnvByte h x
  fnv_law x b h := fnvBytes_push b x h

instance : Solid UInt8 := ⟨fun a b => by change _ < (b.push a).size; simp⟩

theorem get_byte (s : ByteArray) (i : Nat) :
    (get s i : Option (UInt8 × Nat)) = if h : i < s.size then some (s[i], i + 1) else none := rfl

/-- A codec for `α` through one for `β`. `of` may refuse: a value of `β` that is no `α`, or that `to` never gives. -/
@[expose, reducible] def via (c : Codec β) (to : α → β) (of : β → Option α) (h : ∀ a, of (to a) = some a)
    (h' : ∀ b a, of b = some a → to a = b) : Codec α where
  put a := c.put (to a)
  get s i := match c.get s i with
    | some (b, j) => match of b with
      | some a => some (a, j)
      | none => none
    | none => none
  fits a := c.fits (to a)
  grow a := c.grow (to a)
  law a b s hf hs := by simp [c.law (to a) b s hf hs, h]
  canon s i a j hi hg := by
    split at hg
    · next b k hb =>
      split at hg
      · next a' ha =>
        simp only [Option.some.injEq, Prod.mk.injEq] at hg
        obtain ⟨rfl, rfl⟩ := hg
        obtain ⟨hfb, h1, h2, h3⟩ := c.canon s i b _ hi hb
        rw [← h' _ _ ha] at hfb h3
        exact ⟨hfb, h1, h2, h3⟩
      · cases hg
    · cases hg
  fnv a h := c.fnv (to a) h
  fnv_law a b h := c.fnv_law (to a) b h

/-- For a codec made with `via`, `iso` or `enum`: `Solid.via _ fun _ _ => rfl`. -/
theorem Solid.via {c : Codec β} {d : Codec α} [hs : Solid β] (to : α → β) (h : ∀ a b, d.put a b = c.put (to a) b) :
    Solid α := ⟨fun a b => h a b ▸ hs.pos (to a) b⟩

/-- `via` a type with the same values. -/
@[expose, reducible] def iso (c : Codec β) (to : α → β) (of : β → α) (h : ∀ a, of (to a) = a)
    (h' : ∀ b, to (of b) = b) : Codec α :=
  via c to (some ∘ of) (fun a => by simp [h]) (by intro b a e; cases e; exact h' b)

/-- `iso`, with the other type's codec found. -/
@[expose, reducible] def of [c : Codec β] (to : α → β) (of : β → α) (h : ∀ a, of (to a) = a)
    (h' : ∀ b, to (of b) = b) : Codec α := iso c to of h h'

instance unit : Codec Unit where
  put _ b := b
  get _ i := some ((), i)
  grow _ := .refl
  law _ _ _ _ _ := rfl
  canon s i a j hi h := by cases h; exact ⟨trivial, Nat.le_refl _, hi, rfl⟩
  fnv _ h := h
  fnv_law _ _ _ := rfl

instance empty : Codec Empty where
  put x := nomatch x
  get _ _ := none
  grow x := nomatch x
  law x := nomatch x
  canon _ _ x := nomatch x
  fnv x := nomatch x
  fnv_law x := nomatch x

instance bool : Codec Bool :=
  via byte (fun b => if b then 1 else 0) (fun x => if x = 0 then some false else if x = 1 then some true else none)
    (by intro a; cases a <;> decide)
    (by intro b a h; split at h
        · cases h; simp_all
        · split at h <;> cases h; simp_all)

instance : Solid Bool := Solid.via (fun b => if b then (1 : UInt8) else 0) fun _ _ => rfl

/-- A pair whose second part's type depends on the first. -/
instance sigma {β : α → Type} [c : Codec α] [d : ∀ a, Codec (β a)] : Codec (Sigma β) where
  put x b := (d x.1).put x.2 (c.put x.1 b)
  get s i := match c.get s i with
    | some (a, j) => match (d a).get s j with
      | some (b, k) => some (⟨a, b⟩, k)
      | none => none
    | none => none
  fits x := c.fits x.1 ∧ (d x.1).fits x.2
  grow x b := (c.grow x.1 b).trans ((d x.1).grow x.2 _)
  law x b s hf hs := by
    simp only [c.law x.1 b s hf.1 (((d x.1).grow x.2 _).trans hs), (d x.1).law x.2 _ s hf.2 hs]
  canon s i a j hi h := by
    split at h
    · next a' k ha =>
      split at h
      · next b k' hb =>
        simp only [Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        obtain ⟨hfa, h1, h2, h3⟩ := c.canon s i a' k hi ha
        obtain ⟨hfb, h4, h5, h6⟩ := (d a').canon s k b _ h2 hb
        exact ⟨⟨hfa, hfb⟩, Nat.le_trans h1 h4, h5, by rw [h3, h6]⟩
      · cases h
    · cases h
  fnv x h := (d x.1).fnv x.2 (c.fnv x.1 h)
  fnv_law x b h := by
    change fnvBytes ((d x.1).put x.2 (c.put x.1 b)) h = _
    rw [(d x.1).fnv_law, c.fnv_law]

instance {β : α → Type} [Codec α] [d : ∀ a, Codec (β a)] [h : Solid α] : Solid (Sigma β) :=
  ⟨fun a b => Nat.lt_of_lt_of_le (h.pos a.1 b) ((d a.1).grow a.2 _).size_le⟩

instance prod [c : Codec α] [d : Codec β] : Codec (α × β) :=
  iso (sigma (β := fun _ : α => β)) (fun x => ⟨x.1, x.2⟩) (fun x => (x.1, x.2)) (fun _ => rfl) (fun _ => rfl)

theorem get_via (c : Codec β) (to : α → β) (of : β → Option α) (h : ∀ a, of (to a) = some a)
    (h' : ∀ b a, of b = some a → to a = b) (s : ByteArray) (i : Nat) :
    (via c to of h h').get s i = match c.get s i with
      | some (b, j) => match of b with
        | some a => some (a, j)
        | none => none
      | none => none := rfl

theorem get_sigma {β : α → Type} [c : Codec α] [d : ∀ a, Codec (β a)] (s : ByteArray) (i : Nat) :
    (get s i : Option (Sigma β × Nat)) = match (get s i : Option (α × Nat)) with
      | some (a, j) => match (get s j : Option (β a × Nat)) with
        | some (b, k) => some (⟨a, b⟩, k)
        | none => none
      | none => none := rfl

theorem get_prod [c : Codec α] [d : Codec β] (s : ByteArray) (i : Nat) :
    (get s i : Option ((α × β) × Nat)) = match (get s i : Option (α × Nat)) with
      | some (a, j) => match (get s j : Option (β × Nat)) with
        | some (b, k) => some ((a, b), k)
        | none => none
      | none => none := by
  show prod.get s i = _
  unfold prod iso
  rw [get_via, get_sigma]
  cases (get s i : Option (α × Nat)) with
  | none => rfl
  | some aj =>
    rcases aj with ⟨a, j⟩
    dsimp only
    cases (get s j : Option (β × Nat)) with
    | none => rfl
    | some bk => rcases bk with ⟨b, k⟩; rfl

instance [Codec α] [d : Codec β] [h : Solid α] : Solid (α × β) :=
  ⟨fun a b => Nat.lt_of_lt_of_le (h.pos a.1 b) (d.grow a.2 _).size_le⟩
instance [c : Codec α] [Codec β] [h : Solid β] : Solid (α × β) :=
  ⟨fun a b => Nat.lt_of_le_of_lt (c.grow a.1 b).size_le (h.pos a.2 _)⟩

/-! ## Numbers: seven bits a byte, the low ones first, the high bit set when more follow -/

/-- Maximum bytes `Codec.nat.get` reads for one LEB128 varint (9 bytes = 63 bits). -/
@[expose] def maxVarintBytes : Nat := 9

/-- Exclusive upper bound for varints accepted by `Codec.nat.get` (`2 ^ 63`). -/
@[expose] def maxVarint : Nat := 2 ^ (7 * maxVarintBytes)

@[expose] def putNat (n : Nat) (b : ByteArray) : ByteArray :=
  if n < 128 then b.push n.toUInt8 else putNat (n / 128) (b.push (n % 128 + 128).toUInt8)
termination_by n

/-- `fuel` bounds the bytes a number may take. A last byte of zero is refused: the number is shorter without it. -/
@[expose] def getNat (s : ByteArray) : (fuel i : Nat) → Option (Nat × Nat)
  | 0, _ => none
  | fuel + 1, i => if h : i < s.size then
      if s[i].toNat < 128 then some (s[i].toNat, i + 1) else match getNat s fuel (i + 1) with
        | some (0, _) => none
        | some (n + 1, k) => some ((n + 1) * 128 + (s[i].toNat - 128), k)
        | none => none
    else none

/-- `getNat` in a constant stack. `unit` is what the next byte counts for. -/
def getNatFast (s : ByteArray) (fuel i : Nat) : Option (Nat × Nat) := go fuel i 1 0
where
  go : (fuel i unit sum : Nat) → Option (Nat × Nat)
    | 0, _, _, _ => none
    | fuel + 1, i, unit, sum => if h : i < s.size then
        let x := s[i].toNat
        if x < 128 then if x = 0 ∧ unit ≠ 1 then none else some (sum + x * unit, i + 1)
        else if fuel = 0 then none
        else go fuel (i + 1) (unit * 128) (sum + (x - 128) * unit)
      else none

private theorem getNatFast_go (s : ByteArray) : ∀ fuel i unit sum, 0 < unit → getNatFast.go s fuel i unit sum =
    match getNat s fuel i with
    | some (n, k) => if n = 0 ∧ unit ≠ 1 then none else some (sum + n * unit, k)
    | none => none
  | 0, _, _, _, _ => rfl
  | fuel + 1, i, unit, sum, hu => by
    unfold getNatFast.go getNat
    split
    · simp only []
      split
      · rfl
      · cases fuel with
        | zero => simp [getNat]
        | succ fuel' =>
          simp only [Nat.add_one_ne_zero, ite_false]
          rw [getNatFast_go s (fuel' + 1) _ _ _ (by omega)]
          have h1 : unit * 128 ≠ 1 := by omega
          rcases getNat s (fuel' + 1) (i + 1) with _ | ⟨_ | n, k⟩
          · rfl
          · simp [h1]
          · simp only [Nat.add_one_ne_zero, false_and, ite_false]
            have h2 : ¬ ((n + 1) * 128 + (s[i].toNat - 128) = 0 ∧ unit ≠ 1) := by omega
            rw [ite_eq_right h2]
            simp only [Option.some.injEq, Prod.mk.injEq, and_true]
            rw [Nat.add_mul ((n + 1) * 128), Nat.mul_assoc (n + 1), Nat.mul_comm 128 unit]; omega
    · rfl

theorem getNat_eq_fast : @getNat = @getNatFast := by
  funext s fuel i
  rw [getNatFast, getNatFast_go s fuel i 1 0 (by omega)]
  rcases getNat s fuel i with _ | ⟨n, k⟩ <;> simp

/-! ### Zero-copy `ByteSpan` / `USize` + `UInt64` fast-path byte, varint & slice readers -/

/-- Zero-copy byte reader over a borrowed `ByteArray` + `ByteSpan`.
Unboxes under `compiler.unboxScalars` (`_lean_ur_u8_u8_us_us`, `0` heap allocations). -/
@[expose, inline] def readByteSpan? (b : @& ByteArray) (sp : @& ByteSpan) : Option (UInt8 × ByteSpan) :=
  ByteSpan.readU8? b sp

private theorem usize_sub_one_toNat_lt {x : USize} (hx : x ≠ 0) :
    (x - 1).toNat < x.toNat := by
  have h1 : ((1 : USize)).toNat = 1 := by simp
  have h0 : x.toNat ≠ 0 := fun h => hx (USize.toNat_inj.mp (by simpa using h))
  have hpos : (1 : USize) ≤ x := by
    rw [USize.le_iff_toNat_le, h1]
    omega
  rw [USize.toNat_sub_of_le _ _ hpos, h1]
  omega

private theorem readU8?_within (b : ByteArray) (hsz : (b.usize).toNat = b.size)
    (off len : USize) (hsum : off.toNat + len.toNat ≤ b.size) :
    ByteSpan.readU8? b { off, len } =
      if h : 0 < len.toNat then
        have hoff_lt : off.toNat < b.size := by omega
        some (b[off.toNat]'hoff_lt, { off := off + 1, len := len - 1 })
      else
        none := by
  have h1 : ((1 : USize)).toNat = 1 := by simp
  by_cases hpos : 0 < len.toNat
  · rw [dite_eq_left hpos]
    have hlen1 : (1 : USize) ≤ len := by rw [USize.le_iff_toNat_le, h1]; omega
    have hsz1 : (1 : USize) ≤ b.usize := by rw [USize.le_iff_toNat_le, h1, hsz]; omega
    have hsub1 : (b.usize - 1).toNat = b.size - 1 := by
      rw [USize.toNat_sub_of_le _ _ hsz1, hsz, h1]
    have hoff1 : off ≤ b.usize - 1 := by rw [USize.le_iff_toNat_le, hsub1]; omega
    unfold ByteSpan.readU8?
    simp only [hlen1, ite_true, hsz1, dite_true, hoff1, USize.add_zero]
    cases b with | mk bs =>
    rfl
  · rw [dite_eq_right hpos]
    have hlen0 : ¬ ((1 : USize) ≤ len) := by rw [USize.le_iff_toNat_le, h1]; omega
    unfold ByteSpan.readU8?
    simp [hlen0]

/-- Pure register-unboxed (`USize` + `UInt64`) LEB128 varint loop (`0` heap allocations). -/
def readVarintSpanGo (b : @& ByteArray) (fuel off len : USize) (shift acc : UInt64) :
    Option (UInt64 × ByteSpan) :=
  if _h : fuel = 0 then
    none
  else
    match ByteSpan.readU8? b { off, len } with
    | none => none
    | some (byte, rest) =>
      let nextOff := rest.off
      let nextLen := rest.len
      if byte < 0x80 then
        if byte = 0 ∧ shift ≠ 0 then
          none
        else
          some (acc + (byte.toUInt64 <<< shift), { off := nextOff, len := nextLen })
      else if fuel = 1 then
        none
      else
        let payload := (byte - 0x80).toUInt64
        readVarintSpanGo b (fuel - 1) nextOff nextLen (shift + 7) (acc + (payload <<< shift))
termination_by fuel.toNat
decreasing_by
  exact usize_sub_one_toNat_lt _h

/-- Zero-copy canonical LEB128 varint reader over a borrowed `ByteArray` + `ByteSpan`
(capped at `min maxBytes 9` bytes = 63 bits, rejecting trailing high zero bytes).
Unboxes under `compiler.unboxScalars` (`_lean_ur_u8_u64_us_us`, `0` heap allocations). -/
@[expose, inline] def readVarintSpan? (b : @& ByteArray) (sp : @& ByteSpan) (maxBytes : USize := 9) :
    Option (UInt64 × ByteSpan) :=
  let fuel := if maxBytes ≤ 9 then maxBytes else 9
  readVarintSpanGo b fuel sp.off sp.len 0 0

/-- Zero-copy length-prefixed sub-span reader (`Option (ByteSpan × ByteSpan)`).
Unboxes under `compiler.unboxScalars` (`_lean_ur_u8_us_us_us_us`, `0` heap allocations). -/
@[expose, inline] def readBytesSpan? (b : @& ByteArray) (sp : @& ByteSpan) :
    Option (ByteSpan × ByteSpan) :=
  match readVarintSpan? b sp with
  | none => none
  | some (n64, sp') =>
    let n := n64.toUSize
    if n.toUInt64 = n64 then
      ByteSpan.take? sp' n
    else
      none

/-- Zero-copy UTF-8 string reader over a borrowed `ByteArray` + `ByteSpan`
(zero `ByteArray` allocation when the string is empty `""`). -/
@[expose, inline] def readStringSpan? (b : @& ByteArray) (sp : @& ByteSpan) :
    Option (String × ByteSpan) :=
  match readBytesSpan? b sp with
  | none => none
  | some (sub, rest) =>
    match ByteSpan.fromUTF8? b sub with
    | some s => some (s, rest)
    | none => none

private theorem pow7_ne_one_iff (k : Nat) : (2 ^ (7 * k) ≠ 1) ↔ k ≠ 0 := by
  cases k with
  | zero => decide
  | succ k' =>
    have : 2 ^ 7 ≤ 2 ^ (7 * (k' + 1)) := Nat.pow_le_pow_right (by decide) (by omega)
    have h128 : (2 : Nat) ^ 7 = 128 := by decide
    constructor <;> (intro _; omega)

private theorem u64_acc_add_shift {acc pay shift : UInt64} {k : Nat}
    (hsh : shift.toNat = 7 * k) (hk : k < maxVarintBytes)
    (hacc : acc.toNat < 2 ^ (7 * k)) (hpay : pay.toNat < 128) :
    (acc + (pay <<< shift)).toNat = acc.toNat + pay.toNat * 2 ^ (7 * k) ∧
      acc.toNat + pay.toNat * 2 ^ (7 * k) < 2 ^ (7 * (k + 1)) := by
  have hk_le : 7 * (k + 1) ≤ 63 := by unfold maxVarintBytes at hk; omega
  have h2_63 : 2 ^ (7 * (k + 1)) ≤ 2 ^ 63 := Nat.pow_le_pow_right (by decide) hk_le
  have h2_64 : (2 : Nat) ^ 63 < UInt64.size := by decide
  have hpow_step : 2 ^ (7 * (k + 1)) = 128 * 2 ^ (7 * k) := by
    rw [Nat.mul_succ, Nat.pow_add, Nat.mul_comm]
  have hsum_lt_step : acc.toNat + pay.toNat * 2 ^ (7 * k) < 2 ^ (7 * (k + 1)) := by
    rw [hpow_step]
    have : pay.toNat * 2 ^ (7 * k) ≤ 127 * 2 ^ (7 * k) := Nat.mul_le_mul_right _ (by omega)
    omega
  have hpay_lt : pay.toNat * 2 ^ (7 * k) < UInt64.size := by omega
  have hsh_mod : shift.toNat % 64 = 7 * k := by
    rw [hsh]; exact Nat.mod_eq_of_lt (by omega)
  have hshift : (pay <<< shift).toNat = pay.toNat * 2 ^ (7 * k) := by
    rw [UInt64.toNat_shiftLeft, hsh_mod, Nat.shiftLeft_eq]
    exact Nat.mod_eq_of_lt hpay_lt
  have hadd : (acc + (pay <<< shift)).toNat = acc.toNat + pay.toNat * 2 ^ (7 * k) := by
    rw [UInt64.toNat_add, hshift]
    exact Nat.mod_eq_of_lt (by omega)
  exact ⟨hadd, hsum_lt_step⟩

private theorem readVarintSpanGo_eq_getNatFastGo
    (s : ByteArray) (hsz : (s.usize).toNat = s.size) :
    ∀ (f : Nat) (fuel off len : USize) (k : Nat) (shift acc : UInt64),
      fuel.toNat = f →
      off.toNat + len.toNat = s.size →
      shift.toNat = 7 * k →
      k + f ≤ maxVarintBytes →
      acc.toNat < 2 ^ (7 * k) →
      (readVarintSpanGo s fuel off len shift acc).map (fun r => (r.1.toNat, r.2.off.toNat)) =
        getNatFast.go s f off.toNat (2 ^ (7 * k)) acc.toNat
  | 0, fuel, off, len, k, shift, acc, hf, _, _, _, _ => by
    have hf0 : fuel = 0 := USize.toNat_inj.mp (by simpa using hf)
    rw [readVarintSpanGo, getNatFast.go]
    simp [hf0]
  | f' + 1, fuel, off, len, k, shift, acc, hf, hsum, hsh, hkf, hacc => by
    have husz_lt : s.size < USize.size := hsz ▸ USize.toNat_lt_size s.usize
    have h1_us : ((1 : USize)).toNat = 1 := by simp
    have hf_ne0 : fuel ≠ 0 := by
      intro h0
      have := congrArg USize.toNat h0
      simp [hf] at this
    rw [readVarintSpanGo, getNatFast.go]
    rw [dite_eq_right hf_ne0]
    rw [readU8?_within s hsz off len (by omega)]
    by_cases hlt : off.toNat < s.size
    · have hlen_pos : 0 < len.toNat := by omega
      rw [dite_eq_left hlen_pos, dite_eq_left hlt]
      simp only []
      have hoff1_toNat : (off + 1).toNat = off.toNat + 1 := by
        rw [USize.toNat_add, h1_us, ← USize.size_eq_two_pow, Nat.mod_eq_of_lt (by omega)]
      have hk_lt : k < maxVarintBytes := by omega
      by_cases hb128 : (s[off.toNat]'hlt) < 0x80
      · have hb128_nat : (s[off.toNat]'hlt).toNat < 128 := by
          simpa [UInt8.lt_iff_toNat_lt] using hb128
        rw [ite_eq_left hb128, ite_eq_left hb128_nat]
        have hcanon_iff : ((s[off.toNat]'hlt = 0 ∧ shift ≠ 0)) ↔
            ((s[off.toNat]'hlt).toNat = 0 ∧ 2 ^ (7 * k) ≠ 1) := by
          rw [pow7_ne_one_iff]
          constructor
          · rintro ⟨hb0, hs0⟩
            refine ⟨by simp [hb0], fun hk0 => hs0 ?_⟩
            exact UInt64.toNat_inj.mp (by simp [hsh, hk0])
          · rintro ⟨hb0, hk0⟩
            refine ⟨UInt8.toNat_inj.mp (by simpa using hb0), fun hs0 => hk0 ?_⟩
            have : shift.toNat = 0 := by simp [hs0]
            omega
        by_cases hc : (s[off.toNat]'hlt).toNat = 0 ∧ 2 ^ (7 * k) ≠ 1
        · have hc_b : s[off.toNat]'hlt = 0 ∧ shift ≠ 0 := hcanon_iff.mpr hc
          simp [hc_b, hc]
        · have hc_b : ¬ (s[off.toNat]'hlt = 0 ∧ shift ≠ 0) := fun h => hc (hcanon_iff.mp h)
          rw [ite_eq_right hc_b, ite_eq_right hc]
          have hpay : (s[off.toNat]'hlt).toUInt64.toNat = (s[off.toNat]'hlt).toNat := by simp
          obtain ⟨hadd, _⟩ := u64_acc_add_shift (pay := (s[off.toNat]'hlt).toUInt64) hsh hk_lt hacc (by omega)
          simp [Option.map, hadd, hpay, hoff1_toNat]
      · have hb128_nat : ¬ ((s[off.toNat]'hlt).toNat < 128) := by
          simpa [UInt8.lt_iff_toNat_lt] using hb128
        rw [ite_eq_right hb128, ite_eq_right hb128_nat]
        by_cases hf0 : f' = 0
        · have hfuel1 : fuel = 1 := USize.toNat_inj.mp (by simp [hf, hf0])
          simp [hfuel1, hf0]
        · have hfuel1 : fuel ≠ 1 := by
            intro h1e
            have := congrArg USize.toNat h1e
            simp [hf] at this
            omega
          rw [ite_eq_right hfuel1, ite_eq_right hf0]
          have hfuel_le : (1 : USize) ≤ fuel := by rw [USize.le_iff_toNat_le, h1_us]; omega
          have hlen_le : (1 : USize) ≤ len := by rw [USize.le_iff_toNat_le, h1_us]; omega
          have hf_sub : (fuel - 1).toNat = f' := by
            rw [USize.toNat_sub_of_le _ _ hfuel_le, hf, h1_us]; omega
          have hlen_sub : (len - 1).toNat = len.toNat - 1 := by
            rw [USize.toNat_sub_of_le _ _ hlen_le, h1_us]
          have hsh7 : (shift + 7).toNat = 7 * (k + 1) := by
            have h64 : (2 : Nat) ^ 63 < UInt64.size := by decide
            have : 7 * (k + 1) ≤ 63 := by unfold maxVarintBytes at hkf; omega
            rw [UInt64.toNat_add, hsh]
            change (7 * k + 7) % UInt64.size = 7 * (k + 1)
            rw [Nat.mod_eq_of_lt (by omega)]; omega
          have hb_lt256 : (s[off.toNat]'hlt).toNat < 256 := (s[off.toNat]'hlt).toNat_lt
          have hpay_val : ((s[off.toNat]'hlt - 0x80).toUInt64).toNat = (s[off.toNat]'hlt).toNat - 128 := by
            have hle80 : (0x80 : UInt8) ≤ s[off.toNat]'hlt := by
              rw [UInt8.le_iff_toNat_le]
              change 128 ≤ (s[off.toNat]'hlt).toNat; omega
            rw [UInt8.toNat_toUInt64, UInt8.toNat_sub_of_le _ _ hle80]
            rfl
          obtain ⟨hadd, hacc'⟩ := u64_acc_add_shift
            (pay := (s[off.toNat]'hlt - 0x80).toUInt64) hsh hk_lt hacc (by omega)
          have ih := readVarintSpanGo_eq_getNatFastGo s hsz f' (fuel - 1) (off + 1) (len - 1) (k + 1)
            (shift + 7) (acc + ((s[off.toNat]'hlt - 0x80).toUInt64 <<< shift))
            hf_sub (by omega) hsh7 (by omega) (by rw [hadd]; exact hacc')
          rw [ih, hoff1_toNat, hadd, hpay_val]
          have hpow : 2 ^ (7 * (k + 1)) = 2 ^ (7 * k) * 128 := by
            rw [Nat.mul_succ, Nat.pow_add]
          rw [hpow]
    · have hlen0 : ¬ (0 < len.toNat) := by omega
      rw [dite_eq_right hlen0, dite_eq_right hlt]
      rfl

/-- Runtime varint decoder backed by the register-unboxed `readVarintSpanGo` loop. -/
def getNatSpanFast (s : ByteArray) (fuel i : Nat) : Option (Nat × Nat) :=
  if fuel ≤ maxVarintBytes && i ≤ s.size && (s.usize).toNat == s.size then
    let off := i.toUSize
    let len := s.usize - off
    match readVarintSpanGo s fuel.toUSize off len 0 0 with
    | some (v, rest) => some (v.toNat, rest.off.toNat)
    | none => none
  else
    getNatFast s fuel i

@[csimp] theorem getNat_eq_spanFast : @getNat = @getNatSpanFast := by
  rw [getNat_eq_fast]
  funext s fuel i
  unfold getNatSpanFast
  by_cases hcond : (fuel ≤ maxVarintBytes && i ≤ s.size && (s.usize).toNat == s.size) = true
  · rw [ite_eq_left hcond]
    simp only [Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq] at hcond
    obtain ⟨⟨hfuel, hi⟩, hsz⟩ := hcond
    have husz_lt : s.size < USize.size := hsz ▸ USize.toNat_lt_size s.usize
    have husz_min : 2 ^ 32 ≤ USize.size := by
      rcases System.Platform.numBits_eq with h | h <;> simp [USize.size, h]
    have hmax_lt : maxVarintBytes < USize.size := by unfold maxVarintBytes; omega
    have hf_toNat : (fuel.toUSize).toNat = fuel := by
      rw [Nat.toUSize_eq, USize.toNat_ofNat', ← USize.size_eq_two_pow, Nat.mod_eq_of_lt (by omega)]
    have hi_toNat : (i.toUSize).toNat = i := by
      rw [Nat.toUSize_eq, USize.toNat_ofNat', ← USize.size_eq_two_pow, Nat.mod_eq_of_lt (by omega)]
    have hi_le_usz : i.toUSize ≤ s.usize := by
      rw [USize.le_iff_toNat_le, hi_toNat, hsz]; exact hi
    have hlen_toNat : (s.usize - i.toUSize).toNat = s.size - i := by
      rw [USize.toNat_sub_of_le _ _ hi_le_usz, hsz, hi_toNat]
    have heq := readVarintSpanGo_eq_getNatFastGo s hsz fuel fuel.toUSize i.toUSize (s.usize - i.toUSize) 0 0 0
      hf_toNat (by omega) rfl (by omega) (by decide)
    rw [getNatFast]
    have hgo : getNatFast.go s fuel i 1 0 = getNatFast.go s fuel (i.toUSize).toNat (2 ^ (7 * 0)) (0 : UInt64).toNat := by
      rw [hi_toNat]; rfl
    rw [hgo, ← heq]
    dsimp only
    cases readVarintSpanGo s fuel.toUSize i.toUSize (s.usize - i.toUSize) 0 0 <;> rfl
  · rw [ite_eq_right hcond]

/-! ### Scalarized `USize` + `UInt64` FNV-1a loops for varints, `ByteSpan`s, and UTF-8 `String`s -/

/-- Specification of FNV-1a over the LEB128 encoding of `n`. -/
@[expose] def fnvNat (n : Nat) (h : UInt64) : UInt64 :=
  if n < 128 then fnvByte h n.toUInt8 else fnvNat (n / 128) (fnvByte h (n % 128 + 128).toUInt8)
termination_by n

def fnvNatU64 (v : UInt64) (h : UInt64) : UInt64 :=
  if v < 128 then
    fnvByte h v.toUInt8
  else
    fnvNatU64 (v >>> 7) (fnvByte h (((v &&& 0x7f) + 0x80).toUInt8))
termination_by v.toNat
decreasing_by
  have hge : 128 ≤ v.toNat := by
    have : ¬ (v.toNat < 128) := by simpa [UInt64.lt_iff_toNat_lt] using ‹¬ v < 128›
    omega
  rw [UInt64.toNat_shiftRight, Nat.shiftRight_eq_div_pow]
  change v.toNat / 128 < v.toNat
  omega

private theorem fnvNatU64_eq (v : UInt64) : ∀ h, fnvNatU64 v h = fnvNat v.toNat h := by
  induction v using WellFounded.induction (measure UInt64.toNat).wf with
  | h v ih =>
    intro h
    rw [fnvNatU64]
    conv => rhs; rw [fnvNat]
    by_cases hv : v < 128
    · have hvn : v.toNat < 128 := by simpa [UInt64.lt_iff_toNat_lt] using hv
      rw [ite_eq_left hv, ite_eq_left hvn]
      rfl
    · have hvn : ¬ (v.toNat < 128) := by simpa [UInt64.lt_iff_toNat_lt] using hv
      rw [ite_eq_right hv, ite_eq_right hvn]
      have hshr : (v >>> 7).toNat = v.toNat / 128 := by
        rw [UInt64.toNat_shiftRight, Nat.shiftRight_eq_div_pow]; rfl
      have hlt : (v >>> 7).toNat < v.toNat := by rw [hshr]; omega
      rw [ih (v >>> 7) hlt, hshr]
      have hlow : (((v &&& 0x7f) + 0x80).toUInt8) = (v.toNat % 128 + 128).toUInt8 := by
        have hand : (v &&& 0x7f).toNat = v.toNat % 128 := by
          rw [UInt64.toNat_and]
          change v.toNat &&& (2 ^ 7 - 1) = v.toNat % 128
          rw [Nat.and_two_pow_sub_one_eq_mod]
        apply UInt8.toNat_inj.mp
        simp [UInt64.toUInt8, UInt64.toNat_add, hand]
      rw [hlow]

def fnvNatFast (n : Nat) (h : UInt64) : UInt64 :=
  let v := n.toUInt64
  if v.toNat == n then fnvNatU64 v h else fnvNat n h

@[csimp] theorem fnvNat_eq_fast : @fnvNat = @fnvNatFast := by
  funext n h
  unfold fnvNatFast
  by_cases hv : (n.toUInt64.toNat == n) = true
  · rw [ite_eq_left hv, fnvNatU64_eq, beq_iff_eq.mp hv]
  · rw [ite_eq_right hv]

/-- Pure 4-register (`b`, `off`, `len`, `h`) FNV-1a loop over a `ByteSpan` (`0` heap allocations). -/
def fnvSpanGo (b : @& ByteArray) (off len : USize) (h : UInt64) : UInt64 :=
  if _hz : len = 0 then
    h
  else
    match ByteSpan.readU8? b { off, len } with
    | none => h
    | some (x, _) => fnvSpanGo b (off + 1) (len - 1) (fnvByte h x)
termination_by len.toNat
decreasing_by
  exact usize_sub_one_toNat_lt _hz

/-- Compute FNV-1a over a borrowed `ByteSpan` in registers (`0` heap allocations). -/
@[expose, inline] def fnvSpan (b : @& ByteArray) (sp : @& ByteSpan) (h : UInt64) : UInt64 :=
  fnvSpanGo b sp.off sp.len h

theorem fnvSpanGo_eq_foldl (b : ByteArray) (hsz : (b.usize).toNat = b.size) :
    ∀ (n : Nat) (off len : USize) (h : UInt64),
      len.toNat = n →
      off.toNat + n ≤ b.size →
      fnvSpanGo b off len h = ((b.data.toList.drop off.toNat).take n).foldl fnvByte h
  | 0, off, len, h, hlen, _ => by
    have hz : len = 0 := USize.toNat_inj.mp (by simpa using hlen)
    rw [fnvSpanGo, dite_eq_left hz]
    simp
  | n + 1, off, len, h, hlen, hsum => by
    have husz_lt : b.size < USize.size := hsz ▸ USize.toNat_lt_size b.usize
    have h1_us : ((1 : USize)).toNat = 1 := by simp
    have hnz : len ≠ 0 := by
      intro h0
      have := congrArg USize.toNat h0
      simp [hlen] at this
    have hpos : 0 < len.toNat := by omega
    have hlt : off.toNat < b.size := by omega
    rw [fnvSpanGo, dite_eq_right hnz]
    rw [readU8?_within b hsz off len (by omega), dite_eq_left hpos]
    simp only []
    have hlen1 : (1 : USize) ≤ len := by rw [USize.le_iff_toNat_le, h1_us]; omega
    have hoff1 : (off + 1).toNat = off.toNat + 1 := by
      rw [USize.toNat_add, h1_us, ← USize.size_eq_two_pow, Nat.mod_eq_of_lt (by omega)]
    have hlen_sub : (len - 1).toNat = n := by
      rw [USize.toNat_sub_of_le _ _ hlen1, hlen, h1_us]; omega
    rw [fnvSpanGo_eq_foldl b hsz n (off + 1) (len - 1) _ hlen_sub (by omega), hoff1]
    cases b with | mk bs =>
    have hlt_list : off.toNat < bs.toList.length := by
      rw [Array.length_toList]; exact hlt
    rw [List.drop_eq_getElem_cons hlt_list, List.take_succ_cons, List.foldl_cons]
    rfl

def fnvBytesSlow (b : ByteArray) : Nat → Nat → UInt64 → UInt64
  | 0, _, h => h
  | left + 1, i, h =>
    if hi : i < b.size then fnvBytesSlow b left (i + 1) (fnvByte h b[i]) else h

theorem fnvBytesSlow_eq_foldl (b : ByteArray) :
    ∀ left i h, fnvBytesSlow b left i h = ((b.data.toList.drop i).take left).foldl fnvByte h
  | 0, _, _ => by simp [fnvBytesSlow]
  | left + 1, i, h => by
    unfold fnvBytesSlow
    by_cases hi : i < b.size
    · rw [dite_eq_left hi, fnvBytesSlow_eq_foldl]
      cases b with | mk bs =>
      have hlt : i < bs.toList.length := by rw [Array.length_toList]; exact hi
      rw [List.drop_eq_getElem_cons hlt, List.take_succ_cons, List.foldl_cons]
      rfl
    · rw [dite_eq_right hi]
      cases b with | mk bs =>
      have hge : bs.toList.length ≤ i := by
        have : ¬ (i < bs.size) := hi
        simp; omega
      rw [List.drop_of_length_le hge]
      rfl

def fnvBytesFast (b : ByteArray) (h : UInt64) : UInt64 :=
  if (b.usize).toNat == b.size then
    fnvSpanGo b 0 b.usize h
  else
    fnvBytesSlow b b.size 0 h

@[csimp] theorem fnvBytes_eq_fast : @fnvBytes = @fnvBytesFast := by
  funext b h
  unfold fnvBytesFast
  by_cases hsz : ((b.usize).toNat == b.size) = true
  · rw [ite_eq_left hsz]
    have hsz' : (b.usize).toNat = b.size := beq_iff_eq.mp hsz
    have h0 : ((0 : USize)).toNat = 0 := by simp
    rw [fnvSpanGo_eq_foldl b hsz' b.size 0 b.usize h hsz' (by omega), h0]
    cases b with | mk bs =>
    rw [fnvBytes, List.drop_zero, ByteArray.size, ← Array.length_toList, List.take_length]
  · rw [ite_eq_right hsz, fnvBytesSlow_eq_foldl]
    cases b with | mk bs =>
    rw [fnvBytes, List.drop_zero, ByteArray.size, ← Array.length_toList, List.take_length]

theorem putNat_small {n : Nat} (h : n < 128) (b : ByteArray) : putNat n b = b.push n.toUInt8 := by
  unfold putNat; rw [ite_eq_left h]
theorem putNat_big {n : Nat} (h : ¬ n < 128) (b : ByteArray) :
    putNat n b = putNat (n / 128) (b.push (n % 128 + 128).toUInt8) := by
  conv => lhs; unfold putNat
  rw [ite_eq_right h]

theorem putNat_grow (n : Nat) : ∀ b, Starts b (putNat n b) := by
  induction n using Nat.strongRecOn with
  | _ n ih =>
    intro b
    by_cases h : n < 128
    · rw [putNat_small h]; exact .push _ _
    · rw [putNat_big h]; exact (Starts.push _ _).trans (ih _ (by omega) _)

theorem putNat_lt (n : Nat) (b : ByteArray) : b.size < (putNat n b).size := by
  by_cases h : n < 128
  · rw [putNat_small h]; simp
  · rw [putNat_big h]
    have := Starts.size_le (putNat_grow (n / 128) (b.push (n % 128 + 128).toUInt8))
    simp only [ByteArray.size_push] at this; omega

theorem putNat_size_le (n : Nat) : ∀ b k, 0 < k → n < 2 ^ (7 * k) → (putNat n b).size ≤ b.size + k := by
  induction n using Nat.strongRecOn with
  | _ n ih =>
    intro b k hk hbound
    by_cases h : n < 128
    · rw [putNat_small h]; simp; omega
    · rw [putNat_big h]
      obtain ⟨k, rfl⟩ : ∃ k', k = k' + 1 := ⟨k - 1, by omega⟩
      have hdiv : n / 128 < 2 ^ (7 * k) := by
        rw [Nat.mul_succ, Nat.pow_add] at hbound
        have h128 : (2 : Nat) ^ 7 = 128 := by decide
        rw [h128] at hbound; omega
      have hk' : 0 < k := by
        cases k with
        | zero => simp at hdiv; omega
        | succ _ => omega
      have := ih (n / 128) (by omega) (b.push (n % 128 + 128).toUInt8) k hk' hdiv
      simp only [ByteArray.size_push] at this; omega

theorem getNat_putNat (n : Nat) : ∀ b s fuel, Starts (putNat n b) s → (putNat n b).size ≤ b.size + fuel →
    getNat s fuel b.size = some (n, (putNat n b).size) := by
  induction n using Nat.strongRecOn with
  | _ n ih =>
    intro b s fuel hs hf
    have hlt := Nat.lt_of_lt_of_le (putNat_lt n b) (Starts.size_le hs)
    have hpos : 0 < fuel := by have := putNat_lt n b; omega
    obtain ⟨fuel, rfl⟩ : ∃ f, fuel = f + 1 := ⟨fuel - 1, by omega⟩
    unfold getNat
    rw [dite_eq_left hlt]
    by_cases h : n < 128
    · rw [putNat_small h] at hs ⊢
      have hb := byte.law _ b s trivial hs
      change (if h : b.size < s.size then some (s[b.size], b.size + 1) else none) = some (_, (b.push _).size) at hb
      rw [dite_eq_left hlt] at hb
      simp only [Option.some.injEq, Prod.mk.injEq] at hb
      have hn : n.toUInt8.toNat = n := by simp; omega
      rw [hb.1, hn, ite_eq_left h]; simp
    · rw [putNat_big h] at hs hf ⊢
      have hb := byte.law _ b s trivial ((putNat_grow _ _).trans hs)
      change (if h : b.size < s.size then some (s[b.size], b.size + 1) else none) = some (_, (b.push _).size) at hb
      rw [dite_eq_left hlt] at hb
      simp only [Option.some.injEq, Prod.mk.injEq] at hb
      have hx : (n % 128 + 128).toUInt8.toNat = n % 128 + 128 := by simp; omega
      have := ih (n / 128) (by omega) (b.push (n % 128 + 128).toUInt8) s fuel hs (by rw [ByteArray.size_push]; omega)
      rw [ByteArray.size_push] at this
      rw [hb.1, hx, this, ite_eq_right (by omega)]
      obtain ⟨m, hm⟩ : ∃ m, n / 128 = m + 1 := ⟨n / 128 - 1, by omega⟩
      rw [hm]; simp only [Option.some.injEq, Prod.mk.injEq, and_true]; omega

theorem getNat_canon (s : ByteArray) : ∀ fuel i n j, getNat s fuel i = some (n, j) →
    n < 2 ^ (7 * fuel) ∧ i ≤ j ∧ j ≤ s.size ∧ putNat n (s.extract 0 i) = s.extract 0 j
  | 0, _, _, _, h => by cases h
  | fuel + 1, i, n, j, h => by
    unfold getNat at h
    split at h
    · next hi =>
      have push : ∀ x : UInt8, x = s[i] → (s.extract 0 i).push x = s.extract 0 (i + 1) := fun x hx =>
        hx ▸ (byte.canon s i s[i] (i + 1) (by omega) (by change dite _ _ _ = _; rw [dite_eq_left hi])).2.2.2
      split at h
      · next hx =>
        simp only [Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        have h128 : (128 : Nat) ≤ 2 ^ (7 * (fuel + 1)) := by
          have : (2 : Nat) ^ 7 = 128 := by decide
          rw [← this]; exact Nat.pow_le_pow_right (by decide) (by omega)
        refine ⟨by omega, by omega, by omega, ?_⟩
        rw [putNat_small hx]; exact push _ (by simp)
      · next hx =>
        split at h
        · cases h
        · next n' k hk =>
          simp only [Option.some.injEq, Prod.mk.injEq] at h
          obtain ⟨rfl, rfl⟩ := h
          obtain ⟨hbound, h1, h2, h3⟩ := getNat_canon s fuel (i + 1) _ _ hk
          have hb : s[i].toNat < 256 := s[i].toNat_lt
          have hpow : 2 ^ (7 * (fuel + 1)) = 2 ^ (7 * fuel) * 128 := by
            rw [Nat.mul_succ, Nat.pow_add]
          refine ⟨by omega, by omega, h2, ?_⟩
          rw [putNat_big (by omega), push _ (by
            have e : ((n' + 1) * 128 + (s[i].toNat - 128)) % 128 + 128 = s[i].toNat := by omega
            rw [e]; simp)]
          have e : ((n' + 1) * 128 + (s[i].toNat - 128)) / 128 = n' + 1 := by omega
          rw [e, h3]
        · cases h
    · cases h

theorem putNat_fnv (n : Nat) : ∀ b h, fnvBytes (putNat n b) h = fnvNat n (fnvBytes b h) := by
  induction n using Nat.strongRecOn with
  | _ n ih =>
    intro b h
    conv => rhs; rw [fnvNat]
    by_cases hlt : n < 128
    · rw [putNat_small hlt, ite_eq_left hlt, fnvBytes_push]
    · rw [putNat_big hlt, ite_eq_right hlt, ih (n / 128) (by omega), fnvBytes_push]

instance nat : Codec Nat where
  put := putNat
  get s i := getNat s (min (s.size - i) maxVarintBytes) i
  fits n := n < maxVarint
  grow := putNat_grow
  law n b s hn hs := by
    have hlen := putNat_size_le n b maxVarintBytes (by decide) hn
    have hsz := hs.size_le
    exact getNat_putNat n b s _ hs (by omega)
  canon s i n j _ h := by
    obtain ⟨hbound, h1, h2, h3⟩ := getNat_canon s _ i n j h
    refine ⟨Nat.lt_of_lt_of_le hbound (Nat.pow_le_pow_right (by decide) ?_), h1, h2, h3⟩
    unfold maxVarintBytes; omega
  fnv := fnvNat
  fnv_law := putNat_fnv

instance : Solid Nat := ⟨putNat_lt⟩

theorem put_nat (n : Nat) (b : ByteArray) : put n b = putNat n b := rfl

/-- A number that is out of range is refused. -/
instance fin {n : Nat} : Codec (Fin n) :=
  via nat Fin.val (fun i => if h : i < n then some ⟨i, h⟩ else none) (by intro a; simp)
    (by intro b a h; split at h <;> cases h; rfl)

instance {n : Nat} : Solid (Fin n) := Solid.via Fin.val fun _ _ => rfl

/-- `0, -1, 1, -2, 2 …` as `0, 1, 2, 3, 4 …`. -/
instance int : Codec Int :=
  iso nat (fun | .ofNat n => 2 * n | .negSucc n => 2 * n + 1)
    (fun n => if n % 2 = 0 then .ofNat (n / 2) else .negSucc (n / 2))
    (by intro a; cases a <;> simp <;> omega)
    (by intro n; by_cases h : n % 2 = 0 <;> simp only [h, ite_true, ite_false] <;> omega)

instance : Solid Int := Solid.via (β := Nat) _ fun _ _ => rfl

/-! ## Text and bytes: the count, then the bytes -/

private theorem extract_mid (a x c : ByteArray) : (a ++ x ++ c).extract a.size (a.size + x.size) = x := by
  rw [ByteArray.append_assoc, ← Nat.add_zero a.size, Nat.add_assoc, Nat.zero_add, Nat.add_zero]
  have h := ByteArray.extract_append_size_add (a := a) (b := x ++ c) (i := 0) (j := x.size)
  rw [Nat.add_zero] at h; rw [h]; exact ByteArray.extract_append_eq_left rfl

instance bytes : Codec ByteArray where
  put x b := putNat x.size b ++ x
  get s i := match nat.get s i with
    | some (n, j) => if j + n ≤ s.size then some (s.extract j (j + n), j + n) else none
    | none => none
  fits x := x.size < maxVarint
  grow x b := (putNat_grow _ b).trans (.append _ _)
  law x b s hf hs := by
    rw [nat.law x.size b s hf ((Starts.append _ _).trans hs), put_nat]
    obtain ⟨c, rfl⟩ := hs
    have hle : (putNat x.size b).size + x.size ≤ ((putNat x.size b ++ x) ++ c).size := by
      simp only [ByteArray.size_append]; omega
    simp only []
    rw [ite_eq_left hle, extract_mid, ByteArray.size_append]
  canon s i x j hi h := by
    split at h
    · next n k hn =>
      split at h
      · next hk =>
        simp only [Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        obtain ⟨hfn, h1, h2, h3⟩ := nat.canon s i n k hi hn
        have hz : (s.extract k (k + n)).size = n := by simp only [ByteArray.size_extract]; omega
        refine ⟨by change (s.extract k (k + n)).size < maxVarint; rw [hz]; exact hfn, by omega, hk, ?_⟩
        rw [hz, ← put_nat, h3, ByteArray.extract_append_extract]
        congr 1 <;> omega
      · cases h
    · cases h
  fnv x h := fnvBytes x (fnvNat x.size h)
  fnv_law x b h := by rw [fnvBytes_append, putNat_fnv]

instance : Solid ByteArray := ⟨fun x b => Nat.lt_of_lt_of_le (putNat_lt x.size b) (Starts.append _ x).size_le⟩

/-- Logical specification of FNV-1a over a length-prefixed UTF-8 `String`. -/
@[expose] def fnvString (s : String) (h : UInt64) : UInt64 :=
  fnvBytes s.toByteArray (fnvNat s.toByteArray.size h)

def fnvStringGo (s : @& String) (i endOff : USize) (hend : endOff.toNat = s.utf8ByteSize) (h : UInt64) : UInt64 :=
  if hi : i < endOff then
    have hlt : String.Pos.Raw.mk i.toNat < s.rawEndPos := by
      rw [String.Pos.Raw.lt_iff]
      change i.toNat < s.utf8ByteSize
      rw [← hend]
      exact USize.lt_iff_toNat_lt.mp hi
    let x := s.getUTF8Byte ⟨i.toNat⟩ hlt
    fnvStringGo s (i + 1) endOff hend (fnvByte h x)
  else
    h
termination_by endOff.toNat - i.toNat
decreasing_by
  have hlt : i.toNat < endOff.toNat := USize.lt_iff_toNat_lt.mp hi
  have hend_lt : endOff.toNat < USize.size := USize.toNat_lt_size endOff
  have h1 : ((1 : USize)).toNat = 1 := by simp
  have hi1 : (i + 1).toNat = i.toNat + 1 := by
    rw [USize.toNat_add, h1, ← USize.size_eq_two_pow, Nat.mod_eq_of_lt (by omega)]
  omega

private theorem fnvStringGo_eq_foldl (s : String) (endOff : USize) (hend : endOff.toNat = s.utf8ByteSize) :
    ∀ (rem : Nat) (i : USize) (h : UInt64),
      endOff.toNat - i.toNat = rem →
      i.toNat ≤ endOff.toNat →
      fnvStringGo s i endOff hend h = (s.toByteArray.data.toList.drop i.toNat).foldl fnvByte h
  | 0, i, h, hrem, hle => by
    have hi_eq : i.toNat = endOff.toNat := by omega
    have hnlt : ¬ (i < endOff) := by rw [USize.lt_iff_toNat_lt]; omega
    rw [fnvStringGo, dite_eq_right hnlt]
    have hlen : s.toByteArray.data.toList.length = endOff.toNat := by
      rw [Array.length_toList, ByteArray.size_data, String.size_toByteArray, hend]
    rw [hi_eq, ← hlen, List.drop_length]
    rfl
  | rem + 1, i, h, hrem, _ => by
    have hlt_nat : i.toNat < endOff.toNat := by omega
    have hi : i < endOff := USize.lt_iff_toNat_lt.mpr hlt_nat
    have hend_lt : endOff.toNat < USize.size := USize.toNat_lt_size endOff
    have h1 : ((1 : USize)).toNat = 1 := by simp
    have hi1 : (i + 1).toNat = i.toNat + 1 := by
      rw [USize.toNat_add, h1, ← USize.size_eq_two_pow, Nat.mod_eq_of_lt (by omega)]
    rw [fnvStringGo, dite_eq_left hi]
    simp only []
    rw [fnvStringGo_eq_foldl s endOff hend rem (i + 1) _ (by omega) (by omega), hi1]
    have hlt_list : i.toNat < s.toByteArray.data.toList.length := by
      rw [Array.length_toList, ByteArray.size_data, String.size_toByteArray, ← hend]
      exact hlt_nat
    rw [List.drop_eq_getElem_cons hlt_list, List.foldl_cons]
    rfl

/-- Zero-allocation runtime FNV-1a over a borrowed `String` (`lean_string_get_byte_fast`, no `toByteArray`). -/
def fnvStringFast (s : String) (h : UInt64) : UInt64 :=
  let n := s.utf8ByteSize
  let h0 := fnvNat n h
  let endOff := n.toUSize
  if hsz : endOff.toNat = n then
    fnvStringGo s 0 endOff hsz h0
  else
    fnvBytes s.toByteArray h0

@[csimp] theorem fnvString_eq_fast : @fnvString = @fnvStringFast := by
  funext s h
  unfold fnvString fnvStringFast
  rw [String.size_toByteArray]
  by_cases hsz : ((s.utf8ByteSize.toUSize).toNat = s.utf8ByteSize)
  · rw [dite_eq_left hsz]
    have h0 : ((0 : USize)).toNat = 0 := by simp
    rw [fnvStringGo_eq_foldl s _ hsz s.utf8ByteSize 0 _ (by omega) (by omega), h0]
    rfl
  · rw [dite_eq_right hsz]

/-- Bytes that are no text are refused. Uses `fnvString` (`0` `ByteArray` allocations) for hashing. -/
instance str : Codec String :=
  let base := via bytes String.toByteArray
    (fun b => if h : b.IsValidUTF8 then some (.ofByteArray b h) else none)
    (by intro a; rw [dite_eq_left a.isValidUTF8])
    (by intro b a h; split at h <;> cases h; rfl)
  { base with
    fnv := fnvString
    fnv_law := base.fnv_law }

instance : Solid String := Solid.via String.toByteArray fun _ _ => rfl

/-! ## Lists -/

@[expose] def putAll (put : α → ByteArray → ByteArray) (xs : List α) (b : ByteArray) : ByteArray :=
  xs.foldl (fun b x => put x b) b

/-- `n` items, one after another. -/
@[expose] def getAll (get : ByteArray → Nat → Option (α × Nat)) (s : ByteArray) : (n i : Nat) → Option (List α × Nat)
  | 0, i => some ([], i)
  | n + 1, i => match get s i with
    | none => none
    | some (x, j) => match getAll get s n j with
      | some (xs, k) => some (x :: xs, k)
      | none => none

/-- `getAll` in a constant stack: `acc` has the items read so far, the last one first. -/
@[specialize] def getAllFast (get : ByteArray → Nat → Option (α × Nat)) (s : ByteArray) (n i : Nat) :
    Option (List α × Nat) := go n i []
where
  @[specialize] go : (n i : Nat) → List α → Option (List α × Nat)
    | 0, i, acc => some (acc.reverse, i)
    | n + 1, i, acc => match get s i with
      | none => none
      | some (x, j) => go n j (x :: acc)

private theorem getAllFast_go (get : ByteArray → Nat → Option (α × Nat)) (s : ByteArray) : ∀ n i acc,
    getAllFast.go get s n i acc = (getAll get s n i).map fun r => (acc.reverse ++ r.1, r.2)
  | 0, i, acc => by simp [getAllFast.go, getAll]
  | n + 1, i, acc => by
    rw [getAllFast.go, getAll]
    split
    · rfl
    · rw [getAllFast_go get s n]; split <;> simp_all

@[csimp] theorem getAll_eq_fast : @getAll = @getAllFast := by
  funext α get s n i
  rw [getAllFast, getAllFast_go]; simp

theorem putAll_grow {put : α → ByteArray → ByteArray} : ∀ (xs : List α), (∀ x ∈ xs, ∀ b, Starts b (put x b)) →
    ∀ b, Starts b (putAll put xs b)
  | [], _, b => .refl b
  | x :: xs, h, b => (h x (by simp) b).trans (putAll_grow xs (fun y hy => h y (by simp [hy])) _)

theorem putAll_length {put : α → ByteArray → ByteArray} : ∀ (xs : List α), (∀ x ∈ xs, ∀ b, b.size < (put x b).size) →
    ∀ b, b.size + xs.length ≤ (putAll put xs b).size
  | [], _, b => Nat.le_refl _
  | x :: xs, h, b => by
    have := putAll_length xs (fun y hy => h y (by simp [hy])) (put x b)
    have := h x (by simp) b
    change _ ≤ (putAll put xs (put x b)).size
    simp only [List.length_cons]; omega

theorem getAll_putAll {put : α → ByteArray → ByteArray} {get : ByteArray → Nat → Option (α × Nat)} :
    ∀ (xs : List α), (∀ x ∈ xs, ∀ b, Starts b (put x b)) → ∀ (b s : ByteArray),
    (∀ x ∈ xs, ∀ b', Starts b b' → Starts (put x b') s → get s b'.size = some (x, (put x b').size)) →
    Starts (putAll put xs b) s → getAll get s xs.length b.size = some (xs, (putAll put xs b).size)
  | [], _, _, _, _, _ => rfl
  | x :: xs, hg, b, s, hl, hs => by
    have h1 := hl x (by simp) b (.refl b) ((putAll_grow xs (fun y hy => hg y (by simp [hy])) _).trans hs)
    have h2 := getAll_putAll xs (fun y hy => hg y (by simp [hy])) (put x b) s
      (fun y hy b' hb => hl y (by simp [hy]) b' ((hg x (by simp) b).trans hb)) hs
    simp only [List.length_cons, getAll, h1, h2]; rfl

/-- What `canon` says, of items one after another. -/
theorem getAll_canon {put : α → ByteArray → ByteArray} {get : ByteArray → Nat → Option (α × Nat)} {fits : α → Prop}
    {s : ByteArray}
    (hc : ∀ i a j, i ≤ s.size → get s i = some (a, j) → fits a ∧ i ≤ j ∧ j ≤ s.size ∧ put a (s.extract 0 i) = s.extract 0 j) :
    ∀ n i xs j, i ≤ s.size → getAll get s n i = some (xs, j) →
      (∀ x ∈ xs, fits x) ∧ xs.length = n ∧ i ≤ j ∧ j ≤ s.size ∧ putAll put xs (s.extract 0 i) = s.extract 0 j
  | 0, i, xs, j, hi, h => by cases h; exact ⟨by simp, rfl, Nat.le_refl _, hi, rfl⟩
  | n + 1, i, xs, j, hi, h => by
    rw [getAll] at h
    split at h
    · cases h
    · next x k hx =>
      split at h
      · next ys k' hy =>
        simp only [Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        obtain ⟨hfx, h1, h2, h3⟩ := hc _ _ _ hi hx
        obtain ⟨hfys, h4, h5, h6, h7⟩ := getAll_canon hc n k ys _ h2 hy
        refine ⟨by intro y hy; rcases List.mem_cons.1 hy with rfl | hy; exact hfx; exact hfys y hy,
          by simp [h4], by omega, h6, ?_⟩
        change putAll put ys (put x _) = _
        rw [h3, h7]
      · cases h

instance list [c : Codec α] [Solid α] : Codec (List α) where
  put xs b := putAll c.put xs (nat.put xs.length b)
  get s i := match nat.get s i with
    | some (n, j) => if n ≤ s.size - j then getAll c.get s n j else none
    | none => none
  fits xs := xs.length < maxVarint ∧ ∀ x ∈ xs, c.fits x
  grow xs b := (nat.grow _ b).trans (putAll_grow xs (fun x _ => c.grow x) _)
  law xs b s hf hs := by
    rw [nat.law xs.length b s hf.1 ((putAll_grow xs (fun x _ => c.grow x) _).trans hs)]
    have h1 := putAll_length (put := c.put) xs (fun x _ => Solid.pos x) (nat.put xs.length b)
    have h2 := hs.size_le
    simp only []
    rw [ite_eq_left (by omega)]
    exact getAll_putAll xs (fun x _ => c.grow x) _ s (fun x hx b _ => c.law x b s (hf.2 x hx)) hs
  canon s i xs j hi h := by
    split at h
    · next n k hn =>
      split at h
      · obtain ⟨hfn, h1, h2, h3⟩ := nat.canon s i n k hi hn
        obtain ⟨hfxs, h4, h5, h6, h7⟩ := getAll_canon (fun i a j => c.canon s i a j) n k xs j h2 h
        exact ⟨⟨h4 ▸ hfn, hfxs⟩, by omega, h6, by rw [h4, h3, h7]⟩
      · cases h
    · cases h
  fnv xs h := xs.foldl (fun acc x => c.fnv x acc) (fnvNat xs.length h)
  fnv_law xs b h := by
    have hfold : ∀ (ys : List α) (acc : ByteArray),
        fnvBytes (putAll c.put ys acc) h = ys.foldl (fun v x => c.fnv x v) (fnvBytes acc h) := by
      intro ys
      induction ys with
      | nil => intro acc; rfl
      | cons y ys ih =>
        intro acc
        simp only [putAll, List.foldl_cons] at ih ⊢
        rw [ih (c.put y acc), c.fnv_law]
    rw [hfold]; congr 1; exact putNat_fnv xs.length b h

instance [c : Codec α] [Solid α] : Solid (List α) :=
  ⟨fun xs b => Nat.lt_of_lt_of_le (putNat_lt xs.length b) (putAll_grow xs (fun x _ => c.grow x) _).size_le⟩

instance option [c : Codec α] : Codec (Option α) where
  put
    | none, b => bool.put false b
    | some a, b => c.put a (bool.put true b)
  get s i := match bool.get s i with
    | some (false, j) => some (none, j)
    | some (true, j) => match c.get s j with
      | some (a, k) => some (some a, k)
      | none => none
    | none => none
  fits
    | none => True
    | some a => c.fits a
  grow
    | none, b => bool.grow false b
    | some a, b => (bool.grow true b).trans (c.grow a _)
  law
    | none, b, s, _, hs => by simp only [bool.law false b s trivial hs]
    | some a, b, s, hf, hs => by simp only [bool.law true b s trivial ((c.grow a _).trans hs), c.law a _ s hf hs]
  canon s i a j hi h := by
    split at h
    · next k hk =>
      simp only [Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      obtain ⟨_, h1, h2, h3⟩ := bool.canon s i false _ hi hk
      exact ⟨trivial, h1, h2, h3⟩
    · next k hk =>
      obtain ⟨_, h1, h2, h3⟩ := bool.canon s i true _ hi hk
      split at h
      · next a' k' ha =>
        simp only [Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        obtain ⟨hfa, h4, h5, h6⟩ := c.canon s k a' _ h2 ha
        exact ⟨hfa, by omega, h5, by simp only [h3, h6]⟩
      · cases h
    · cases h
  fnv
    | none, h => bool.fnv false h
    | some a, h => c.fnv a (bool.fnv true h)
  fnv_law
    | none, b, h => bool.fnv_law false b h
    | some a, b, h => by rw [c.fnv_law, bool.fnv_law]

instance [c : Codec α] : Solid (Option α) := ⟨fun
  | none, b => Solid.pos false b
  | some a, b => Nat.lt_of_lt_of_le (Solid.pos true b) (c.grow a _).size_le⟩

/-- One byte for the value most things have. -/
@[expose, reducible] def orDefault [DecidableEq α] (d : α) (c : Codec α) : Codec α :=
  via (option (c := c)) (fun a => if a = d then none else some a)
    (fun | none => some d | some a => if a = d then none else some a)
    (by intro a; by_cases h : a = d <;> simp [h])
    (by intro b a h; cases b with
        | none => cases h; simp
        | some b => simp only [] at h; split at h <;> cases h; simp_all)

/-- An enumeration, by the place of a value in the list of all of them. -/
@[expose, reducible] def enum (all : List α) (place : α → Nat) (h : ∀ a, all[place a]? = some a)
    (h' : ∀ i, ∀ hi : i < all.length, place all[i] = i) : Codec α :=
  via nat place (all[·]?) h (by intro i a e; obtain ⟨hi, rfl⟩ := List.getElem?_eq_some_iff.1 e; exact h' i hi)

/-! ## Whole messages -/

/-- A value alone, as the body of an event is. -/
@[expose] def alone [c : Codec α] (a : α) : ByteArray := c.put a .empty

/-- The value `s` is, with nothing after it. -/
@[expose] def whole? [c : Codec α] (s : ByteArray) : Option α :=
  match c.get s 0 with
  | some (a, j) => if j = s.size then some a else none
  | none => none

theorem whole?_alone [c : Codec α] (a : α) (hf : c.fits a) : whole? (alone a) = some a := by
  have := c.law a .empty (alone a) hf (.refl _)
  rw [ByteArray.size_empty] at this
  simp only [whole?, this]; simp [alone]

theorem alone_of_whole? [c : Codec α] {s : ByteArray} {a : α} (h : whole? s = some a) : c.fits a ∧ alone a = s := by
  unfold whole? at h
  split at h
  · next a' j hg =>
    split at h <;> cases h
    next hj =>
    obtain ⟨hf, _, _, e⟩ := c.canon s 0 a j (by omega) hg
    rw [ByteArray.extract_same, hj, ByteArray.extract_zero_size] at e; exact ⟨hf, e⟩
  · cases h

theorem whole?_iff [c : Codec α] {s : ByteArray} {a : α} : whole? s = some a ↔ c.fits a ∧ s = alone a :=
  ⟨fun h => let ⟨hf, e⟩ := alone_of_whole? h; ⟨hf, e.symm⟩, fun ⟨hf, h⟩ => h ▸ whole?_alone a hf⟩

end Codec

end LN
