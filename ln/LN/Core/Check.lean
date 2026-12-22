module
prelude

public import Init.Data.List.Impl
public import Init.Data.List.Sort.Basic
public import Init.Data.List.Sort.Impl
public import LN.Core.Tree
meta import Init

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
  | notRoot (kind : String)
  | emptyId
  | noId (kind : String)
  | ancestorNoId (kind : String)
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
  | .notRoot k => s!"{node}: `{k}` may only stand at the root"
  | .emptyId => s!"{node}: an id cannot be empty"
  | .noId k => s!"{node}: this `{k}` needs an id (`identified`)"
  | .ancestorNoId k => s!"{node}: this `{k}` holds a node that needs an id, so it needs one too (`identified`)"
  | .sameId i => s!"{node}: two of its children have the id {i.quote}"

namespace Tree

variable {σ : Schema} {F G : Type → Type} {msg : Type}

/-! ## Two of the same among many -/

@[expose] def bytesLeAt (a b : ByteArray) (i : Nat) : Bool :=
  if h1 : i < a.size then
    if h2 : i < b.size then
      if a[i] < b[i] then true
      else if b[i] < a[i] then false
      else bytesLeAt a b (i + 1)
    else false
  else true
termination_by a.size - i

/-- Lexicographic order on UTF-8 bytes of strings, defined directly over `ByteArray` to stay in pure `Init`. -/
@[expose] def strLe (a b : String) : Bool :=
  bytesLeAt a.toByteArray b.toByteArray 0

private theorem bytesLeAt_trans (a b c : ByteArray) (i : Nat) :
    bytesLeAt a b i = true → bytesLeAt b c i = true → bytesLeAt a c i = true := by
  unfold bytesLeAt
  split
  · next ha =>
    split
    · next hb =>
      split
      · next hab =>
        intro _ hbc
        split at hbc
        · next hc =>
          split at hbc
          · next hbcLt =>
            rw [dite_eq_left hc, ite_eq_left (UInt8.lt_trans hab hbcLt)]
          · split at hbc
            · cases hbc
            · next hnotbc hnotcb =>
              have hEq : b[i] = c[i] := UInt8.le_antisymm (UInt8.not_lt.1 hnotcb) (UInt8.not_lt.1 hnotbc)
              rw [dite_eq_left hc, ite_eq_left (hEq ▸ hab)]
        · cases hbc
      · split
        · intro h; cases h
        · next hnotab hnotba =>
          have hEq : a[i] = b[i] := UInt8.le_antisymm (UInt8.not_lt.1 hnotba) (UInt8.not_lt.1 hnotab)
          intro hab hbc
          split at hbc
          · next hc =>
            rw [dite_eq_left hc, hEq]
            split at hbc
            · next hlt => rw [ite_eq_left hlt]
            · split at hbc
              · cases hbc
              · next h1 h2 =>
                rw [ite_eq_right h1, ite_eq_right h2]
                exact bytesLeAt_trans a b c (i + 1) hab hbc
          · cases hbc
    · intro h; cases h
  · intro _ _; rfl
termination_by a.size - i

private theorem bytesLeAt_total (a b : ByteArray) (i : Nat) :
    bytesLeAt a b i = true ∨ bytesLeAt b a i = true := by
  unfold bytesLeAt
  by_cases ha : i < a.size
  · by_cases hb : i < b.size
    · rw [dite_eq_left ha, dite_eq_left hb, dite_eq_left hb, dite_eq_left ha]
      by_cases hab : a[i] < b[i]
      · exact Or.inl (by rw [ite_eq_left hab])
      · by_cases hba : b[i] < a[i]
        · exact Or.inr (by rw [ite_eq_left hba])
        · rw [ite_eq_right hab, ite_eq_right hba, ite_eq_right hba, ite_eq_right hab]
          exact bytesLeAt_total a b (i + 1)
    · exact Or.inr (by rw [dite_eq_right hb])
  · exact Or.inl (by rw [dite_eq_right ha])
termination_by a.size - i

