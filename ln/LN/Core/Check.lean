module

public import LN.Core.Tree

/-!
What a tree must be before it is shown or believed: `Tree.Valid`, decided by `Tree.fault?`, which also says where a
tree breaks which rule. The decoder of a wire asks it (`LN.Core.Wire`), and an app's tests ask it of its views; it
says the same of a view and of its wire (`valid_toWire`).

The rules exist for events. A row found by its place would be another row once one is added above it, so rows,
sheets, alerts, screens and everything that can be edited need an id, and siblings have different ones. The depth is
bounded because reading, comparing and drawing a tree recurse on it, on stacks of 512 KB.
-/

public section

namespace LN

/-- No node may be this many levels below the root. -/
@[expose] def maxDepth : Nat := 256

inductive Fault where
  | tooDeep
  /-- `childRule`: a node of one kind may not stand below one of the other. -/
  | child (parent kind : String)
  | noId (kind : String)
  | sameId (id : String)
  deriving DecidableEq

/-- A fault, and the node it is at, by places from the root. A shared id is reported at the parent. -/
structure Problem where
  places : List Nat
  fault : Fault
  deriving DecidableEq

def Problem.message (p : Problem) : String :=
  let node := if p.places.isEmpty then "the root" else s!"node {".".intercalate ((p.places.take 12).map toString)}"
  match p.fault with
  | .tooDeep => s!"{node}…: a tree may be {maxDepth} levels deep, and this is one more"
  | .child a b => s!"{node}: `{a}` does not take `{b}` as a child"
  | .noId k => s!"{node}: this `{k}` needs an id (`identified`)"
  | .sameId i => s!"{node}: two of its children have the id {i.quote}"

namespace Tree

variable {σ : Schema} {F G : Type → Type} {msg : Type}

/-! ## Two of the same among many -/

@[expose] def nextTwice : List String → Option String
  | a :: b :: l => if a = b then some a else nextTwice (b :: l)
  | _ => none

/-- A string that is in the list twice, by sorting it: siblings may be many. -/
@[expose] def twice? (l : List String) : Option String := nextTwice (l.mergeSort (fun a b => decide (a ≤ b)))

theorem nextTwice_none : ∀ {l : List String}, l.Pairwise (· ≤ ·) → (nextTwice l = none ↔ l.Nodup)
  | [], _ => by simp [nextTwice]
  | [a], _ => by simp [nextTwice]
  | a :: b :: l, h => by
    have ⟨ha, hl⟩ := List.pairwise_cons.1 h
    rw [nextTwice, List.nodup_cons]
    split
    · next e => simp [e]
    · next e =>
      rw [nextTwice_none hl]
      refine ⟨fun hn => ⟨fun hm => ?_, hn⟩, (·.2)⟩
      rcases List.mem_cons.1 hm with rfl | hm
      · exact e rfl
      · exact e (Std.le_antisymm (ha b (by simp)) ((List.pairwise_cons.1 hl).1 a hm))

theorem twice?_none {l : List String} : twice? l = none ↔ l.Nodup := by
  rw [twice?, nextTwice_none, (List.mergeSort_perm _ _).nodup_iff]
  refine (List.pairwise_mergeSort ?_ ?_ l).imp (by simp)
  · intro a b c; simpa using Std.le_trans
  · intro a b; simpa using (Std.le_total : a ≤ b ∨ b ≤ a)

/-! ## The rules -/

/-- What must hold of the children of a node of kind `k`. -/
structure KidsOk (k : σ.Kind) (cs : List (Tree σ F)) : Prop where
  kinds : ∀ c ∈ cs, σ.childRule k c.kind = true
  ids : ∀ c ∈ cs, (σ.rows k || σ.needsId c.kind) = true → c.id.isSome = true
  distinct : (cs.filterMap id).Nodup

/-- Every node of `t` keeps the rules and is less than `d` levels below it. -/
@[expose] def Within (d : Nat) (t : Tree σ F) : Prop :=
  ∀ p n, t.at? p = some n → p.length < d ∧ KidsOk n.kind n.kids

structure Valid (t : Tree σ F) : Prop where
  root : σ.needsId t.kind = true → t.id.isSome = true
  nodes : t.Within maxDepth

/-! ## Deciding them -/

