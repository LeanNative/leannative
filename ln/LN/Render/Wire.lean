module
prelude

public import LN.Render.Patch
meta import Init

/-!
Canonical binary wire codec for `Patch σ` and `List (Patch σ)`.

Wire layout for a single `Patch σ` (tag byte followed by canonical `Codec` fields):
- `0`: `replaceRoot (tree : Wire σ)` -> `[0, Wire]`
- `1`: `updateDecor (path : List Nat) (decor : σ.Decor)` -> `[1, List Nat, Decor]`
- `2`: `updateProps (path : List Nat) (kind : σ.Kind) (props : σ.Props kind)` -> `[2, List Nat, kindNo, Props]`
- `3`: `updateSlots (path : List Nat) (kind : σ.Kind) (on : σ.Slot kind → Bool)` -> `[3, List Nat, kindNo, Slots]`
- `4`: `insertChild (path : List Nat) (index : Nat) (child : Wire σ)` -> `[4, List Nat, Nat, Wire]`
- `5`: `removeChild (path : List Nat) (index : Nat)` -> `[5, List Nat, Nat]`
- `6`: `moveChild (path : List Nat) (fromIdx toIdx : Nat)` -> `[6, List Nat, Nat, Nat]`

Whole messages (`Patch.encode`, `Patch.encodeList`) are prefixed with `patchWireVersion = 1`.
-/

public section

namespace LN.Render

open LN

/-- Wire format version byte for patch messages. -/
@[expose] def patchWireVersion : UInt8 := 1

section
variable {σ : Schema} [Schema.Data σ]

/-! ## Canonical `Codec (Wire σ)` bounded by `maxDepth` -/

/-- A `Wire σ` is strictly less than `d` levels deep (the depth check required by `Tree.get`). -/
@[expose] def DepthWithin : Nat → Wire σ → Prop
  | 0, _ => False
  | d + 1, .node _ _ _ _ _ cs => ∀ c ∈ cs, DepthWithin d c

omit [Schema.Data σ] in
theorem depthWithin_of_within {d : Nat} : ∀ {t : Wire σ}, t.Within d → DepthWithin d t := by
  induction d with
  | zero => intro t hw; exact absurd (hw [] t rfl).1 (by simp)
  | succ d ih =>
    intro t hw
    cases t with | node k i dep p h cs =>
    intro c hc
    exact ih ((Tree.within_succ.1 hw).2 c hc)

theorem get_put_depth : ∀ {depth : Nat} (t : Wire σ), DepthWithin depth t → t.Fits →
    ∀ b s : ByteArray, Starts (Tree.put t b) s →
      Tree.get s depth b.size = some (t, (Tree.put t b).size)
  | 0, _, hd, _, _, _, _ => False.elim hd
  | depth + 1, .node k i d p h cs, hd, hf, b, s, hs => by
    rw [Tree.put, Tree.putKids_eq, Tree.putHead] at hs ⊢
    obtain ⟨hfh, hflen, hfcs⟩ := hf
    rw [Tree.fitsAll_iff] at hfcs
    have g := Codec.putAll_grow cs (fun c _ => Tree.put_grow c)
      (Codec.nat.put cs.length (Tree.headCodec.put (⟨k, i, d, p, h⟩ : Tree.Head σ) b))
    have h1 := Tree.headCodec.law _ b s hfh ((Codec.nat.grow _ _).trans (g.trans hs))
    have h2 := Codec.nat.law cs.length _ s hflen (g.trans hs)
    have h3 := Codec.getAll_putAll (get := fun s => Tree.get s depth) cs (fun c _ => Tree.put_grow c) _ s
      (fun c hc b' _ hs' => get_put_depth c (hd c hc) (hfcs c hc) b' s hs') hs
    have h4 := Codec.putAll_length (put := Tree.put) cs (fun c _ => Tree.put_pos c)
      (Codec.nat.put cs.length (Tree.headCodec.put (⟨k, i, d, p, h⟩ : Tree.Head σ) b))
    have h5 := hs.size_le
    simp only [Tree.get, Tree.getHead, h1, h2, h3]
    rw [ite_eq_left (by omega)]