private theorem bytesLeAt_antisymm_aux (a b : ByteArray) (i : Nat) (hi1 : i ≤ a.size) (hi2 : i ≤ b.size) :
    bytesLeAt a b i = true → bytesLeAt b a i = true →
    ∃ hsz : a.size = b.size, ∀ j, i ≤ j → (hj : j < a.size) → a[j] = b[j]'(hsz ▸ hj) := by
  unfold bytesLeAt
  by_cases ha : i < a.size
  · by_cases hb : i < b.size
    · rw [dite_eq_left ha, dite_eq_left hb, dite_eq_left hb, dite_eq_left ha]
      by_cases hab : a[i] < b[i]
      · intro _ hba
        have hnotba : ¬ b[i] < a[i] := UInt8.not_lt.2 (UInt8.le_of_lt hab)
        rw [ite_eq_right hnotba, ite_eq_left hab] at hba; cases hba
      · by_cases hba : b[i] < a[i]
        · intro hab' _
          rw [ite_eq_right hab, ite_eq_left hba] at hab'; cases hab'
        · rw [ite_eq_right hab, ite_eq_right hba, ite_eq_right hba, ite_eq_right hab]
          intro h1 h2
          have hEq : a[i] = b[i] := UInt8.le_antisymm (UInt8.not_lt.1 hba) (UInt8.not_lt.1 hab)
          obtain ⟨hsz, hall⟩ := bytesLeAt_antisymm_aux a b (i + 1) (by omega) (by omega) h1 h2
          refine ⟨hsz, fun j hj hja => ?_⟩
          by_cases hji : j = i
          · subst hji; exact hEq
          · exact hall j (by omega) hja
    · intro h1 _; rw [dite_eq_left ha, dite_eq_right hb] at h1; cases h1
  · by_cases hb : i < b.size
    · intro _ h2; rw [dite_eq_left hb, dite_eq_right ha] at h2; cases h2
    · intro _ _
      exact ⟨by omega, fun j hj hja => by omega⟩
termination_by a.size - i

@[expose] def nextTwice : List String → Option String
  | a :: b :: l => if a = b then some a else nextTwice (b :: l)
  | _ => none

/-- A string that is in the list twice, by sorting it: siblings may be many. -/
@[expose] def twice? (l : List String) : Option String := nextTwice (l.mergeSort strLe)

theorem nextTwice_none : ∀ {l : List String}, l.Pairwise (fun a b => strLe a b = true) → (nextTwice l = none ↔ l.Nodup)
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
      · have h1 : bytesLeAt a.toByteArray b.toByteArray 0 = true := ha b (by simp)
        have h2 : bytesLeAt b.toByteArray a.toByteArray 0 = true := (List.pairwise_cons.1 hl).1 a hm
        obtain ⟨hsz, hall⟩ := bytesLeAt_antisymm_aux a.toByteArray b.toByteArray 0 (Nat.zero_le _) (Nat.zero_le _) h1 h2
        have hba : a.toByteArray = b.toByteArray := by
          apply ByteArray.ext
          apply Array.ext
          · exact hsz
          · intro j hj1 hj2
            exact hall j (Nat.zero_le j) hj1
        exact e (String.toByteArray_inj.1 hba)

theorem twice?_none {l : List String} : twice? l = none ↔ l.Nodup := by
  rw [twice?, nextTwice_none, (List.mergeSort_perm _ _).nodup_iff]
  refine (List.pairwise_mergeSort ?_ ?_ l)
  · intro a b c hab hbc; exact bytesLeAt_trans a.toByteArray b.toByteArray c.toByteArray 0 hab hbc
  · intro a b; exact (Bool.or_eq_true _ _).mpr (bytesLeAt_total a.toByteArray b.toByteArray 0)

/-! ## The rules -/

mutual
/-- Whether this subtree has a node whose kind needs an id (`Schema.needsId`). -/
@[expose] def hasNeededId : Tree σ F → Bool
  | node k _ _ _ _ cs => σ.needsId k || anyNeededId cs
@[expose] def anyNeededId : List (Tree σ F) → Bool
  | [] => false
  | c :: cs => hasNeededId c || anyNeededId cs
end

