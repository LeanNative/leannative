module
prelude

public import LN.Core.Check
meta import Init

/-!
Wires compared, sent and hashed, for every schema.

A message is a version byte, then the value. The numbers on the wire (`Codec`) are places in the schema's lists, so
both ends must be built from the same schema; `wireVersion` changes with the format, not with the kinds.

`Tree.encode` and `Tree.decode` are inverse on the trees that keep the rules of `LN.Core.Check`, and `decode` gives
no other: `decode_eq_some`. A tree has one encoding, so equal bytes and equal trees are the same thing.
-/

public section

namespace LN

@[expose] def wireVersion : UInt8 := 1

/-! ## Events -/

instance stepCodec : Codec Step :=
  .via (inferInstanceAs (Codec (Bool × (String × Nat))))
    (fun | .id s => (true, s, 0) | .at i => (false, "", i))
    (fun | (true, s, 0) => some (.id s) | (false, "", i) => some (.at i) | _ => none)
    (by intro a; cases a <;> rfl)
    (by intro b a h; split at h <;> cases h <;> rfl)

instance : Codec.Solid Step := .via (β := Bool × (String × Nat)) _ fun _ _ => rfl

instance eventCodec : Codec Event :=
  .of (β := Nat × Path × Nat × Nat × ByteArray) (fun e => (e.frame, e.path, e.kind, e.slot, e.body))
    (fun (frame, path, kind, slot, body) => { frame, path, kind, slot, body }) (fun _ => rfl) (fun _ => rfl)

@[expose] def Event.encode (e : Event) : ByteArray := Codec.alone (wireVersion, e)

/-- None for another version, a number that is not in its shortest form, and a message cut short or with bytes after
it. The value stays raw: its node reads it (`Schema.read`). -/
@[expose] def Event.decode (b : ByteArray) : Option Event := match Codec.whole? (α := UInt8 × Event) b with
  | some (v, e) => if v = wireVersion then some e else none
  | none => none

theorem Event.decode_encode (e : Event) (hf : eventCodec.fits e) : decode e.encode = some e := by
  have h : Codec.whole? (α := UInt8 × Event) (Codec.alone (wireVersion, e)) = some (wireVersion, e) :=
    Codec.whole?_alone (wireVersion, e) ⟨trivial, hf⟩
  simp [decode, encode, h]

theorem Event.decode_eq_some {b : ByteArray} {e : Event} :
    decode b = some e ↔ eventCodec.fits e ∧ b = e.encode := by
  refine ⟨fun h => ?_, fun ⟨hf, h⟩ => h ▸ decode_encode e hf⟩
  unfold decode at h; split at h
  · next v e' he =>
    split at h <;> cases h
    next hv => subst hv; obtain ⟨⟨_, hf⟩, heq⟩ := Codec.whole?_iff.1 he; exact ⟨hf, heq⟩
  · cases h

namespace Tree

variable {σ : Schema} [Schema.Data σ]

/-! ## Equality -/

@[expose, inline] def sameHere {k k' : σ.Kind} (hk : k = k') (p : σ.Props k) (p' : σ.Props k') (h : σ.Slot k → Bool)
    (h' : σ.Slot k' → Bool) : Bool :=
  match k', hk, p', h' with
  | _, rfl, p', h' => decide (p = p') && decide (h = h')

mutual
/-- Whether two wires are the same. Written for its stack: over siblings it is a loop. -/
@[expose] def same : (a b : Wire σ) → Bool
  | node k i d p h cs, node k' i' d' p' h' cs' =>
    if hk : k = k' then
      sameHere hk p p' h h' && decide (i = i') && decide (d = d') && sameAll cs cs'
    else false
@[expose] def sameAll : (as bs : List (Wire σ)) → Bool
  | [], [] => true
  | a :: as, b :: bs => same a b && sameAll as bs
  | _, _ => false
end