theorem get_depthWithin {s : ByteArray} : ∀ {depth i : Nat} {t : Wire σ} {j : Nat},
    Tree.get s depth i = some (t, j) → DepthWithin depth t
  | 0, _, _, _, h => by cases h
  | depth + 1, i, t, j, h => by
    rw [Tree.get, Tree.getHead] at h
    split at h
    · split at h
      · split at h
        · split at h
          · next cs j3 h3 =>
            cases h
            intro c hc
            -- extract `c` from `Codec.getAll`
            have hmem : ∀ n idx xs k', Codec.getAll (fun s => Tree.get (σ := σ) s depth) s n idx = some (xs, k') →
                ∀ x ∈ xs, DepthWithin depth x := by
              intro n
              induction n with
              | zero => intro _ _ _ hg x hx; cases hg; cases hx
              | succ n ih =>
                intro idx xs k' hg x hx
                rw [Codec.getAll] at hg
                split at hg
                · cases hg
                · next y j' hy =>
                  split at hg
                  · next ys k2 hys =>
                    cases hg
                    rcases List.mem_cons.1 hx with rfl | hx'
                    · exact get_depthWithin hy
                    · exact ih j' ys k' hys x hx'
                  · cases hg
            exact hmem _ _ _ _ h3 c hc
          · cases h
        · cases h
      · cases h
    · cases h

/-- Canonical `Codec (Wire σ)` encoding a node without the outer message version byte. -/
instance wireCodec : Codec (Wire σ) where
  put := Tree.put
  get s i := Tree.get s maxDepth i
  fits t := DepthWithin maxDepth t ∧ t.Fits
  grow := Tree.put_grow
  law t b s hf hs := get_put_depth t hf.1 hf.2 b s hs
  canon _ _ _ _ hi h :=
    let ⟨hft, h1, h2, h3⟩ := Tree.get_canon hi h
    ⟨⟨get_depthWithin h, hft⟩, h1, h2, h3⟩
  fnv := Tree.fnvWire
  fnv_law := Tree.fnvWire_law

instance : Codec.Solid (Wire σ) := ⟨Tree.put_pos⟩

/-! ## Canonical `Codec (Patch σ)` -/

@[expose] def putPatch : Patch σ → ByteArray → ByteArray
  | .replaceRoot t, b => wireCodec.put t (Codec.byte.put 0 b)
  | .updateDecor path d, b =>
    Schema.Data.decorCodec.put d (Codec.list.put path (Codec.byte.put 1 b))
  | .updateProps path k p, b =>
    (Codec.sigma (β := σ.Props)).put ⟨k, p⟩ (Codec.list.put path (Codec.byte.put 2 b))
  | .updateSlots path k h, b =>
    (Codec.sigma (β := fun k => σ.Slot k → Bool)).put ⟨k, h⟩ (Codec.list.put path (Codec.byte.put 3 b))
  | .insertChild path idx c, b =>
    wireCodec.put c (Codec.nat.put idx (Codec.list.put path (Codec.byte.put 4 b)))
  | .removeChild path idx, b =>
    Codec.nat.put idx (Codec.list.put path (Codec.byte.put 5 b))
  | .moveChild path fromIdx toIdx, b =>
    Codec.nat.put toIdx (Codec.nat.put fromIdx (Codec.list.put path (Codec.byte.put 6 b)))

@[expose] def getPatch (s : ByteArray) (i : Nat) : Option (Patch σ × Nat) :=
  match Codec.byte.get s i with
  | none => none
  | some (0, j) =>
    match wireCodec.get s j with
    | some (t, k) => some (.replaceRoot t, k)
    | none => none
  | some (1, j) =>
    match (Codec.list (α := Nat)).get s j with
    | some (path, k) =>
      match Schema.Data.decorCodec.get s k with
      | some (d, m) => some (.updateDecor path d, m)
      | none => none
    | none => none
  | some (2, j) =>
    match (Codec.list (α := Nat)).get s j with
    | some (path, k) =>
      match (Codec.sigma (β := σ.Props)).get s k with
      | some (⟨kind, props⟩, m) => some (.updateProps path kind props, m)
      | none => none
    | none => none
  | some (3, j) =>
    match (Codec.list (α := Nat)).get s j with
    | some (path, k) =>
      match (Codec.sigma (β := fun k => σ.Slot k → Bool)).get s k with
      | some (⟨kind, on⟩, m) => some (.updateSlots path kind on, m)
      | none => none
    | none => none
  | some (4, j) =>
    match (Codec.list (α := Nat)).get s j with
    | some (path, k) =>
      match Codec.nat.get s k with
      | some (idx, m) =>
        match wireCodec.get s m with
        | some (c, n) => some (.insertChild path idx c, n)
        | none => none
      | none => none
    | none => none
  | some (5, j) =>
    match (Codec.list (α := Nat)).get s j with
    | some (path, k) =>
      match Codec.nat.get s k with
      | some (idx, m) => some (.removeChild path idx, m)
      | none => none
    | none => none
  | some (6, j) =>
    match (Codec.list (α := Nat)).get s j with
    | some (path, k) =>
      match Codec.nat.get s k with
      | some (fromIdx, m) =>
        match Codec.nat.get s m with
        | some (toIdx, n) => some (.moveChild path fromIdx toIdx, n)
        | none => none
      | none => none
    | none => none
  | some (_, _) => none