@[simp] theorem anyNeededId_eq : ∀ cs : List (Tree σ F), anyNeededId cs = cs.any hasNeededId
  | [] => rfl
  | c :: cs => by rw [anyNeededId, anyNeededId_eq cs]; rfl

theorem hasNeededId_node {k i d p h cs} :
    hasNeededId (node (σ := σ) (F := F) k i d p h cs) = (σ.needsId k || cs.any hasNeededId) := by
  rw [hasNeededId, anyNeededId_eq]

theorem hasNeededId_of_needsId {t : Tree σ F} (h : σ.needsId t.kind = true) : t.hasNeededId = true := by
  cases t; simp [hasNeededId_node, kind] at h ⊢; exact .inl h

private theorem list_any_congr {α : Type} {f g : α → Bool} : ∀ {l : List α}, (∀ x ∈ l, f x = g x) → l.any f = l.any g
  | [], _ => rfl
  | x :: xs, h => by
    simp only [List.any_cons, h x (List.mem_cons_self), list_any_congr (l := xs) fun y hy => h y (List.mem_cons_of_mem _ hy)]

/-- `hasNeededId` with a stack that does not grow with the number of siblings. -/
def hasNeededIdWide : Tree σ F → Bool
  | node k _ _ _ _ cs => σ.needsId k || cs.any hasNeededIdWide

private theorem hasNeededId_wide : ∀ t : Tree σ F, hasNeededId t = hasNeededIdWide t
  | node k _ _ _ _ cs => by
    rw [hasNeededId_node, hasNeededIdWide]; congr 1
    exact list_any_congr fun c _ => hasNeededId_wide c

@[csimp] theorem hasNeededId_eq_wide : @hasNeededId = @hasNeededIdWide := by
  funext σ F t; exact hasNeededId_wide t

@[simp] theorem hasNeededId_map (f : (α : Type) → F α → G α) :
    ∀ t : Tree σ F, (t.map f).hasNeededId = t.hasNeededId
  | node k i d p h cs => by
    rw [map_node, hasNeededId_node, hasNeededId_node, List.any_map]; congr 1
    exact list_any_congr fun c _ => hasNeededId_map f c

/-- What must hold of the children of a node of kind `k`. -/
structure KidsOk (k : σ.Kind) (cs : List (Tree σ F)) : Prop where
  kinds : ∀ c ∈ cs, σ.childRule k c.kind = true
  nonEmptyId : ∀ c ∈ cs, c.id ≠ some ""
  ids : ∀ c ∈ cs, (σ.rows k || c.hasNeededId) = true → c.id.isSome = true
  distinct : (cs.filterMap id).Nodup

/-- Every node of `t` keeps the rules and is less than `d` levels below it. -/
@[expose] def Within (d : Nat) (t : Tree σ F) : Prop :=
  ∀ p n, t.at? p = some n → p.length < d ∧ KidsOk n.kind n.kids

structure Valid (t : Tree σ F) : Prop where
  rootNonEmptyId : t.id ≠ some ""
  root : σ.needsId t.kind = true → t.id.isSome = true
  nodes : t.Within maxDepth

/-! ## Deciding them -/

@[expose] def childFault? (k : σ.Kind) (c : Tree σ F) : Option Problem :=
  if σ.childRule k c.kind = false then
    some ⟨[], if σ.kinds.all (!σ.childRule · c.kind) then .notRoot (σ.kindName c.kind)
              else .child (σ.kindName k) (σ.kindName c.kind)⟩
  else if c.id == some "" then some ⟨[], .emptyId⟩
  else if (σ.rows k || σ.needsId c.kind) = true ∧ c.id.isNone then some ⟨[], .noId (σ.kindName c.kind)⟩
  else if c.hasNeededId = true ∧ c.id.isNone then some ⟨[], .ancestorNoId (σ.kindName c.kind)⟩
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
  if t.id == some "" then some ⟨[], .emptyId⟩
  else if σ.needsId t.kind = true ∧ t.id.isNone then some ⟨[], .noId (σ.kindName t.kind)⟩
  else faultWithin maxDepth t

