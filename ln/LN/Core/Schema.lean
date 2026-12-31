module
prelude

public import LN.Core.Codec
meta import Init

/-!
What a UI language is. `Schema` lists the kinds of node, and for each its properties, its slots (the places for a
handler), what may stand below it and which nodes need an id. Everything in `LN.Core` is written once, for every
schema. `ui_schema` (`LN.Meta.UiSchema`) makes one from a declaration; the language apps use is in `LN.UI`.
-/

public section

namespace LN

/-- What an event of a slot is to the runtime.

- `act`: one deliberate thing, as a tap, a return key or a dismissal. It counts only when the control still means
  what it meant on the frame that was touched.
- `edit`: a control's new value, as typed text or a toggle. It is taken whenever its control is still there, so that
  no keystroke is lost; so a kind with such a slot needs an id. -/
inductive SlotClass where
  | act | edit
  deriving DecidableEq

structure Schema where
  Kind : Type
  /-- How a node looks and behaves beyond its kind. -/
  Decor : Type
  Props : Kind → Type
  Slot : Kind → Type
  /-- What an event of the slot carries. It may depend on the node's own properties. -/
  Payload : (k : Kind) → Props k → Slot k → Type
  /-- Every kind, in the order of their numbers on the wire. -/
  kinds : List Kind
  /-- A kind's number: its place in `kinds`. -/
  kindNo : Kind → Nat
  kinds_no : ∀ k, kinds[kindNo k]? = some k
  no_kinds : ∀ i, ∀ h : i < kinds.length, kindNo kinds[i] = i
  kindName : Kind → String
  /-- A kind's slots. An event names one by its place here. -/
  slots : (k : Kind) → List (Slot k)
  slots_complete : ∀ k s, s ∈ slots k
  slots_nodup : ∀ k, (slots k).Nodup
  slotClass : (k : Kind) → Slot k → SlotClass
  /-- `childRule k c`: a `c` may stand below a `k`. -/
  childRule : Kind → Kind → Bool
  /-- A node of this kind needs an id wherever it stands. -/
  named : Kind → Bool
  /-- The children of this kind are rows: each needs an id. -/
  rows : Kind → Bool

/-! ## Functions on a kind's slots, as lists of Booleans in the order of `slots` -/

/-- The Boolean listed for `s`. -/
@[expose] def pick {α : Type} [DecidableEq α] : List α → List Bool → α → Bool
  | a :: as, b :: bs, s => if a = s then b else pick as bs s
  | _, _, _ => false

theorem pick_map {α : Type} [DecidableEq α] (f : α → Bool) {s : α} : ∀ {l : List α}, s ∈ l → pick l (l.map f) s = f s
  | a :: as, h => by
    rw [List.map_cons, pick]
    split
    · next e => rw [e]
    · next e => exact pick_map f ((List.mem_cons.1 h).resolve_left fun h => e h.symm)

theorem map_pick {α : Type} [DecidableEq α] : ∀ {l : List α} {bs : List Bool}, l.Nodup → bs.length = l.length →
    l.map (pick l bs) = bs
  | [], [], _, _ => rfl
  | a :: as, b :: bs, hn, hl => by
    have hn := List.nodup_cons.1 hn
    simp only [List.map_cons, pick, ite_true]
    congr 1
    refine (List.map_congr_left fun s hs => ?_).trans (map_pick hn.2 (by simpa using hl))
    exact ite_eq_right fun e : a = s => hn.1 (e.symm ▸ hs)