@[expose] def fitsPatch : Patch σ → Prop
  | .replaceRoot t => wireCodec.fits t
  | .updateDecor path d => Codec.list.fits path ∧ Schema.Data.decorCodec.fits d
  | .updateProps path k p => Codec.list.fits path ∧ (Codec.sigma (β := σ.Props)).fits ⟨k, p⟩
  | .updateSlots path k h => Codec.list.fits path ∧ (Codec.sigma (β := fun k => σ.Slot k → Bool)).fits ⟨k, h⟩
  | .insertChild path idx c => Codec.list.fits path ∧ Codec.nat.fits idx ∧ wireCodec.fits c
  | .removeChild path idx => Codec.list.fits path ∧ Codec.nat.fits idx
  | .moveChild path fromIdx toIdx => Codec.list.fits path ∧ Codec.nat.fits fromIdx ∧ Codec.nat.fits toIdx

@[expose] def fnvPatch : Patch σ → UInt64 → UInt64
  | .replaceRoot t, h => wireCodec.fnv t (Codec.byte.fnv 0 h)
  | .updateDecor path d, h =>
    Schema.Data.decorCodec.fnv d (Codec.list.fnv path (Codec.byte.fnv 1 h))
  | .updateProps path k p, h =>
    (Codec.sigma (β := σ.Props)).fnv ⟨k, p⟩ (Codec.list.fnv path (Codec.byte.fnv 2 h))
  | .updateSlots path k on, h =>
    (Codec.sigma (β := fun k => σ.Slot k → Bool)).fnv ⟨k, on⟩ (Codec.list.fnv path (Codec.byte.fnv 3 h))
  | .insertChild path idx c, h =>
    wireCodec.fnv c (Codec.nat.fnv idx (Codec.list.fnv path (Codec.byte.fnv 4 h)))
  | .removeChild path idx, h =>
    Codec.nat.fnv idx (Codec.list.fnv path (Codec.byte.fnv 5 h))
  | .moveChild path fromIdx toIdx, h =>
    Codec.nat.fnv toIdx (Codec.nat.fnv fromIdx (Codec.list.fnv path (Codec.byte.fnv 6 h)))