theorem firstFault_none {f : Tree σ F → Option Problem} : ∀ {cs : List (Tree σ F)} {i : Nat},
    firstFault f i cs = none ↔ ∀ c ∈ cs, f c = none
  | [], _ => by simp [firstFault]
  | c :: cs, i => by
    rw [firstFault]; split
    · next h => simp [h]
    · next h => simp [h, firstFault_none]

theorem kidsFault?_none {k : σ.Kind} {cs : List (Tree σ F)} : kidsFault? k cs = none ↔ KidsOk k cs := by
  have h1 : (∀ c ∈ cs, childFault? k c = none) ↔ (∀ c ∈ cs, σ.childRule k c.kind = true) ∧
      (∀ c ∈ cs, c.id ≠ some "") ∧
      ∀ c ∈ cs, (σ.rows k || c.hasNeededId) = true → c.id.isSome = true := by
    have e : ∀ c : Tree σ F, childFault? k c = none ↔ σ.childRule k c.kind = true ∧ c.id ≠ some "" ∧
        ((σ.rows k || c.hasNeededId) = true → c.id.isSome = true) := by
      intro c
      cases c with | node ck ci cd cp ch ccs =>
      simp only [childFault?, id, kind, hasNeededId_node]
      cases σ.childRule k ck <;> cases ci with
      | none => cases σ.rows k <;> cases σ.needsId ck <;> cases ccs.any hasNeededId <;> simp
      | some s => by_cases hs : s = "" <;> simp [hs]
    simp only [e]
    exact ⟨fun h => ⟨fun c hc => (h c hc).1, fun c hc => (h c hc).2.1, fun c hc => (h c hc).2.2⟩,
      fun h c hc => ⟨h.1 c hc, h.2.1 c hc, h.2.2 c hc⟩⟩
  rw [kidsFault?]; split
  · next h =>
    refine iff_of_false nofun fun o => ?_
    rw [firstFault_none.2 (h1.2 ⟨o.kinds, o.nonEmptyId, o.ids⟩)] at h; cases h
  · next h =>
    have := h1.1 (firstFault_none.1 h)
    rw [Option.map_eq_none_iff, twice?_none]
    exact ⟨fun d => ⟨this.1, this.2.1, this.2.2, d⟩, (·.distinct)⟩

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
  by_cases h0 : t.id = some ""
  · simp only [h0, beq_self_eq_true, ite_true]
    exact iff_of_false nofun fun v => v.rootNonEmptyId h0
  · simp only [beq_iff_eq, h0, ite_false]
    by_cases h : σ.needsId t.kind = true ∧ t.id.isNone
    · rw [ite_eq_left h]
      exact iff_of_false nofun fun v => by have := v.root h.1; simp_all
    · rw [ite_eq_right h, faultWithin_none]
      refine ⟨fun w => ⟨h0, fun hk => ?_, w⟩, (·.nodes)⟩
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
  · rintro ⟨h1, h2, h3, h4⟩
    exact ⟨by simpa using h1, by simpa using h2, by simpa using h3, e ▸ h4⟩
  · rintro ⟨h1, h2, h3, h4⟩
    exact ⟨by simpa using h1, by simpa using h2, by simpa using h3, e.symm ▸ h4⟩

theorem valid_map (f : (α : Type) → F α → G α) {t : Tree σ F} : (t.map f).Valid ↔ t.Valid := by
  have w : (t.map f).Within maxDepth ↔ t.Within maxDepth := by
    refine forall_congr' fun p => ?_
    rw [at?_map]
    cases t.at? p with
    | none => simp
    | some n => simp [kidsOk_map]
  constructor
  · rintro ⟨h0, h1, h2⟩; exact ⟨by simpa using h0, by simpa using h1, w.1 h2⟩
  · rintro ⟨h0, h1, h2⟩; exact ⟨by simpa using h0, by simpa using h1, w.2 h2⟩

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