/-- `f`, computed now: a function that holds nothing but Booleans. It is a subtype because the compiler would make a
function that returns a function compute only when that one is called, and it would then keep `f`. -/
def frozen {α : Type} [DecidableEq α] (l : List α) (h : ∀ s, s ∈ l) (f : α → Bool) : { g : α → Bool // g = f } :=
  let bs := l.map f
  ⟨pick l bs, funext fun s => pick_map f (h s)⟩

/-- Witness in `Type` that a slot's payload is `Unit`, so a kept frame can store the resulting message directly
instead of keeping a handler closure alive. -/
structure IsUnit (α : Type) : Type where
  eq : α = Unit

/-- What a schema's data must have for its trees to be compared, sent and read. `ui_schema` derives all of it. -/
class Schema.Data (σ : Schema) where
  kindEq : DecidableEq σ.Kind
  decorEq : DecidableEq σ.Decor
  propsEq : ∀ k, DecidableEq (σ.Props k)
  slotEq : ∀ k, DecidableEq (σ.Slot k)
  decorCodec : Codec σ.Decor
  propsCodec : ∀ k, Codec (σ.Props k)
  payloadCodec : ∀ k p s, Codec (σ.Payload k p s)
  /-- `f` computed now, so that what is returned keeps nothing that `f` holds alive. `ui_schema` gives functions that
  hold nothing at all. -/
  freeze : ∀ k (f : σ.Slot k → Bool), { g : σ.Slot k → Bool // g = f } :=
    fun k f => frozen (σ.slots k) (σ.slots_complete k) f
  /-- Witness that a slot's payload is `Unit`, when it is. `ui_schema` fills this for every `act` / `act?` without a
  payload type. -/
  isUnit : ∀ k p s, Option (IsUnit (σ.Payload k p s)) := fun _ _ _ => none

attribute [instance_reducible, instance] Schema.Data.kindEq Schema.Data.decorEq Schema.Data.propsEq Schema.Data.slotEq
  Schema.Data.decorCodec Schema.Data.propsCodec Schema.Data.payloadCodec

namespace Schema

variable (σ : Schema)

/-- A node of kind `k` needs an id wherever it stands: its kind says so, or it can be edited. -/
@[expose] def needsId (k : σ.Kind) : Bool := σ.named k || (σ.slots k).any (σ.slotClass k · = .edit)

theorem needsId_of_edit {k : σ.Kind} {s : σ.Slot k} (h : σ.slotClass k s = .edit) : σ.needsId k = true := by
  simp only [needsId, Bool.or_eq_true, List.any_eq_true, decide_eq_true_eq]
  exact .inr ⟨s, σ.slots_complete k s, h⟩

instance kindCodec : Codec σ.Kind := .enum σ.kinds σ.kindNo σ.kinds_no σ.no_kinds

instance : Codec.Solid σ.Kind := .via σ.kindNo fun _ _ => rfl

theorem kindNo_inj {k k' : σ.Kind} (h : σ.kindNo k = σ.kindNo k') : k = k' :=
  Option.some.inj <| by rw [← σ.kinds_no k, ← σ.kinds_no k', h]

/-! ## Events at a node: a slot's number and the value's bytes -/

section
variable {σ} [Schema.Data σ]

/-- The value's bytes, as a host sends them for this slot of a node with these properties. -/
@[expose] def write (k : σ.Kind) (p : σ.Props k) (s : σ.Slot k) (v : σ.Payload k p s) : ByteArray := Codec.alone v

/-- An event read at a node: which of its slots, and the value. The properties are the node's own, so a value they
rule out (an option that is not there) is refused, as is a slot it does not have or a byte too many. -/
@[expose] def read (k : σ.Kind) (p : σ.Props k) (slot : Nat) (body : ByteArray) :
    Option ((s : σ.Slot k) × σ.Payload k p s) :=
  match (σ.slots k)[slot]? with
  | some s => match Codec.whole? (α := σ.Payload k p s) body with
    | some v => some ⟨s, v⟩
    | none => none
  | none => none

theorem read_write {k : σ.Kind} {p : σ.Props k} {i : Nat} {s : σ.Slot k} (h : (σ.slots k)[i]? = some s)
    (v : σ.Payload k p s) (hf : (Schema.Data.payloadCodec k p s).fits v) : read k p i (write k p s v) = some ⟨s, v⟩ := by
  simp [read, h, write, Codec.whole?_alone _ hf]

/-- A value has one form: what was read is what `write` gives. -/
theorem read_eq_some {k : σ.Kind} {p : σ.Props k} {i : Nat} {b : ByteArray} {s : σ.Slot k} {v : σ.Payload k p s} :
    read k p i b = some ⟨s, v⟩ ↔
      (σ.slots k)[i]? = some s ∧ (Schema.Data.payloadCodec k p s).fits v ∧ b = write k p s v := by
  constructor
  · intro h
    unfold read at h
    split at h
    · next s' hs =>
      split at h
      · next v' hv =>
        cases h
        obtain ⟨hf, he⟩ := Codec.alone_of_whole? hv
        exact ⟨hs, hf, he.symm⟩
      · cases h
    · cases h
  · rintro ⟨hs, hf, rfl⟩; exact read_write hs v hf
end

/-! ## The Booleans of a node's slots -/

section
variable {σ} [Schema.Data σ]

/-- The Booleans of a kind's slots, uncounted: both sides know the kind. -/
instance slotsCodec (k : σ.Kind) : Codec (σ.Slot k → Bool) where
  put f b := Codec.putAll Codec.bool.put ((σ.slots k).map f) b
  get s i := match h : Codec.getAll Codec.bool.get s (σ.slots k).length i with
    | some (bs, j) => if bs.length = (σ.slots k).length then some ((Data.freeze k (pick (σ.slots k) bs)).1, j) else none
    | none => none
  grow f b := Codec.putAll_grow _ (fun x _ => Codec.bool.grow x) b
  law f b s _ hs := by
    have h := Codec.getAll_putAll (get := Codec.bool.get) ((σ.slots k).map f) (fun x _ => Codec.bool.grow x) b s
      (fun x _ b _ => Codec.bool.law x b s trivial) hs
    rw [List.length_map] at h
    split
    · next bs j e =>
      rw [h] at e
      simp only [Option.some.injEq, Prod.mk.injEq] at e
      obtain ⟨rfl, rfl⟩ := e
      rw [ite_eq_left (by simp)]
      simp only [Option.some.injEq, Prod.mk.injEq, and_true]
      rw [(Data.freeze k _).2]; exact funext fun s => pick_map f (σ.slots_complete k s)
    · next e => rw [h] at e; cases e
  canon s i f j hi h := by
    split at h
    · next bs k' e =>
      split at h
      · next hl =>
        simp only [Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        obtain ⟨_, _, h2, h3, h4⟩ := Codec.getAll_canon (put := Codec.bool.put) (Codec.bool.canon s) _ i bs _ hi e
        refine ⟨trivial, h2, h3, ?_⟩
        rw [(Data.freeze k _).2, map_pick (σ.slots_nodup k) hl]; exact h4
      · cases h
    · cases h
  fnv f h := (σ.slots k).foldl (fun acc s => Codec.bool.fnv (f s) acc) h
  fnv_law f b h := by
    have hfold : ∀ (ss : List (σ.Slot k)) (acc : ByteArray),
        fnvBytes (Codec.putAll Codec.bool.put (ss.map f) acc) h =
          ss.foldl (fun v s => Codec.bool.fnv (f s) v) (fnvBytes acc h) := by
      intro ss
      induction ss with
      | nil => intro acc; rfl
      | cons s ss ih =>
        intro acc
        simp only [List.map_cons, Codec.putAll, List.foldl_cons] at ih ⊢
        rw [ih (Codec.bool.put (f s) acc), Codec.bool.fnv_law]
    exact hfold (σ.slots k) b

instance slotsEq (k : σ.Kind) : DecidableEq (σ.Slot k → Bool) := fun f g =>
  decidable_of_iff ((σ.slots k).all fun s => f s == g s)
    ⟨fun h => funext fun s => by simpa using List.all_eq_true.1 h s (σ.slots_complete k s),
      fun h => by simp [h]⟩
end

end Schema

end LN