instance patchCodec : Codec (Patch σ) where
  put := putPatch
  get := getPatch
  fits := fitsPatch
  grow p b := by
    cases p with
    | replaceRoot t => exact (Codec.byte.grow 0 b).trans (wireCodec.grow t _)
    | updateDecor path d =>
      exact (Codec.byte.grow 1 b).trans ((Codec.list.grow path _).trans (Schema.Data.decorCodec.grow d _))
    | updateProps path k p =>
      exact (Codec.byte.grow 2 b).trans ((Codec.list.grow path _).trans ((Codec.sigma (β := σ.Props)).grow ⟨k, p⟩ _))
    | updateSlots path k h =>
      exact (Codec.byte.grow 3 b).trans ((Codec.list.grow path _).trans ((Codec.sigma (β := fun k => σ.Slot k → Bool)).grow ⟨k, h⟩ _))
    | insertChild path idx c =>
      exact (Codec.byte.grow 4 b).trans ((Codec.list.grow path _).trans ((Codec.nat.grow idx _).trans (wireCodec.grow c _)))
    | removeChild path idx =>
      exact (Codec.byte.grow 5 b).trans ((Codec.list.grow path _).trans (Codec.nat.grow idx _))
    | moveChild path f t =>
      exact (Codec.byte.grow 6 b).trans ((Codec.list.grow path _).trans ((Codec.nat.grow f _).trans (Codec.nat.grow t _)))
  law p b s hf hs := by
    cases p with
    | replaceRoot t =>
      simp only [putPatch, getPatch, fitsPatch] at hf hs ⊢
      have h1 := Codec.byte.law 0 b s trivial ((wireCodec.grow t _).trans hs)
      have h2 := wireCodec.law t _ s hf hs
      simp [h1, h2]
    | updateDecor path d =>
      simp only [putPatch, getPatch, fitsPatch] at hf hs ⊢
      have h1 := Codec.byte.law 1 b s trivial ((Codec.list.grow path _).trans ((Schema.Data.decorCodec.grow d _).trans hs))
      have h2 := Codec.list.law path _ s hf.1 ((Schema.Data.decorCodec.grow d _).trans hs)
      have h3 := Schema.Data.decorCodec.law d _ s hf.2 hs
      simp [h1, h2, h3]
    | updateProps path k pr =>
      simp only [putPatch, getPatch, fitsPatch] at hf hs ⊢
      have h1 := Codec.byte.law 2 b s trivial ((Codec.list.grow path _).trans (((Codec.sigma (β := σ.Props)).grow ⟨k, pr⟩ _).trans hs))
      have h2 := Codec.list.law path _ s hf.1 (((Codec.sigma (β := σ.Props)).grow ⟨k, pr⟩ _).trans hs)
      have h3 := (Codec.sigma (β := σ.Props)).law ⟨k, pr⟩ _ s hf.2 hs
      simp [h1, h2, h3]
    | updateSlots path k on =>
      simp only [putPatch, getPatch, fitsPatch] at hf hs ⊢
      have h1 := Codec.byte.law 3 b s trivial ((Codec.list.grow path _).trans (((Codec.sigma (β := fun k => σ.Slot k → Bool)).grow ⟨k, on⟩ _).trans hs))
      have h2 := Codec.list.law path _ s hf.1 (((Codec.sigma (β := fun k => σ.Slot k → Bool)).grow ⟨k, on⟩ _).trans hs)
      have h3 := (Codec.sigma (β := fun k => σ.Slot k → Bool)).law ⟨k, on⟩ _ s hf.2 hs
      simp [h1, h2, h3]
    | insertChild path idx c =>
      simp only [putPatch, getPatch, fitsPatch] at hf hs ⊢
      have h1 := Codec.byte.law 4 b s trivial ((Codec.list.grow path _).trans ((Codec.nat.grow idx _).trans ((wireCodec.grow c _).trans hs)))
      have h2 := Codec.list.law path _ s hf.1 ((Codec.nat.grow idx _).trans ((wireCodec.grow c _).trans hs))
      have h3 := Codec.nat.law idx _ s hf.2.1 ((wireCodec.grow c _).trans hs)
      have h4 := wireCodec.law c _ s hf.2.2 hs
      simp [h1, h2, h3, h4]
    | removeChild path idx =>
      simp only [putPatch, getPatch, fitsPatch] at hf hs ⊢
      have h1 := Codec.byte.law 5 b s trivial ((Codec.list.grow path _).trans ((Codec.nat.grow idx _).trans hs))
      have h2 := Codec.list.law path _ s hf.1 ((Codec.nat.grow idx _).trans hs)
      have h3 := Codec.nat.law idx _ s hf.2 hs
      simp [h1, h2, h3]
    | moveChild path f t =>
      simp only [putPatch, getPatch, fitsPatch] at hf hs ⊢
      have h1 := Codec.byte.law 6 b s trivial ((Codec.list.grow path _).trans ((Codec.nat.grow f _).trans ((Codec.nat.grow t _).trans hs)))
      have h2 := Codec.list.law path _ s hf.1 ((Codec.nat.grow f _).trans ((Codec.nat.grow t _).trans hs))
      have h3 := Codec.nat.law f _ s hf.2.1 ((Codec.nat.grow t _).trans hs)
      have h4 := Codec.nat.law t _ s hf.2.2 hs
      simp [h1, h2, h3, h4]
  canon s i p j hi hg := by
    unfold getPatch at hg
    split at hg
    · cases hg
    · next j1 hb =>
      obtain ⟨_, a1, a2, a3⟩ := Codec.byte.canon s i 0 j1 hi hb
      cases ht : (wireCodec (σ := σ)).get s j1 with
      | none => rw [ht] at hg; cases hg
      | some tk =>
        rcases tk with ⟨t, k⟩; rw [ht] at hg; cases hg
        obtain ⟨hft, b1, b2, b3⟩ := (wireCodec (σ := σ)).canon s j1 t j a2 ht
        exact ⟨hft, by omega, b2, by simp [putPatch, a3, b3]⟩
    · next j1 hb =>
      obtain ⟨_, a1, a2, a3⟩ := Codec.byte.canon s i 1 j1 hi hb
      cases hp : (Codec.list (α := Nat)).get s j1 with
      | none => rw [hp] at hg; cases hg
      | some pk =>
        rcases pk with ⟨path, k⟩; rw [hp] at hg; dsimp only at hg
        cases hd : (Schema.Data.decorCodec (σ := σ)).get s k with
        | none => rw [hd] at hg; cases hg
        | some dm =>
          rcases dm with ⟨d, m⟩; rw [hd] at hg; cases hg
          obtain ⟨hfp, b1, b2, b3⟩ := Codec.list.canon s j1 path k a2 hp
          obtain ⟨hfd, c1, c2, c3⟩ := Schema.Data.decorCodec.canon s k d j b2 hd
          exact ⟨⟨hfp, hfd⟩, by omega, c2, by simp [putPatch, a3, b3, c3]⟩
    · next j1 hb =>
      obtain ⟨_, a1, a2, a3⟩ := Codec.byte.canon s i 2 j1 hi hb
      cases hp : (Codec.list (α := Nat)).get s j1 with
      | none => rw [hp] at hg; cases hg
      | some pk =>
        rcases pk with ⟨path, k⟩; rw [hp] at hg; dsimp only at hg
        cases hpr : (Codec.sigma (β := σ.Props)).get s k with
        | none => rw [hpr] at hg; cases hg
        | some prm =>
          rcases prm with ⟨⟨kind, pr⟩, m⟩; rw [hpr] at hg; cases hg
          obtain ⟨hfp, b1, b2, b3⟩ := Codec.list.canon s j1 path k a2 hp
          obtain ⟨hfpr, c1, c2, c3⟩ := (Codec.sigma (β := σ.Props)).canon s k ⟨kind, pr⟩ j b2 hpr
          exact ⟨⟨hfp, hfpr⟩, by omega, c2, by simp [putPatch, a3, b3, c3]⟩
    · next j1 hb =>
      obtain ⟨_, a1, a2, a3⟩ := Codec.byte.canon s i 3 j1 hi hb
      cases hp : (Codec.list (α := Nat)).get s j1 with
      | none => rw [hp] at hg; cases hg
      | some pk =>
        rcases pk with ⟨path, k⟩; rw [hp] at hg; dsimp only at hg
        cases hon : (Codec.sigma (β := fun k => σ.Slot k → Bool)).get s k with
        | none => rw [hon] at hg; cases hg
        | some onm =>
          rcases onm with ⟨⟨kind, on⟩, m⟩; rw [hon] at hg; cases hg
          obtain ⟨hfp, b1, b2, b3⟩ := Codec.list.canon s j1 path k a2 hp
          obtain ⟨hfon, c1, c2, c3⟩ := (Codec.sigma (β := fun k => σ.Slot k → Bool)).canon s k ⟨kind, on⟩ j b2 hon
          exact ⟨⟨hfp, hfon⟩, by omega, c2, by simp [putPatch, a3, b3, c3]⟩
    · next j1 hb =>
      obtain ⟨_, a1, a2, a3⟩ := Codec.byte.canon s i 4 j1 hi hb
      cases hp : (Codec.list (α := Nat)).get s j1 with
      | none => rw [hp] at hg; cases hg
      | some pk =>
        rcases pk with ⟨path, k⟩; rw [hp] at hg; dsimp only at hg
        cases hidx : Codec.nat.get s k with
        | none => rw [hidx] at hg; cases hg
        | some im =>
          rcases im with ⟨idx, m⟩; rw [hidx] at hg; dsimp only at hg
          cases hc : (wireCodec (σ := σ)).get s m with
          | none => rw [hc] at hg; cases hg
          | some cn =>
            rcases cn with ⟨c, n⟩; rw [hc] at hg; cases hg
            obtain ⟨hfp, b1, b2, b3⟩ := Codec.list.canon s j1 path k a2 hp
            obtain ⟨hfi, c1, c2, c3⟩ := Codec.nat.canon s k idx m b2 hidx
            obtain ⟨hfc, d1, d2, d3⟩ := (wireCodec (σ := σ)).canon s m c j c2 hc
            exact ⟨⟨hfp, hfi, hfc⟩, by omega, d2, by simp [putPatch, a3, b3, c3, d3]⟩
    · next j1 hb =>
      obtain ⟨_, a1, a2, a3⟩ := Codec.byte.canon s i 5 j1 hi hb
      cases hp : (Codec.list (α := Nat)).get s j1 with
      | none => rw [hp] at hg; cases hg
      | some pk =>
        rcases pk with ⟨path, k⟩; rw [hp] at hg; dsimp only at hg
        cases hidx : Codec.nat.get s k with
        | none => rw [hidx] at hg; cases hg
        | some im =>
          rcases im with ⟨idx, m⟩; rw [hidx] at hg; cases hg
          obtain ⟨hfp, b1, b2, b3⟩ := Codec.list.canon s j1 path k a2 hp
          obtain ⟨hfi, c1, c2, c3⟩ := Codec.nat.canon s k idx j b2 hidx
          exact ⟨⟨hfp, hfi⟩, by omega, c2, by simp [putPatch, a3, b3, c3]⟩
    · next j1 hb =>
      obtain ⟨_, a1, a2, a3⟩ := Codec.byte.canon s i 6 j1 hi hb
      cases hp : (Codec.list (α := Nat)).get s j1 with
      | none => rw [hp] at hg; cases hg
      | some pk =>
        rcases pk with ⟨path, k⟩; rw [hp] at hg; dsimp only at hg
        cases hf : Codec.nat.get s k with
        | none => rw [hf] at hg; cases hg
        | some fm =>
          rcases fm with ⟨fromIdx, m⟩; rw [hf] at hg; dsimp only at hg
          cases ht : Codec.nat.get s m with
          | none => rw [ht] at hg; cases hg
          | some tn =>
            rcases tn with ⟨toIdx, n⟩; rw [ht] at hg; cases hg
            obtain ⟨hfp, b1, b2, b3⟩ := Codec.list.canon s j1 path k a2 hp
            obtain ⟨hff, c1, c2, c3⟩ := Codec.nat.canon s k fromIdx m b2 hf
            obtain ⟨hft, d1, d2, d3⟩ := Codec.nat.canon s m toIdx j c2 ht
            exact ⟨⟨hfp, hff, hft⟩, by omega, d2, by simp [putPatch, a3, b3, c3, d3]⟩
    · cases hg
  fnv := fnvPatch
  fnv_law p b h := by
    cases p with
    | replaceRoot t =>
      simp only [putPatch, fnvPatch]; rw [wireCodec.fnv_law, Codec.byte.fnv_law]
    | updateDecor path d =>
      simp only [putPatch, fnvPatch]; rw [Schema.Data.decorCodec.fnv_law, Codec.list.fnv_law, Codec.byte.fnv_law]
    | updateProps path k pr =>
      simp only [putPatch, fnvPatch]
      rw [(Codec.sigma (β := σ.Props)).fnv_law, Codec.list.fnv_law, Codec.byte.fnv_law]
    | updateSlots path k on =>
      simp only [putPatch, fnvPatch]
      rw [(Codec.sigma (β := fun k => σ.Slot k → Bool)).fnv_law, Codec.list.fnv_law, Codec.byte.fnv_law]
    | insertChild path idx c =>
      simp only [putPatch, fnvPatch]
      rw [wireCodec.fnv_law, Codec.nat.fnv_law, Codec.list.fnv_law, Codec.byte.fnv_law]
    | removeChild path idx =>
      simp only [putPatch, fnvPatch]; rw [Codec.nat.fnv_law, Codec.list.fnv_law, Codec.byte.fnv_law]
    | moveChild path f t =>
      simp only [putPatch, fnvPatch]
      rw [Codec.nat.fnv_law, Codec.nat.fnv_law, Codec.list.fnv_law, Codec.byte.fnv_law]