@[expose] def childFault? (k : σ.Kind) (c : Tree σ F) : Option Problem :=
  if σ.childRule k c.kind = false then some ⟨[], .child (σ.kindName k) (σ.kindName c.kind)⟩
  else if (σ.rows k || σ.needsId c.kind) = true ∧ c.id.isNone then some ⟨[], .noId (σ.kindName c.kind)⟩
  else none

/-- The first of the children that `f` finds a problem in; `i` is the first one's place. -/
@[expose] def firstFault (f : Tree σ F → Option Problem) : (i : Nat) → List (Tree σ F) → Option Problem
  | _, [] => none
  | i, c :: cs => match f c with
    | some p => some { p with places := i :: p.places }
    | none => firstFault f (i + 1) cs

@[expose] def kidsFault? (k : σ.Kind) (cs : List (Tree σ F)) : Option Problem :=
  match firstFault (childFault? k) 0 cs with
  | some p => some p
  | none => (twice? (cs.filterMap id)).map fun i => ⟨[], .sameId i⟩

@[expose] def faultWithin : (d : Nat) → Tree σ F → Option Problem
  | 0, _ => some ⟨[], .tooDeep⟩
  | d + 1, t => match kidsFault? t.kind t.kids with
    | some p => some p
    | none => firstFault (faultWithin d) 0 t.kids

/-- The first rule the tree breaks, and where. -/
@[expose] def fault? (t : Tree σ F) : Option Problem :=
  if σ.needsId t.kind = true ∧ t.id.isNone then some ⟨[], .noId (σ.kindName t.kind)⟩ else faultWithin maxDepth t

theorem firstFault_none {f : Tree σ F → Option Problem} : ∀ {cs : List (Tree σ F)} {i : Nat},
    firstFault f i cs = none ↔ ∀ c ∈ cs, f c = none
  | [], _ => by simp [firstFault]
  | c :: cs, i => by
    rw [firstFault]; split
    · next h => simp [h]
    · next h => simp [h, firstFault_none]

theorem kidsFault?_none {k : σ.Kind} {cs : List (Tree σ F)} : kidsFault? k cs = none ↔ KidsOk k cs := by
  have h1 : (∀ c ∈ cs, childFault? k c = none) ↔ (∀ c ∈ cs, σ.childRule k c.kind = true) ∧
      ∀ c ∈ cs, (σ.rows k || σ.needsId c.kind) = true → c.id.isSome = true := by
    have e : ∀ c : Tree σ F, childFault? k c = none ↔ σ.childRule k c.kind = true ∧
        ((σ.rows k || σ.needsId c.kind) = true → c.id.isSome = true) := by
      intro c; simp only [childFault?]
      cases σ.childRule k c.kind <;> cases c.id <;> simp
    simp only [e]; exact ⟨fun h => ⟨fun c hc => (h c hc).1, fun c hc => (h c hc).2⟩, fun h c hc => ⟨h.1 c hc, h.2 c hc⟩⟩
  rw [kidsFault?]; split
  · next h =>
    refine iff_of_false nofun fun o => ?_
    rw [firstFault_none.2 (h1.2 ⟨o.kinds, o.ids⟩)] at h; cases h
  · next h =>
    have := h1.1 (firstFault_none.1 h)
    rw [Option.map_eq_none_iff, twice?_none]
    exact ⟨fun d => ⟨this.1, this.2, d⟩, (·.distinct)⟩

theorem within_succ {d : Nat} {t : Tree σ F} :
    t.Within (d + 1) ↔ KidsOk t.kind t.kids ∧ ∀ c ∈ t.kids, c.Within d := by
  constructor
  · intro h
    refine ⟨(h [] t rfl).2, fun c hc p n hn => ?_⟩
    obtain ⟨i, hi⟩ := List.getElem?_of_mem hc
    have := h (i :: p) n (by simp [at?, hi, hn])
    exact ⟨by simpa using this.1, this.2⟩
  · rintro ⟨h, hk⟩ p n hn
    cases p with
    | nil => cases hn; exact ⟨by simp, h⟩
    | cons i p =>
      simp only [at?, Option.bind_eq_bind, Option.bind_eq_some_iff] at hn
      obtain ⟨c, hc, hn⟩ := hn
      have := hk c (List.mem_of_getElem? hc) p n hn
      exact ⟨by simpa using this.1, this.2⟩

