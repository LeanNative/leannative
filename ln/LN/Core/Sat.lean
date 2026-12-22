module
prelude

public import Init.Data.List.MapIdx
public import LN.Core.Tree
meta import Init

/-!
`Sat P view`: every message the view can send satisfies `P`, whatever the event and its value. An app shows that its
view only sends messages that make sense for the model it was drawn from, and `Sat.dispatch` carries that to whatever
an event does.

`ui_sat [view, its helpers, P]` proves it, or leaves the facts about the app that are missing. It follows `if`,
`match`, and the list and `Option` functions that have a lemma here (`map`, `filterMap`, `flatMap`, `mapIdx`, `zipWith`,
`++`, `filter`, `reverse`, `take`, `drop`, `intersperse`, `flatten`, `replicate`, `toList`; `map`, `bind`, `guard`,
`filter`, `<|>`). It does not do induction: for a helper that calls itself on a list, prove a lemma by induction and
hand it over, or write the helper with `map`, whose stack does not grow with the list either.
-/

public section

namespace LN.Tree

variable {σ : Schema} {msg msg' : Type}

inductive Sat (P : msg → Prop) : View σ msg → Prop
  | node {k id d p h cs} : (∀ s, ∀ f ∈ h s, ∀ v, P (f v)) → (∀ c ∈ cs, Sat P c) → Sat P (.node k id d p h cs)

theorem sat_node {P : msg → Prop} {k id d p h cs} :
    Sat P (.node (σ := σ) k id d p h cs) ↔ (∀ s, ∀ f ∈ h s, ∀ v, P (f v)) ∧ ∀ c ∈ cs, Sat P c :=
  ⟨fun | .node a b => ⟨a, b⟩, fun ⟨a, b⟩ => .node a b⟩

/-- The same, on the kind's list of slots: what `simp` computes with. -/
theorem sat_slots {P : msg → Prop} {k id d p h cs} :
    Sat P (.node (σ := σ) k id d p h cs) ↔ (∀ s ∈ σ.slots k, ∀ f ∈ h s, ∀ v, P (f v)) ∧ ∀ c ∈ cs, Sat P c :=
  sat_node.trans (and_congr_left' ⟨fun a s _ => a s, fun a s => a s (σ.slots_complete k s)⟩)

/-! ## What `Sat` gives -/

theorem Sat.kids {P : msg → Prop} {t : View σ msg} (h : Sat P t) : ∀ c ∈ t.kids, Sat P c := by
  cases h with | node _ hk => exact hk

theorem Sat.at? {P : msg → Prop} (p : List Nat) : ∀ {t n : View σ msg}, Sat P t → t.at? p = some n → Sat P n := by
  induction p with
  | nil => intro t n h e; cases e; exact h
  | cons i p ih =>
    intro t n h e
    simp only [Tree.at?, Option.bind_eq_bind, Option.bind_eq_some_iff] at e
    obtain ⟨c, hc, e⟩ := e
    exact ih (h.kids c (List.mem_of_getElem? hc)) e

theorem Sat.fire [Schema.Data σ] {P : msg → Prop} {n : View σ msg} (h : Sat P n) {i : Nat} {b : ByteArray} {m : msg}
    (hm : n.fire i b = some m) : P m := by
  cases h with | node hh _ =>
  simp only [Tree.fire] at hm
  split at hm
  · next s v _ => obtain ⟨f, hf, rfl⟩ := Option.map_eq_some_iff.1 hm; exact hh s f hf v
  · cases hm

/-- Whatever an event makes of the view satisfies what the view satisfies. -/
theorem Sat.dispatch [Schema.Data σ] {P : msg → Prop} {t : View σ msg} (hs : Sat P t) {e : Event} {m : msg}
    (hd : t.dispatch e = some m) : P m := by
  simp only [Tree.dispatch, Option.bind_eq_bind, Option.bind_eq_some_iff, target?, Option.filter_eq_some_iff] at hd
  obtain ⟨n, ⟨hn, _⟩, hd⟩ := hd
  obtain ⟨p, hp⟩ := at?_of_find? hn
  exact (hs.at? p hp).fire hd

/-- What a host is told of dispatches, and to a message that satisfies what the view does. -/
theorem Sat.advertised [Schema.Data σ] {P : msg → Prop} {t : View σ msg} (hs : Sat P t) {e : Event}
    (h : t.toWire.advertises e = true) : ∃ m, t.dispatch e = some m ∧ P m :=
  let ⟨m, hd⟩ := Option.isSome_iff_exists.1 ((advertises_iff _ _).1 h)
  ⟨m, hd, hs.dispatch hd⟩

theorem Sat.imp {P Q : msg → Prop} (h : ∀ m, P m → Q m) {t : View σ msg} (hs : Sat P t) : Sat Q t := by
  induction hs with | node a _ ih => exact .node (fun s f hf v => h _ (a s f hf v)) ih

theorem Sat.of_forall {P : msg → Prop} (hP : ∀ m, P m) : ∀ t : View σ msg, Sat P t
  | .node .. => .node (fun _ _ _ _ => hP _) fun c _ => of_forall hP c

theorem sat_mapMsg {P : msg' → Prop} {f : msg → msg'} : ∀ {t : View σ msg}, Sat P (t.mapMsg f) ↔ Sat (P ∘ f) t
  | node k id d p h cs => by
    have ih : ∀ c ∈ cs, (Sat P (c.mapMsg f) ↔ Sat (P ∘ f) c) := fun c _ => sat_mapMsg
    rw [mapMsg_node]
    simp only [sat_node, List.forall_mem_map, Option.mem_def, Option.map_eq_some_iff, forall_exists_index, and_imp,
      forall_apply_eq_imp_iff₂, Function.comp_apply]
    exact and_congr .rfl (forall₂_congr ih)

/-- A view whose messages carry their proof satisfies it, whatever the view. -/
theorem sat_guarded {P : msg' → Prop} {f : msg → msg'} (hf : ∀ m, P (f m)) (t : View σ msg) : Sat P (t.mapMsg f) :=
  sat_mapMsg.2 (.of_forall hf t)

/-! ## An `Option`: a handler or a node that may be absent -/

/-- `P` of what is there. A structure, so that `simp` moves an `if` around the handler out as its condition and does
not turn the rest into equations. -/
structure Ok {α : Type} (P : α → Prop) (o : Option α) : Prop where
  of_mem : ∀ a, o = some a → P a

section
variable {α β : Type} {P : α → Prop}

theorem ok_iff {o : Option α} : Ok P o ↔ ∀ a, o = some a → P a := ⟨fun h => h.1, fun h => ⟨h⟩⟩

@[simp] theorem ok_none : Ok P none := ⟨nofun⟩
@[simp] theorem ok_some {a : α} : Ok P (some a) ↔ P a := by simp [ok_iff]
@[simp] theorem ok_map {f : β → α} {o : Option β} : Ok P (o.map f) ↔ Ok (fun b => P (f b)) o := by cases o <;> simp
@[simp] theorem ok_bind {f : β → Option α} {o : Option β} : Ok P (o.bind f) ↔ Ok (fun b => Ok P (f b)) o := by
  cases o <;> simp
@[simp] theorem ok_filter {q : α → Bool} {o : Option α} : Ok P (o.filter q) ↔ Ok (fun a => q a = true → P a) o := by
  cases o with
  | none => simp
  | some a => rw [Option.filter_some]; split <;> simp_all
@[simp] theorem ok_guard {P : Unit → Prop} {c : Prop} [Decidable c] : Ok P (guard c) ↔ (c → P ()) := by
  unfold guard; split <;> simp_all [ok_iff, failure]; exact ⟨fun h => h (), fun h _ => h⟩
@[simp] theorem ok_orElse {o o' : Option α} : Ok P (o <|> o') ↔ Ok P o ∧ (o = none → Ok P o') := by cases o <;> simp
-- what `simp` makes of `<|>`
@[simp] theorem ok_or {o o' : Option α} : Ok P (o.or o') ↔ Ok P o ∧ (o = none → Ok P o') := by cases o <;> simp
@[simp high] theorem ok_getD {o : Option α} {a : α} : Ok P (some (o.getD a)) ↔ Ok P o ∧ (o = none → P a) := by
  cases o <;> simp
@[simp] theorem ok_ite {c : Prop} [Decidable c] {a b : Option α} :
    Ok P (if c then a else b) ↔ (c → Ok P a) ∧ (¬c → Ok P b) := by split <;> simp_all
@[simp] theorem ok_dite {c : Prop} [Decidable c] {a : c → Option α} {b : ¬c → Option α} :
    Ok P (if h : c then a h else b h) ↔ (∀ h, Ok P (a h)) ∧ (∀ h, Ok P (b h)) := by split <;> simp_all
end

/-! ## A list of children -/

/-- `Sat` of each: `simp` follows the ways a view builds its list. -/
structure SatAll (P : msg → Prop) (cs : List (View σ msg)) : Prop where
  of_mem : ∀ c ∈ cs, Sat P c

section
variable {α β : Type} {P : msg → Prop}

theorem satAll_iff {cs : List (View σ msg)} : SatAll P cs ↔ ∀ c ∈ cs, Sat P c := ⟨fun h => h.1, fun h => ⟨h⟩⟩

@[simp] theorem satAll_nil : SatAll (σ := σ) P [] := ⟨nofun⟩
@[simp] theorem satAll_cons {c : View σ msg} {cs} : SatAll P (c :: cs) ↔ Sat P c ∧ SatAll P cs := by simp [satAll_iff]
@[simp] theorem satAll_append {as bs : List (View σ msg)} : SatAll P (as ++ bs) ↔ SatAll P as ∧ SatAll P bs := by
  simp [satAll_iff, or_imp, forall_and]
@[simp] theorem satAll_flatten {l : List (List (View σ msg))} : SatAll P l.flatten ↔ ∀ cs ∈ l, SatAll P cs := by
  simp only [satAll_iff, List.mem_flatten]
  exact ⟨fun h cs hcs c hc => h c ⟨cs, hcs, hc⟩, fun h c ⟨cs, hcs, hc⟩ => h cs hcs c hc⟩
@[simp] theorem satAll_map {f : α → View σ msg} {as : List α} : SatAll P (as.map f) ↔ ∀ a ∈ as, Sat P (f a) := by
  simp [satAll_iff]
@[simp] theorem satAll_flatMap {f : α → List (View σ msg)} {as : List α} :
    SatAll P (as.flatMap f) ↔ ∀ a ∈ as, SatAll P (f a) := by
  simp only [satAll_iff, List.mem_flatMap]
  exact ⟨fun h a ha c hc => h c ⟨a, ha, hc⟩, fun h c ⟨a, ha, hc⟩ => h a ha c hc⟩
@[simp] theorem satAll_filterMap {f : α → Option (View σ msg)} {as : List α} :
    SatAll P (as.filterMap f) ↔ ∀ a ∈ as, Ok (Sat P) (f a) := by
  simp only [satAll_iff, ok_iff, List.mem_filterMap]
  exact ⟨fun h a ha c hc => h c ⟨a, ha, hc⟩, fun h c ⟨a, ha, hc⟩ => h a ha c hc⟩
@[simp] theorem satAll_mapIdx {f : Nat → α → View σ msg} {as : List α} :
    SatAll P (as.mapIdx f) ↔ ∀ i, ∀ h : i < as.length, Sat P (f i as[i]) := by
  simp only [satAll_iff, List.mem_mapIdx]
  exact ⟨fun h i hi => h _ ⟨i, hi, rfl⟩, fun h c ⟨i, hi, e⟩ => e ▸ h i hi⟩
@[simp] theorem satAll_zipWith {f : α → β → View σ msg} {as : List α} {bs : List β} :
    SatAll P (List.zipWith f as bs) ↔ ∀ x ∈ as.zip bs, Sat P (f x.1 x.2) := by
  rw [← List.map_uncurry_zip_eq_zipWith, satAll_map]; rfl
@[simp] theorem satAll_toList {o : Option (View σ msg)} : SatAll P o.toList ↔ Ok (Sat P) o := by cases o <;> simp
@[simp] theorem satAll_filter {q : View σ msg → Bool} {cs : List (View σ msg)} :
    SatAll P (cs.filter q) ↔ ∀ c ∈ cs, q c = true → Sat P c := by simp [satAll_iff, and_imp]
@[simp] theorem satAll_reverse {cs : List (View σ msg)} : SatAll P cs.reverse ↔ SatAll P cs := by simp [satAll_iff]
@[simp] theorem satAll_replicate {n : Nat} {c : View σ msg} : SatAll P (List.replicate n c) ↔ (n ≠ 0 → Sat P c) := by
  simp [satAll_iff, List.mem_replicate]
@[simp] theorem satAll_intersperse {sep : View σ msg} : ∀ {cs : List (View σ msg)},
    SatAll P (cs.intersperse sep) ↔ SatAll P cs ∧ (2 ≤ cs.length → Sat P sep)
  | [] => by simp
  | [c] => by simp
  | a :: b :: cs => by
    rw [List.intersperse_cons_cons, satAll_cons, satAll_cons, satAll_intersperse]
    simp only [satAll_cons, List.length_cons]
    refine ⟨fun ⟨ha, hs, h, _⟩ => ⟨⟨ha, h⟩, fun _ => hs⟩, fun ⟨⟨ha, h⟩, hs⟩ => ?_⟩
    have := hs (by omega); exact ⟨ha, this, h, fun _ => this⟩
@[simp] theorem satAll_ite {c : Prop} [Decidable c] {as bs : List (View σ msg)} :
    SatAll P (if c then as else bs) ↔ (c → SatAll P as) ∧ (¬c → SatAll P bs) := by split <;> simp_all
@[simp] theorem satAll_dite {c : Prop} [Decidable c] {as : c → List (View σ msg)} {bs : ¬c → List (View σ msg)} :
    SatAll P (if h : c then as h else bs h) ↔ (∀ h, SatAll P (as h)) ∧ (∀ h, SatAll P (bs h)) := by
  split <;> simp_all

-- the first or the last few of a mapped list: what is known of each is that it was among those
@[simp] theorem satAll_take_map {f : α → View σ msg} {as : List α} {n : Nat} :
    SatAll P ((as.map f).take n) ↔ ∀ a ∈ as.take n, Sat P (f a) := by rw [← List.map_take, satAll_map]
@[simp] theorem satAll_drop_map {f : α → View σ msg} {as : List α} {n : Nat} :
    SatAll P ((as.map f).drop n) ↔ ∀ a ∈ as.drop n, Sat P (f a) := by rw [← List.map_drop, satAll_map]
@[simp] theorem satAll_take_reverse_map {f : α → View σ msg} {as : List α} {n : Nat} :
    SatAll P ((as.map f).reverse.take n) ↔ ∀ a ∈ as.reverse.take n, Sat P (f a) := by
  rw [← List.map_reverse, satAll_take_map]
/-- For any other list, all of it is asked for. -/
theorem SatAll.take {cs : List (View σ msg)} (h : SatAll P cs) (n : Nat) : SatAll P (cs.take n) :=
  ⟨fun c hc => h.1 c (List.mem_of_mem_take hc)⟩
theorem SatAll.drop {cs : List (View σ msg)} (h : SatAll P cs) (n : Nat) : SatAll P (cs.drop n) :=
  ⟨fun c hc => h.1 c (List.mem_of_mem_drop hc)⟩

@[simp] theorem sat_ite {c : Prop} [Decidable c] {a b : View σ msg} :
    Sat P (if c then a else b) ↔ (c → Sat P a) ∧ (¬c → Sat P b) := by split <;> simp_all
@[simp] theorem sat_dite {c : Prop} [Decidable c] {a : c → View σ msg} {b : ¬c → View σ msg} :
    Sat P (if h : c then a h else b h) ↔ (∀ h, Sat P (a h)) ∧ (∀ h, Sat P (b h)) := by split <;> simp_all
end

end LN.Tree

/-- Proves `Sat P view`, given the names of the view, its helpers and `P`. `simp` leaves what each message has to
satisfy, under the conditions its control is there; the rest takes the cases apart. What stays is a fact about the
app: give a lemma for it, or finish by hand. -/
syntax "ui_sat" " [" Lean.Parser.Tactic.simpLemma,* "]" : tactic
macro_rules | `(tactic| ui_sat [$ls,*]) => `(tactic|
  (simp [$ls,*]
    <;> (repeat' first
      | refine ⟨?_, ?_⟩
      | split
      | intro _
      | refine LN.Tree.SatAll.take ?_ _
      | refine LN.Tree.SatAll.drop ?_ _
      | refine LN.Tree.Ok.mk fun _ _ => ?_)
    <;> (try simp_all [$ls,*])
    <;> (try grind [List.mem_of_mem_take, List.mem_of_mem_drop])))