instance : Codec.Solid (Patch σ) := ⟨fun p b => by
  cases p with
  | replaceRoot t => exact Nat.lt_of_lt_of_le (Codec.Solid.pos (0 : UInt8) b) (wireCodec.grow t _).size_le
  | updateDecor path d =>
    exact Nat.lt_of_lt_of_le (Codec.Solid.pos (1 : UInt8) b)
      ((Codec.list.grow path _).trans (Schema.Data.decorCodec.grow d _)).size_le
  | updateProps path k pr =>
    exact Nat.lt_of_lt_of_le (Codec.Solid.pos (2 : UInt8) b)
      ((Codec.list.grow path _).trans ((Codec.sigma (β := σ.Props)).grow ⟨k, pr⟩ _)).size_le
  | updateSlots path k on =>
    exact Nat.lt_of_lt_of_le (Codec.Solid.pos (3 : UInt8) b)
      ((Codec.list.grow path _).trans ((Codec.sigma (β := fun k => σ.Slot k → Bool)).grow ⟨k, on⟩ _)).size_le
  | insertChild path idx c =>
    exact Nat.lt_of_lt_of_le (Codec.Solid.pos (4 : UInt8) b)
      ((Codec.list.grow path _).trans ((Codec.nat.grow idx _).trans (wireCodec.grow c _))).size_le
  | removeChild path idx =>
    exact Nat.lt_of_lt_of_le (Codec.Solid.pos (5 : UInt8) b)
      ((Codec.list.grow path _).trans (Codec.nat.grow idx _)).size_le
  | moveChild path f t =>
    exact Nat.lt_of_lt_of_le (Codec.Solid.pos (6 : UInt8) b)
      ((Codec.list.grow path _).trans ((Codec.nat.grow f _).trans (Codec.nat.grow t _))).size_le⟩