theorem faultWithin_none : ∀ {d : Nat} {t : Tree σ F}, faultWithin d t = none ↔ t.Within d
  | 0, t => iff_of_false nofun fun h => absurd (h [] t rfl).1 (by simp)
  | d + 1, t => by
    have ih : (∀ c ∈ t.kids, faultWithin d c = none) ↔ ∀ c ∈ t.kids, c.Within d :=
      forall₂_congr fun c _ => faultWithin_none
    rw [within_succ, faultWithin, ← kidsFault?_none]
    split
    · next h => simp [h]
    · next h => rw [firstFault_none, ih]; simp [h]

/-- The check decides the rules. -/
theorem fault?_none {t : Tree σ F} : t.fault? = none ↔ t.Valid := by
  rw [fault?]
  by_cases h : σ.needsId t.kind = true ∧ t.id.isNone
  · rw [ite_eq_left h]
    exact iff_of_false nofun fun v => by have := v.root h.1; simp_all
  · rw [ite_eq_right h, faultWithin_none]
    refine ⟨fun w => ⟨fun hk => ?_, w⟩, (·.nodes)⟩
    cases e : t.id <;> simp_all

instance (t : Tree σ F) : Decidable t.Valid :=
  match h : t.fault? with
  | none => isTrue (fault?_none.1 h)
  | some _ => isFalse fun v => by rw [fault?_none.2 v] at h; cases h

/-! ## What the rules give -/

theorem kidsOk_map (f : (α : Type) → F α → G α) {k : σ.Kind} {cs : List (Tree σ F)} :
    KidsOk k (cs.map (map f)) ↔ KidsOk k cs := by
  have e : (cs.map (map f)).filterMap id = cs.filterMap id := by
    rw [List.filterMap_map]; congr 1; funext c; simp
  constructor
  · rintro ⟨h1, h2, h3⟩
    exact ⟨by simpa using h1, by simpa using h2, e ▸ h3⟩
  · rintro ⟨h1, h2, h3⟩
    exact ⟨by simpa using h1, by simpa using h2, e.symm ▸ h3⟩

theorem valid_map (f : (α : Type) → F α → G α) {t : Tree σ F} : (t.map f).Valid ↔ t.Valid := by
  have w : (t.map f).Within maxDepth ↔ t.Within maxDepth := by
    refine forall_congr' fun p => ?_
    rw [at?_map]
    cases t.at? p with
    | none => simp
    | some n => simp [kidsOk_map]
  constructor
  · rintro ⟨h1, h2⟩; exact ⟨by simpa using h1, w.1 h2⟩
  · rintro ⟨h1, h2⟩; exact ⟨by simpa using h1, w.2 h2⟩

/-- A view may be shown exactly when a host would accept its wire. -/
theorem valid_toWire [Schema.Data σ] {t : View σ msg} : t.toWire.Valid ↔ t.Valid := valid_map _

theorem path?_map (f : (α : Type) → F α → G α) (p : List Nat) : ∀ t : Tree σ F, (t.map f).path? p = t.path? p := by
  induction p with
  | nil => intro t; rfl
  | cons i p ih =>
    intro t; simp only [path?, kids_map, List.getElem?_map]
    cases t.kids[i]? <;> simp [ih]

private theorem child?_step {c : Tree σ F} : ∀ {cs : List (Tree σ F)} {i : Nat}, (cs.filterMap id).Nodup →
    cs[i]? = some c → child? cs ((c.id.map Step.id).getD (.at i)) = some c := by
  intro cs i hn hc
  cases e : c.id with
  | none => simp [child?, hc, e]
  | some s =>
    simp only [Option.map_some, Option.getD_some, child?]
    induction cs generalizing i with
    | nil => simp at hc
    | cons a cs ih =>
      cases i with
      | zero => simp only [List.getElem?_cons_zero, Option.some.injEq] at hc; subst hc; simp [e]
      | succ i =>
        simp only [List.getElem?_cons_succ] at hc
        have hm : s ∈ cs.filterMap id := List.mem_filterMap.2 ⟨c, List.mem_of_getElem? hc, e⟩
        have ha : a.id ≠ some s := by
          intro ha; rw [List.filterMap_cons, ha] at hn; exact (List.nodup_cons.1 hn).1 hm
        rw [List.find?_cons_of_neg (by simpa using ha)]
        refine ih ?_ hc
        rw [List.filterMap_cons] at hn
        split at hn
        · exact hn
        · exact (List.nodup_cons.1 hn).2