theorem hasNeededId_of_find? {q : Path} : ∀ {t n : Tree σ F},
    t.find? q = some n → σ.needsId n.kind = true → t.hasNeededId = true := by
  induction q with
  | nil => intro t n hf hn; cases hf; exact hasNeededId_of_needsId hn
  | cons a q ih =>
    intro t n hf hn
    simp only [find?, Option.bind_eq_bind, Option.bind_eq_some_iff] at hf
    obtain ⟨c, hc, hf⟩ := hf
    have hcn := ih hf hn
    cases t with | node tk ti td tp th tcs =>
    rw [hasNeededId_node, Bool.or_eq_true]
    exact .inr (List.any_eq_true.2 ⟨c, mem_of_child? hc, hcn⟩)

/-- Every step on the way to a node that needs an id is a non-empty `id` step. -/
theorem find?_only_ids {q : Path} : ∀ {d : Nat} {t n : Tree σ F},
    t.Within d → t.find? q = some n → σ.needsId n.kind = true →
    ∀ a ∈ q, ∃ s, s ≠ "" ∧ a = .id s := by
  induction q with
  | nil => intro _ _ _ _ _ _ a ha; cases ha
  | cons a q ih =>
    intro d t n ht hf hn b hb
    simp only [find?, Option.bind_eq_bind, Option.bind_eq_some_iff] at hf
    obtain ⟨c, hc, hf⟩ := hf
    obtain ⟨d, rfl⟩ : ∃ d', d = d' + 1 := ⟨d - 1, by have := (ht [] t rfl).1; simp at this; omega⟩
    have ⟨hk, hcs⟩ := within_succ.1 ht
    have hcm := mem_of_child? hc
    have hcn := hasNeededId_of_find? hf hn
    have hci : c.id.isSome = true := hk.ids c hcm (by simp [hcn])
    have hcne : c.id ≠ some "" := hk.nonEmptyId c hcm
    rcases List.mem_cons.1 hb with rfl | hb
    · cases b with
      | id s =>
        have hcs' := (child?_id hc).2
        exact ⟨s, fun hs => hcne (hs ▸ hcs'), rfl⟩
      | «at» i =>
        simp only [child?] at hc
        split at hc
        · split at hc <;> cases hc; simp_all
        · cases hc
    · exact ih (hcs c hcm) hf hn b hb

/-- In a valid tree, the path of an edit event has only non-empty `id` steps. -/
theorem path_of_edit {t : Tree σ F} (h : t.Valid) {e : Event} {n : Tree σ F} (ht : t.target? e = some n)
    (hc : n.slotClass? e.slot = some .edit) : ∀ a ∈ e.path, ∃ s, s ≠ "" ∧ a = .id s := by
  have hn : σ.needsId n.kind = true := by
    simp only [slotClass?, Option.map_eq_some_iff] at hc
    obtain ⟨s, _, hs⟩ := hc; exact σ.needsId_of_edit hs
  simp only [target?, Option.filter_eq_some_iff] at ht
  exact find?_only_ids h.nodes ht.1 hn

/-- Touching an edit slot in a valid tree produces an event whose path has only non-empty `id` steps. -/
theorem touch?_edit_path {t : Tree σ F} (h : t.Valid) {frame : Nat} {p : List Nat} {slot : Nat} {body : ByteArray}
    {e : Event} (he : t.touch? frame p slot body = some e) {n : Tree σ F} (hn : t.at? p = some n)
    (hc : n.slotClass? slot = some .edit) : ∀ a ∈ e.path, ∃ s, s ≠ "" ∧ a = .id s := by
  have ht : t.target? e = some n := (target?_touch h he).trans hn
  have hslot : e.slot = slot := by
    simp only [touch?, Option.bind_eq_bind, Option.bind_eq_some_iff] at he
    obtain ⟨_, _, _, _, he⟩ := he
    cases he; rfl
  exact path_of_edit h ht (hslot ▸ hc)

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
      have : ∀ {q : Path} {a : Step} {t : Tree σ F} {d : Nat}, t.Within d → t.find? (a :: q) = some n →
          n.id.isSome = true := by
        intro q
        induction q with
        | nil =>
          intro a t d w hf
          simp only [find?, Option.bind_eq_bind, Option.bind_eq_some_iff] at hf
          obtain ⟨c, hc, hf⟩ := hf
          cases hf
          exact (w [] t rfl).2.ids n (mem_of_child? hc) (by simp [hasNeededId_of_needsId hn])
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