mutual
theorem same_iff : ∀ a b : Wire σ, same a b = true ↔ a = b
  | node k i d p h cs, node k' i' d' p' h' cs' => by
    rw [same]
    split
    · next hk =>
      subst hk
      simp only [sameHere, Bool.and_eq_true, decide_eq_true_eq, sameAll_iff cs cs']
      constructor
      · rintro ⟨⟨⟨⟨rfl, rfl⟩, rfl⟩, rfl⟩, rfl⟩; rfl
      · intro h; cases h; exact ⟨⟨⟨⟨rfl, rfl⟩, rfl⟩, rfl⟩, rfl⟩
    · next hk => exact iff_of_false nofun fun h => by cases h; exact hk rfl
theorem sameAll_iff : ∀ as bs : List (Wire σ), sameAll as bs = true ↔ as = bs
  | [], [] => by simp [sameAll]
  | a :: as, b :: bs => by rw [sameAll, Bool.and_eq_true, same_iff a b, sameAll_iff as bs]; simp
  | [], _ :: _ => by simp [sameAll]
  | _ :: _, [] => by simp [sameAll]
end

instance wireEq : DecidableEq (Wire σ) := fun a b => decidable_of_iff _ (same_iff a b)

/-! ## Bytes -/

/-- A node without its children. -/
abbrev Head (σ : Schema) := (k : σ.Kind) × Option String × σ.Decor × σ.Props k × (σ.Slot k → Bool)

@[expose] def head : Wire σ → Head σ | node k i d p h _ => ⟨k, i, d, p, h⟩

instance headCodec : Codec (Head σ) := inferInstance
instance : Codec.Solid (Head σ) := inferInstance

@[expose] def putHead (h : Head σ) (b : ByteArray) : ByteArray := headCodec.put h b

/-- `putHead` compiled without making the codec of each node's kind first. -/
@[expose] def putHeadNow : Head σ → ByteArray → ByteArray
  | ⟨k, i, d, p, h⟩, b => (Schema.slotsCodec k).put h <| (Schema.Data.propsCodec k).put p <|
    Schema.Data.decorCodec.put d <| Codec.option.put i <| Codec.nat.put (σ.kindNo k) b

@[csimp] theorem putHead_eq_now : @putHead = @putHeadNow := by
  funext σ _ ⟨k, i, d, p, h⟩ b; rfl

mutual
/-- A node, the number of its children, then each of them. -/
@[expose] def put : Wire σ → ByteArray → ByteArray
  | node k i d p h cs, b => putKids cs (Codec.nat.put cs.length (putHead ⟨k, i, d, p, h⟩ b))
@[expose] def putKids : List (Wire σ) → ByteArray → ByteArray
  | [], b => b
  | c :: cs, b => putKids cs (put c b)
end

/-- A node less than `depth` levels deep. -/
@[expose] def get (s : ByteArray) : (depth i : Nat) → Option (Wire σ × Nat)
  | 0, _ => none
  | depth + 1, i => match headCodec.get s i with
    | some ((⟨k, i, d, p, h⟩ : Head σ), j) => match Codec.nat.get s j with
      | some (n, j) => if n ≤ s.size - j then match Codec.getAll (fun s => get s depth) s n j with
          | some (cs, j) => some (node k i d p h cs, j)
          | none => none
        else none
      | none => none
    | none => none

theorem putKids_eq : ∀ (cs : List (Wire σ)) b, putKids cs b = Codec.putAll put cs b
  | [], _ => rfl
  | c :: cs, b => by rw [putKids, putKids_eq cs]; rfl

theorem put_grow : ∀ (t : Wire σ) b, Starts b (put t b)
  | node k i d p h cs, b => by
    rw [put, putKids_eq, putHead]
    exact (headCodec.grow _ b).trans <| (Codec.nat.grow _ _).trans <| Codec.putAll_grow cs (fun c _ => put_grow c) _

theorem put_pos (t : Wire σ) (b : ByteArray) : b.size < (put t b).size := by
  cases t with | node k i d p h cs =>
  rw [put, putKids_eq, putHead]
  exact Nat.lt_of_lt_of_le (Codec.Solid.pos (⟨k, i, d, p, h⟩ : Head σ) b) <|
    ((Codec.nat.grow _ _).trans <| Codec.putAll_grow cs (fun c _ => put_grow c) _).size_le

mutual
/-- Every varint in `t` fits within `Codec.maxVarintBytes`. -/
@[expose] def Fits : Wire σ → Prop
  | node k i d p h cs => headCodec.fits ⟨k, i, d, p, h⟩ ∧ cs.length < Codec.maxVarint ∧ FitsAll cs
@[expose] def FitsAll : List (Wire σ) → Prop
  | [] => True
  | c :: cs => Fits c ∧ FitsAll cs
end

theorem fitsAll_iff : ∀ cs : List (Wire σ), FitsAll cs ↔ ∀ c ∈ cs, Fits c
  | [] => by simp [FitsAll]
  | c :: cs => by simp [FitsAll, fitsAll_iff cs]

theorem get_put : ∀ {depth : Nat} (t : Wire σ), t.Within depth → t.Fits → ∀ b s : ByteArray, Starts (put t b) s →
    get s depth b.size = some (t, (put t b).size)
  | 0, t, hd, _, _, _, _ => absurd (hd [] t rfl).1 (by simp)
  | depth + 1, node k i d p h cs, hd, hf, b, s, hs => by
    rw [put, putKids_eq, putHead] at hs ⊢
    obtain ⟨hfh, hflen, hfcs⟩ := hf
    rw [fitsAll_iff] at hfcs
    have g := Codec.putAll_grow cs (fun c _ => put_grow c)
      (Codec.nat.put cs.length (headCodec.put (⟨k, i, d, p, h⟩ : Head σ) b))
    have h1 := headCodec.law _ b s hfh ((Codec.nat.grow _ _).trans (g.trans hs))
    have h2 := Codec.nat.law cs.length _ s hflen (g.trans hs)
    have h3 := Codec.getAll_putAll (get := fun s => get s depth) cs (fun c _ => put_grow c) _ s
      (fun c hc b' _ hs' => get_put c ((within_succ.1 hd).2 c hc) (hfcs c hc) b' s hs') hs
    have h4 := Codec.putAll_length (put := put) cs (fun c _ => put_pos c)
      (Codec.nat.put cs.length (headCodec.put (⟨k, i, d, p, h⟩ : Head σ) b))
    have h5 := hs.size_le
    simp only [get, h1, h2, h3]
    rw [ite_eq_left (by omega)]

theorem get_canon {s : ByteArray} : ∀ {depth i : Nat} {t : Wire σ} {j : Nat}, i ≤ s.size →
    get s depth i = some (t, j) → t.Fits ∧ i ≤ j ∧ j ≤ s.size ∧ put t (s.extract 0 i) = s.extract 0 j
  | 0, _, _, _, _, h => by cases h
  | depth + 1, i, t, j, hi, h => by
    rw [get] at h
    split at h
    · next k id d p on j1 h1 =>
      split at h
      · next n j2 h2 =>
        split at h
        · split at h
          · next cs j3 h3 =>
            cases h
            obtain ⟨hfh, a1, a2, a3⟩ := headCodec.canon s i _ _ hi h1
            obtain ⟨hfn, b1, b2, b3⟩ := Codec.nat.canon s j1 n j2 a2 h2
            obtain ⟨hfcs, c1, c2, c3, c4⟩ := Codec.getAll_canon (put := put) (get := fun s => get s depth)
              (fun i a j hi h => get_canon hi h) n j2 cs j b2 h3
            refine ⟨⟨hfh, c1 ▸ hfn, (fitsAll_iff cs).2 hfcs⟩, by omega, c3, ?_⟩
            rw [put, putKids_eq, putHead, a3, c1, b3, c4]
          · cases h
        · cases h
      · cases h
    · cases h

/-- `t` as a message. -/
@[expose] def encode (t : Wire σ) : ByteArray := put t (Codec.byte.put wireVersion .empty)

/-- None for another version, bytes that `encode` never writes, and a tree that breaks a rule. -/
@[expose] def decode (b : ByteArray) : Option (Wire σ) := match Codec.byte.get b 0 with
  | some (v, i) => if v = wireVersion then match get b maxDepth i with
      | some (t, j) => if j = b.size ∧ t.fault? = none then some t else none
      | none => none
    else none
  | none => none

theorem decode_encode {t : Wire σ} (h : t.Valid) (hf : t.Fits) : decode t.encode = some t := by
  have h1 := Codec.byte.law wireVersion .empty (encode t) trivial (put_grow t _)
  have h2 := get_put t h.nodes hf (Codec.byte.put wireVersion .empty) (encode t) (.refl _)
  rw [ByteArray.size_empty] at h1
  simp only [decode, h1, h2, ite_true, fault?_none.2 h]
  simp [encode]

/-- `decode` gives exactly the valid trees whose varints fit, each from its own encoding. -/
theorem decode_eq_some {b : ByteArray} {t : Wire σ} : decode b = some t ↔ t.Valid ∧ t.Fits ∧ b = t.encode := by
  refine ⟨fun h => ?_, fun ⟨h, hf, e⟩ => e ▸ decode_encode h hf⟩
  unfold decode at h
  split at h
  · next v i hv =>
    split at h
    · next hv' =>
      split at h
      · next t' j ht =>
        split at h <;> cases h
        next hj =>
        obtain ⟨rfl, hf⟩ := hj
        obtain ⟨_, _, a2, a3⟩ := Codec.byte.canon b 0 v i (by omega) hv
        obtain ⟨hft, _, _, b3⟩ := get_canon a2 ht
        refine ⟨fault?_none.1 hf, hft, ?_⟩
        rw [ByteArray.extract_zero_size, ← a3, ByteArray.extract_same, hv'] at b3
        exact b3.symm
      · cases h
    · cases h
  · cases h

/-! ## A hash of the structure

Equal wires have equal hashes; equal hashes prove nothing, they make a difference unlikely to be missed. The hash is
of the bytes above, so a host written in another language can compute it: for a node, FNV-1a over the bytes that
stand before the number of its children, then for each child `mix` with the child's hash. -/

@[expose] def fnv (h : UInt64) (x : UInt8) : UInt64 := (h ^^^ x.toUInt64) * 0x100000001b3

/-- `fnv` over `left` bytes from place `i`. A loop of its own, because `ByteArray.foldl` would box each number. -/
@[expose] def fnvFrom (b : ByteArray) : (left i : Nat) → UInt64 → UInt64
  | 0, _, h => h
  | left + 1, i, h => if hi : i < b.size then fnvFrom b left (i + 1) (fnv h b[i]) else h

@[expose] def mix (h x : UInt64) : UInt64 :=
  let z := (h ^^^ x) * 0x9e3779b97f4a7c15
  z ^^^ (z >>> 32)

@[expose] def headHash (t : Wire σ) : UInt64 :=
  let b := putHead t.head (.emptyWithCapacity 64)
  fnvFrom b b.size 0 0xcbf29ce484222325

mutual
@[expose] def hash : Wire σ → UInt64
  | node k i d p h cs => hashKids cs (headHash (node k i d p h []))
@[expose] def hashKids : List (Wire σ) → UInt64 → UInt64
  | [], h => h
  | c :: cs, h => hashKids cs (mix h (hash c))
end

instance : Hashable (Wire σ) := ⟨hash⟩

end Tree

end LN