/-- On the tree it was taken from, a path of ids leads where the places did. -/
theorem find?_path {p : List Nat} : ∀ {d : Nat} {t : Tree σ F}, t.Within d → ∀ {q : Path}, t.path? p = some q →
    t.find? q = t.at? p := by
  induction p with
  | nil => intro d t _ q h; cases h; rfl
  | cons i p ih =>
    intro d t ht q h
    simp only [path?, Option.bind_eq_bind, Option.bind_eq_some_iff, Option.map_eq_some_iff] at h
    obtain ⟨c, hc, q, hq, rfl⟩ := h
    obtain ⟨d, rfl⟩ : ∃ d', d = d' + 1 := ⟨d - 1, by have := (ht [] t rfl).1; simp at this; omega⟩
    have ⟨hk, hcs⟩ := within_succ.1 ht
    have hc' := child?_step hk.distinct hc
    simp only [find?, at?, hc, hc', Option.bind_eq_bind, Option.bind_some]
    exact ih (hcs c (List.mem_of_getElem? hc)) hq

/-- An event made by touching a valid tree is for the node that was touched. -/
theorem target?_touch {t : Tree σ F} (h : t.Valid) {frame : Nat} {p : List Nat} {slot : Nat} {body : ByteArray}
    {e : Event} (he : t.touch? frame p slot body = some e) : t.target? e = t.at? p := by
  simp only [touch?, Option.bind_eq_bind, Option.bind_eq_some_iff] at he
  obtain ⟨n, hn, q, hq, he⟩ := he
  cases he
  simp [target?, find?_path h.nodes hq, hn]

/-- What a path of ids finds has the id the path ends in, if it has one at all. -/
theorem find?_last {q : Path} : ∀ {t n : Tree σ F} {s : String}, t.find? q = some n → n.id = some s →
    q = [] ∨ q.getLast? = some (.id s) := by
  induction q with
  | nil => intros; exact .inl rfl
  | cons a q ih =>
    intro t n s h hs
    simp only [find?, Option.bind_eq_bind, Option.bind_eq_some_iff] at h
    obtain ⟨c, hc, h⟩ := h
    refine .inr ?_
    cases q with
    | nil =>
      cases h
      cases a with
      | id s' => have := (child?_id hc).2; rw [hs] at this; cases this; rfl
      | «at» i =>
        simp only [child?] at hc
        split at hc
        · split at hc <;> cases hc; simp_all
        · cases hc
    | cons b q => rw [List.getLast?_cons_cons]; exact (ih h hs).resolve_left nofun

/-- An edit that is taken goes to the control it was made in: in a valid tree its node has an id, and it is the one
the event names. -/
theorem id_of_edit {t : Tree σ F} (h : t.Valid) {e : Event} {n : Tree σ F} (ht : t.target? e = some n)
    (hc : n.slotClass? e.slot = some .edit) : ∃ s, n.id = some s ∧ (e.path = [] ∨ e.path.getLast? = some (.id s)) := by
  have hn : σ.needsId n.kind = true := by
    simp only [slotClass?, Option.map_eq_some_iff] at hc
    obtain ⟨s, _, hs⟩ := hc; exact σ.needsId_of_edit hs
  simp only [target?, Option.filter_eq_some_iff] at ht
  have hf := ht.1
  have hi : n.id.isSome = true := by
    cases hq : e.path with
    | nil => rw [hq] at hf; cases hf; exact h.root hn
    | cons a q =>
      -- the parent's rule
      have : ∀ {q : Path} {a : Step} {t : Tree σ F} {d : Nat}, t.Within d → t.find? (a :: q) = some n →
          n.id.isSome = true := by
        intro q
        induction q with
        | nil =>
          intro a t d w hf
          simp only [find?, Option.bind_eq_bind, Option.bind_eq_some_iff] at hf
          obtain ⟨c, hc, hf⟩ := hf
          cases hf
          exact (w [] t rfl).2.ids n (mem_of_child? hc) (by simp [hn])
        | cons b q ih =>
          intro a t d w hf
          rw [find?, Option.bind_eq_bind, Option.bind_eq_some_iff] at hf
          obtain ⟨c, hc, hf⟩ := hf
          obtain ⟨d, rfl⟩ : ∃ d', d = d' + 1 := ⟨d - 1, by have := (w [] t rfl).1; simp at this; omega⟩
          exact ih ((within_succ.1 w).2 c (mem_of_child? hc)) hf
      exact this h.nodes (hq ▸ hf)
  obtain ⟨s, hs⟩ := Option.isSome_iff_exists.1 hi
  exact ⟨s, hs, find?_last hf hs⟩

end Tree

end LN