/-! ## Versioned whole-message encoders and decoders -/

@[expose] def Patch.encode (p : Patch σ) : ByteArray :=
  Codec.alone (patchWireVersion, p)

@[expose] def Patch.decode (b : ByteArray) : Option (Patch σ) :=
  match Codec.whole? (α := UInt8 × Patch σ) b with
  | some (v, p) => if v = patchWireVersion then some p else none
  | none => none

@[expose] def Patch.encodeList (ps : List (Patch σ)) : ByteArray :=
  Codec.alone (patchWireVersion, ps)

@[expose] def Patch.decodeList (b : ByteArray) : Option (List (Patch σ)) :=
  match Codec.whole? (α := UInt8 × List (Patch σ)) b with
  | some (v, ps) => if v = patchWireVersion then some ps else none
  | none => none

theorem Patch.decode_encode (p : Patch σ) (hf : patchCodec.fits p) :
    Patch.decode p.encode = some p := by
  have h : Codec.whole? (α := UInt8 × Patch σ) (Codec.alone (patchWireVersion, p)) = some (patchWireVersion, p) :=
    Codec.whole?_alone (patchWireVersion, p) ⟨trivial, hf⟩
  simp [Patch.decode, Patch.encode, h]

theorem Patch.decodeList_encodeList (ps : List (Patch σ)) (hf : Codec.list.fits ps) :
    Patch.decodeList (Patch.encodeList ps) = some ps := by
  have h : Codec.whole? (α := UInt8 × List (Patch σ)) (Codec.alone (patchWireVersion, ps)) =
      some (patchWireVersion, ps) :=
    Codec.whole?_alone (patchWireVersion, ps) ⟨trivial, hf⟩
  simp [Patch.decodeList, Patch.encodeList, h]

theorem Patch.decodeList_eq_some {b : ByteArray} {ps : List (Patch σ)} :
    Patch.decodeList b = some ps ↔ Codec.list.fits ps ∧ b = Patch.encodeList ps := by
  refine ⟨fun h => ?_, fun ⟨hf, h⟩ => h ▸ decodeList_encodeList ps hf⟩
  unfold Patch.decodeList at h
  split at h
  · next v ps' he =>
    split at h <;> cases h
    next hv =>
      subst hv
      obtain ⟨⟨_, hf⟩, heq⟩ := Codec.whole?_iff.1 he
      exact ⟨hf, heq⟩
  · cases h

end

end LN.Render
