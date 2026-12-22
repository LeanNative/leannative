module
prelude

public import LN.Core.Cmd
meta import Init

/-!
The pure runtime step `Rt.step` over any `Schema`, with a single safe gate for late user events
and compact kept-frame history.

## Late-event rule (#157)

- **Act slots** (tap, submit, dismiss, back, refresh, link, tab select): admitted only when the
  frame stamped on the event (`e.frame`) is still kept, the target node is found by ids in both
  the touched frame and the current view, and the message in the current view equals the message
  on the touched frame.
- **Edit slots** (text field/input, toggle, picker, disclosure, stepper): admitted whenever the
  target node is found by ids with the same kind in the current view, regardless of `e.frame`, so
  fast typing and continuous drags never lose updates.
- **Refusals** emit `Out.reject why s.frame s.wire`, giving the host the current frame number and
  wire so any optimistically changed control redraws to match the model.
- **Frame numbering:** a new frame number and `Out.present` are emitted only when `v'.toWire ≠ s.wire`.
  Kept frames store compact `ActTree` snapshots with range coalescing, so invisible ticks and 60 Hz
  display streams do not exhaust the kept-frame window.
- **Next-frame double taps:** once a first tap's update draws frame `f + 1`, a second tap stamped
  with `f + 1` is a fresh event on that frame and is NOT blocked by this rule. An app that starts
  an in-flight action must keep its own busy state (e.g. `sending := true`, rendering `onClick := none`)
  to prevent duplicate submits.
-/

public section

namespace LN

/-! ## Compact kept-frame snapshots (`ActTree`) -/

/-- The cached `.act` handler for one slot of a kept frame. For `Unit`-payload slots (`IsUnit`),
the resulting `Msg` is evaluated eagerly so no closure over the old `View` or `Model` is retained. -/
inductive ActSlot (α Msg : Type) where
  | none
  | unit (u : IsUnit α) (msg : Msg)
  | fn (f : α → Msg)

namespace ActSlot

@[expose] def isSome {α Msg : Type} : ActSlot α Msg → Bool
  | .none => false
  | _ => true

@[expose] def apply {α Msg : Type} : ActSlot α Msg → α → Option Msg
  | .none, _ => Option.none
  | .unit _ m, _ => some m
  | .fn f, v => some (f v)

@[expose] def ofHandler {σ : Schema} [Schema.Data σ] {Msg : Type}
    (k : σ.Kind) (p : σ.Props k) (s : σ.Slot k) (h : Handler Msg (σ.Payload k p s)) :
    ActSlot (σ.Payload k p s) Msg :=
  if σ.slotClass k s = .act then
    match h with
    | Option.none => .none
    | some f =>
      match Schema.Data.isUnit k p s with
      | some u => .unit u (f (cast u.eq.symm ()))
      | Option.none => .fn f
  else .none

private theorem cast_unit {α Msg : Type} (eq : α = Unit) (f : α → Msg) (v : α) :
    f (cast eq.symm ()) = f v := by
  cases eq; cases v; rfl

theorem apply_ofHandler {σ : Schema} [Schema.Data σ] {Msg : Type}
    {k : σ.Kind} {p : σ.Props k} {s : σ.Slot k} {h : Handler Msg (σ.Payload k p s)}
    (ha : σ.slotClass k s = .act) (v : σ.Payload k p s) :
    (ofHandler k p s h).apply v = h.map (· v) := by
  simp only [ofHandler, ha, ite_true]
  cases h with
  | none => rfl
  | some f =>
    cases Schema.Data.isUnit k p s with
    | none => rfl
    | some u => exact congrArg some (cast_unit u.eq f v)

@[expose] def same {α Msg : Type} [DecidableEq Msg] : ActSlot α Msg → ActSlot α Msg → Bool
  | .none, .none => true
  | .unit _ m₁, .unit _ m₂ => decide (m₁ = m₂)
  | _, _ => false

theorem same_apply {α Msg : Type} [DecidableEq Msg] {a b : ActSlot α Msg}
    (h : a.same b = true) (v : α) : a.apply v = b.apply v := by
  cases a <;> cases b <;> simp_all [same, apply]

end ActSlot

/-- A pruned view keeping only what `.act` dispatch needs:
- `.dead id`: a subtree with no active `.act` handler anywhere (drops `decor`, `props`, handlers, `kids`).
- `.branch id kids`: an internal node with active `.act` descendants but none of its own (drops `decor`, `props`, handlers).
- `.actNode k id p acts kids`: a node with at least one active `.act` slot, stored as a strict list of `ActSlot`s. -/
inductive ActTree (σ : Schema) (Msg : Type) where
  | dead (id : Option String)
  | branch (id : Option String) (kids : List (ActTree σ Msg))
  | actNode (kind : σ.Kind) (id : Option String) (props : σ.Props kind)
      (acts : List ((s : σ.Slot kind) × ActSlot (σ.Payload kind props s) Msg))
      (kids : List (ActTree σ Msg))

namespace ActTree

variable {σ : Schema} {Msg : Type}

@[expose] def id : ActTree σ Msg → Option String
  | .dead i | .branch i _ | .actNode _ i _ _ _ => i

@[expose] def isDead : ActTree σ Msg → Bool
  | .dead _ => true
  | _ => false

@[expose] def kids : ActTree σ Msg → List (ActTree σ Msg)
  | .dead _ => []
  | .branch _ cs | .actNode _ _ _ _ cs => cs

@[expose] def child? (cs : List (ActTree σ Msg)) : Step → Option (ActTree σ Msg)
  | .id s => cs.find? (·.id == some s)
  | .at i => match cs[i]? with
    | some c => if c.id.isNone then some c else none
    | none => none

@[expose] def find? : ActTree σ Msg → Path → Option (ActTree σ Msg)
  | t, [] => some t
  | t, s :: q => child? t.kids s >>= (find? · q)

section
variable [Schema.Data σ]

/-- Strict list of `.act` slots for a node's handler function. -/
@[expose] def buildSlots (k : σ.Kind) (p : σ.Props k)
    (h : (s : σ.Slot k) → Handler Msg (σ.Payload k p s)) :
    List ((s : σ.Slot k) × ActSlot (σ.Payload k p s) Msg) :=
  (σ.slots k).map fun s => ⟨s, ActSlot.ofHandler k p s (h s)⟩

/-- Look up slot `s` in a node's `acts` list. -/
@[expose] def lookupSlot {k : σ.Kind} {p : σ.Props k}
    (acts : List ((s : σ.Slot k) × ActSlot (σ.Payload k p s) Msg)) (s : σ.Slot k) :
    ActSlot (σ.Payload k p s) Msg :=
  match acts with
  | [] => .none
  | ⟨s', a⟩ :: rest =>
    if h : s' = s then h ▸ a else lookupSlot rest s

private theorem lookupSlot_map {k : σ.Kind} {p : σ.Props k}
    (f : (s : σ.Slot k) → ActSlot (σ.Payload k p s) Msg) :
    ∀ {l : List (σ.Slot k)} {s : σ.Slot k}, s ∈ l →
      lookupSlot (l.map fun x => (⟨x, f x⟩ : (x : σ.Slot k) × ActSlot (σ.Payload k p x) Msg)) s = f s
  | a :: as, s, h => by
    simp only [List.map_cons, lookupSlot]
    split
    · next e => cases e; rfl
    · next e => exact lookupSlot_map f ((List.mem_cons.1 h).resolve_left fun h' => e h'.symm)

theorem lookupSlot_buildSlots {k : σ.Kind} {p : σ.Props k}
    (h : (s : σ.Slot k) → Handler Msg (σ.Payload k p s)) (s : σ.Slot k) :
    lookupSlot (buildSlots k p h) s = ActSlot.ofHandler k p s (h s) :=
  lookupSlot_map _ (σ.slots_complete k s)

/-- Build a pruned `ActTree` from a `View`. -/
@[expose] def ofView : View σ Msg → ActTree σ Msg
  | .node k i _ p h cs =>
    let acts := buildSlots k p h
    let hasOwn := acts.any fun e => e.2.isSome
    let cs' := cs.map ofView
    if hasOwn then .actNode k i p acts cs'
    else if cs'.all isDead then .dead i
    else .branch i cs'

@[simp] theorem id_ofView : ∀ (v : View σ Msg), (ofView v).id = v.id
  | .node k i d p h cs => by
    unfold ofView; dsimp only
    split
    · rfl
    · split <;> rfl

/-- Dispatch an `.act` event against a kept `ActTree`. -/
@[expose] def dispatchAct (t : ActTree σ Msg) (e : Event) : Option Msg :=
  match t.find? e.path with
  | some (.actNode k _ p acts _) =>
    if σ.kindNo k == e.kind then
      match Schema.read k p e.slot e.body with
      | some ⟨s, v⟩ => (lookupSlot acts s).apply v
      | none => none
    else none
  | _ => none

private theorem child?_ofView (cs : List (View σ Msg)) (s : Step) :
    child? (cs.map ofView) s = (Tree.child? cs s).map ofView := by
  cases s with
  | id name =>
    simp only [child?, Tree.child?, List.find?_map]
    congr 2; funext c; simp
  | «at» idx =>
    simp only [child?, Tree.child?, List.getElem?_map]
    cases cs[idx]? with
    | none => rfl
    | some c => simp only [Option.map_some, id_ofView]; split <;> rfl

/-- If `ofView v` is `.dead`, no descendant in `v` has an active `.act` handler. -/
private theorem dead_no_act : ∀ {v : View σ Msg}, (ofView v).isDead = true →
    ∀ {e : Event} {n : View σ Msg}, v.target? e = some n → n.slotClass? e.slot = some .act →
      n.fire e.slot e.body = none
  | .node k i d p h cs, hd, e, n, ht, hcls => by
    simp only [ofView] at hd
    split at hd
    · simp [isDead] at hd
    · next hno =>
      split at hd
      · next hall =>
        cases hq : e.path with
        | nil =>
          simp only [Tree.target?, hq, Tree.find?, Option.filter_some] at ht
          split at ht <;> cases ht
          simp only [Tree.fire]
          cases hread : Schema.read k p e.slot e.body with
          | none => rfl
          | some sv =>
            rcases sv with ⟨s, val⟩
            have hact : σ.slotClass k s = .act := by
              have hslot : (σ.slots k)[e.slot]? = some s := (Schema.read_eq_some.1 hread).1
              rw [Tree.slotClass?, Tree.kind, hslot] at hcls
              exact Option.some.inj hcls
            have hnot : (ActSlot.ofHandler k p s (h s)).isSome = false := by
              have hmem : (⟨s, ActSlot.ofHandler k p s (h s)⟩ : (x : σ.Slot k) × ActSlot (σ.Payload k p x) Msg) ∈ buildSlots k p h :=
                List.mem_map.2 ⟨s, σ.slots_complete k s, rfl⟩
              have := List.any_eq_false.1 (Bool.eq_false_iff.2 hno) _ hmem
              exact Bool.eq_false_iff.2 this
            simp only [ActSlot.ofHandler, hact, ite_true] at hnot
            cases hh : h s with
            | none => simp [hh]
            | some f =>
              rw [hh] at hnot
              cases hu : Schema.Data.isUnit k p s <;> simp [hu, ActSlot.isSome] at hnot
        | cons step rest =>
          simp only [Tree.target?, hq, Tree.find?, Option.bind_eq_bind, Option.filter_eq_some_iff,
            Option.bind_eq_some_iff] at ht
          obtain ⟨⟨c, hc, hfind⟩, hk⟩ := ht
          have hcm : c ∈ cs := Tree.mem_of_child? hc
          have hcd : (ofView c).isDead = true :=
            List.all_eq_true.1 hall (ofView c) (List.mem_map.2 ⟨c, hcm, rfl⟩)
          let e' : Event := { e with path := rest }
          have ht' : c.target? e' = some n := by
            simp only [Tree.target?, e', Option.filter_eq_some_iff]
            exact ⟨hfind, hk⟩
          exact dead_no_act (e := e') hcd ht' hcls
      · simp [isDead] at hd

private theorem dispatchAct_ofView_aux : ∀ (q : Path) (v : View σ Msg) (e : Event),
    e.path = q →
    (∀ n, v.target? e = some n → n.slotClass? e.slot = some .act) →
    (ofView v).dispatchAct e = v.dispatch e
  | [], .node k i d p h cs, e, hq, hcls => by
    have hact_eq : ∀ s, (σ.slots k)[e.slot]? = some s → σ.kindNo k = e.kind → σ.slotClass k s = .act := by
      intro s hs hk
      have ht : (Tree.node k i d p h cs).target? e = some (.node k i d p h cs) := by
        simp [Tree.target?, hq, Tree.find?, Tree.kind, hk]
      have hc := hcls _ ht
      rw [Tree.slotClass?, Tree.kind, hs] at hc
      exact Option.some.inj hc
    unfold dispatchAct Tree.dispatch
    rw [hq, find?, Tree.target?, hq, Tree.find?]
    simp only [Option.filter_some, Tree.kind]
    cases hkeq : (σ.kindNo k == e.kind) with
    | false =>
      simp only [Bool.false_eq_true, ite_false, Option.bind_eq_bind, Option.bind_none]
      unfold ofView; dsimp only
      by_cases hown : ((buildSlots k p h).any fun x => x.2.isSome) = true
      · rw [ite_eq_left hown]; simp [hkeq]
      · rw [ite_eq_right hown]
        by_cases hall : ((cs.map ofView).all isDead) = true <;> simp [hall]
    | true =>
      have hk : σ.kindNo k = e.kind := beq_iff_eq.1 hkeq
      simp only [ite_true, Option.bind_eq_bind, Option.bind_some]
      unfold ofView; dsimp only
      by_cases hown : ((buildSlots k p h).any fun x => x.2.isSome) = true
      · rw [ite_eq_left hown]
        simp only [hkeq, ite_true, Tree.fire]
        cases hread : Schema.read k p e.slot e.body with
        | none => rfl
        | some sv =>
          rcases sv with ⟨s, val⟩
          have hs := (Schema.read_eq_some.1 hread).1
          simp only [lookupSlot_buildSlots, ActSlot.apply_ofHandler (hact_eq s hs hk)]
      · have hnone : (Tree.node k i d p h cs).fire e.slot e.body = none := by
          simp only [Tree.fire]
          cases hread : Schema.read k p e.slot e.body with
          | none => rfl
          | some sv =>
            rcases sv with ⟨s, val⟩
            have hs := (Schema.read_eq_some.1 hread).1
            have hact := hact_eq s hs hk
            have hmem : (⟨s, ActSlot.ofHandler k p s (h s)⟩ : (x : σ.Slot k) × ActSlot (σ.Payload k p x) Msg) ∈ buildSlots k p h :=
              List.mem_map.2 ⟨s, σ.slots_complete k s, rfl⟩
            have hnot := List.any_eq_false.1 (Bool.eq_false_iff.2 hown) _ hmem
            simp only [ActSlot.ofHandler, hact, ite_true] at hnot
            cases hh : h s with
            | none => simp [hh]
            | some f =>
              rw [hh] at hnot
              cases hu : Schema.Data.isUnit k p s <;> simp [hu, ActSlot.isSome] at hnot
        rw [ite_eq_right hown, hnone]
        by_cases hall : ((cs.map ofView).all isDead) = true <;> simp [hall]
  | step :: rest, .node k i d p h cs, e, hq, hcls => by
    let e' : Event := { e with path := rest }
    have hstep_branch : ∀ (a : ActTree σ Msg), a.kids = cs.map ofView →
        a.dispatchAct e = (Tree.node k i d p h cs).dispatch e := by
      intro a hkids
      unfold dispatchAct
      rw [hq, find?, hkids, child?_ofView]
      unfold Tree.dispatch Tree.target?
      rw [hq, Tree.find?]
      simp only [Tree.kids]
      cases hc : Tree.child? cs step with
      | none => simp
      | some c =>
        simp only [Option.map_some]
        have hcls' : ∀ n, c.target? e' = some n → n.slotClass? e'.slot = some .act := by
          intro n hn
          apply hcls n
          simp only [Tree.target?, hq, Tree.find?, Tree.kids, hc]
          simpa [Tree.target?, e'] using hn
        have ih := dispatchAct_ofView_aux rest c e' rfl hcls'
        simpa [dispatchAct, Tree.dispatch, Tree.target?, e'] using ih
    have hof : ofView (.node k i d p h cs) =
        let acts := buildSlots k p h
        let hasOwn := acts.any fun x => x.2.isSome
        let cs' := cs.map ofView
        if hasOwn then .actNode k i p acts cs'
        else if cs'.all isDead then .dead i
        else .branch i cs' := by
      unfold ofView; rfl
    rw [hof]
    dsimp only
    split
    · exact hstep_branch _ rfl
    · next hno =>
      split
      · next hall =>
        have hlhs : (ActTree.dead (σ := σ) (Msg := Msg) i).dispatchAct e = none := by
          cases step <;> simp [dispatchAct, hq, find?, kids, child?]
        rw [hlhs]
        unfold Tree.dispatch
        cases ht : (Tree.node k i d p h cs).target? e with
        | none => rfl
        | some n =>
          have hdead : (ofView (.node k i d p h cs)).isDead = true := by
            rw [hof]; dsimp only
            rw [ite_eq_right hno, ite_eq_left hall]; rfl
          exact (dead_no_act hdead ht (hcls n ht)).symm
      · exact hstep_branch _ rfl

/-- On any `.act` event, dispatching on the kept `ActTree` gives the exact same result as dispatching on `v`. -/
theorem dispatchAct_ofView (v : View σ Msg) (e : Event)
    (hcls : ∀ n, v.target? e = some n → n.slotClass? e.slot = some .act) :
    (ofView v).dispatchAct e = v.dispatch e :=
  dispatchAct_ofView_aux e.path v e rfl hcls

/-! ### Comparing two `ActTree`s for range coalescing -/

@[expose] def sameSlots [DecidableEq Msg] {k : σ.Kind} {p : σ.Props k} :
    List ((s : σ.Slot k) × ActSlot (σ.Payload k p s) Msg) →
    List ((s : σ.Slot k) × ActSlot (σ.Payload k p s) Msg) → Bool
  | [], [] => true
  | ⟨s₁, a₁⟩ :: r₁, ⟨s₂, a₂⟩ :: r₂ =>
    if h : s₁ = s₂ then (h ▸ a₁).same a₂ && sameSlots r₁ r₂ else false
  | _, _ => false

theorem sameSlots_lookup [DecidableEq Msg] {k : σ.Kind} {p : σ.Props k} :
    ∀ {l₁ l₂ : List ((s : σ.Slot k) × ActSlot (σ.Payload k p s) Msg)},
      sameSlots l₁ l₂ = true → ∀ s v, (lookupSlot l₁ s).apply v = (lookupSlot l₂ s).apply v
  | [], [], _, _, _ => rfl
  | ⟨s₁, a₁⟩ :: r₁, ⟨s₂, a₂⟩ :: r₂, h, s, v => by
    simp only [sameSlots] at h
    split at h
    · next heq =>
      subst heq
      simp only [Bool.and_eq_true] at h
      simp only [lookupSlot]
      split
      · next hs => subst hs; exact ActSlot.same_apply h.1 v
      · exact sameSlots_lookup h.2 s v
    · cases h

mutual
/-- Structural equivalence of two `ActTree`s whose `.act` slots are all `Unit`-payload (or `none`). -/
@[expose] def same [DecidableEq Msg] : ActTree σ Msg → ActTree σ Msg → Bool
  | .dead i₁, .dead i₂ => decide (i₁ = i₂)
  | .branch i₁ cs₁, .branch i₂ cs₂ => decide (i₁ = i₂) && sameAll cs₁ cs₂
  | .actNode k₁ i₁ p₁ a₁ cs₁, .actNode k₂ i₂ p₂ a₂ cs₂ =>
    if hk : k₁ = k₂ then
      match k₂, hk, p₂, a₂ with
      | _, rfl, p₂, a₂ =>
        if hp : p₁ = p₂ then
          match p₂, hp, a₂ with
          | _, rfl, a₂ => decide (i₁ = i₂) && sameSlots a₁ a₂ && sameAll cs₁ cs₂
        else false
    else false
  | _, _ => false

@[expose] def sameAll [DecidableEq Msg] : List (ActTree σ Msg) → List (ActTree σ Msg) → Bool
  | [], [] => true
  | a :: as, b :: bs => same a b && sameAll as bs
  | _, _ => false
end

theorem same_id [DecidableEq Msg] {a b : ActTree σ Msg} (h : same a b = true) : a.id = b.id := by
  cases a <;> cases b <;> simp only [same] at h
  · exact of_decide_eq_true h
  · cases h
  · cases h
  · cases h
  · simp only [Bool.and_eq_true, decide_eq_true_eq] at h; exact h.1
  · cases h
  · cases h
  · cases h
  · split at h
    · next hk =>
      subst hk; dsimp only at h
      split at h
      · next hp =>
        subst hp; dsimp only at h
        simp only [Bool.and_eq_true, decide_eq_true_eq] at h; exact h.1.1
      · cases h
    · cases h

private theorem sameAll_child? [DecidableEq Msg] : ∀ {cs₁ cs₂ : List (ActTree σ Msg)},
    sameAll cs₁ cs₂ = true → ∀ step,
      (child? cs₁ step = none ∧ child? cs₂ step = none) ∨
      ∃ c₁ c₂, child? cs₁ step = some c₁ ∧ child? cs₂ step = some c₂ ∧ same c₁ c₂ = true
  | [], [], _, step => by cases step <;> exact .inl ⟨rfl, rfl⟩
  | [], _ :: _, h, _ => by cases h
  | _ :: _, [], h, _ => by cases h
  | a :: as, b :: bs, h, step => by
    simp only [sameAll, Bool.and_eq_true] at h
    have hid : a.id = b.id := same_id h.1
    cases step with
    | id name =>
      simp only [child?, List.find?_cons, hid]
      cases (b.id == some name) with
      | true => exact .inr ⟨a, b, rfl, rfl, h.1⟩
      | false => exact sameAll_child? h.2 (.id name)
    | «at» idx =>
      cases idx with
      | zero =>
        simp only [child?, List.getElem?_cons_zero, hid]
        cases b.id.isNone with
        | true => exact .inr ⟨a, b, rfl, rfl, h.1⟩
        | false => exact .inl ⟨rfl, rfl⟩
      | succ idx =>
        simpa [child?] using sameAll_child? h.2 (.at idx)

private theorem same_kids [DecidableEq Msg] {a b : ActTree σ Msg} (h : same a b = true) :
    sameAll a.kids b.kids = true := by
  cases a <;> cases b <;> simp only [same, kids] at h ⊢
  · rfl
  · cases h
  · cases h
  · cases h
  · simp only [Bool.and_eq_true] at h; exact h.2
  · cases h
  · cases h
  · cases h
  · split at h
    · next hk =>
      subst hk; dsimp only at h
      split at h
      · next hp => subst hp; dsimp only at h; simp only [Bool.and_eq_true] at h; exact h.2
      · cases h
    · cases h

private theorem same_find? [DecidableEq Msg] : ∀ (q : Path) {a b : ActTree σ Msg},
    same a b = true →
    (a.find? q = none ∧ b.find? q = none) ∨
    ∃ x y, a.find? q = some x ∧ b.find? q = some y ∧ same x y = true
  | [], a, b, h => .inr ⟨a, b, rfl, rfl, h⟩
  | step :: q, a, b, h => by
    simp only [find?]
    rcases sameAll_child? (same_kids h) step with ⟨h1, h2⟩ | ⟨c₁, c₂, h1, h2, hsame⟩
    · exact .inl ⟨by simp [h1], by simp [h2]⟩
    · simp only [h1, h2]; exact same_find? q hsame

/-- If `ActTree.same a b = true`, then `a` and `b` dispatch every event identically. -/
theorem same_dispatch [DecidableEq Msg] {a b : ActTree σ Msg} (h : same a b = true) (e : Event) :
    a.dispatchAct e = b.dispatchAct e := by
  unfold dispatchAct
  rcases same_find? e.path h with ⟨h1, h2⟩ | ⟨x, y, h1, h2, hxy⟩
  · simp [h1, h2]
  · rw [h1, h2]
    cases x <;> cases y <;> simp only [same] at hxy
    · rfl
    · cases hxy
    · cases hxy
    · cases hxy
    · rfl
    · cases hxy
    · cases hxy
    · cases hxy
    · split at hxy
      · next hk =>
        subst hk; dsimp only at hxy
        split at hxy
        · next hp =>
          subst hp; dsimp only at hxy
          simp only [Bool.and_eq_true] at hxy
          dsimp only
          cases (σ.kindNo _ == e.kind) with
          | false => rfl
          | true =>
            cases Schema.read (σ := σ) _ _ e.slot e.body with
            | none => rfl
            | some sv => exact sameSlots_lookup hxy.1.2 sv.1 sv.2
        · cases hxy
      · cases hxy

end
end ActTree

/-! ## Application, runtime state, and `Rt.step` -/

structure Env where
  width : UInt32 := 390
  dark : Bool := false
  deriving @[expose] DecidableEq, Repr

structure App (σ : Schema) (Model Msg : Type) where
  init : Model × Cmd Msg
  update : Msg → Model → Model × Cmd Msg
  view : Env → Model → View σ Msg
  subs : Model → List (Sub Msg) := fun _ => []

inductive Input where
  | event (e : Event)
  | signal (id : Nat) (x : Signal)
  | sub (id : Nat) (v : ByteArray)
  | env (e : Env)

/-- A contiguous inclusive range `[lo, hi]` of presented frame numbers sharing one `ActTree`. -/
structure FrameSpan (σ : Schema) (Msg : Type) where
  lo : Nat
  hi : Nat
  tree : ActTree σ Msg

/-- How many distinct past `ActTree` transitions are retained behind `current`. -/
@[expose] def keep : Nat := 8

structure RtState (σ : Schema) (Model Msg : Type) where
  env : Env
  model : Model
  view : View σ Msg
  wire : Wire σ
  /-- Current frame number on the glass. Increments only when `wire` changes. -/
  frame : Nat := 0
  /-- Span covering the current frame (and any consecutive frames with an equivalent `ActTree`). -/
  current : FrameSpan σ Msg
  /-- Earlier distinct `ActTree` spans, newest first, length `≤ keep`. -/
  past : List (FrameSpan σ Msg) := []
  book : Book Msg := {}

namespace RtState

variable {σ : Schema} [Schema.Data σ] {Model Msg : Type}

/-- Look up the kept `ActTree` for frame number `f`. -/
@[expose] def findFrame? (s : RtState σ Model Msg) (f : Nat) : Option (ActTree σ Msg) :=
  if s.current.lo ≤ f ∧ f ≤ s.current.hi then some s.current.tree
  else (s.past.find? fun sp => sp.lo ≤ f && f ≤ sp.hi).map FrameSpan.tree

/-- Recompute `view` and `wire`. Only increments `frame` and emits `Out.present` when `wire` changed;
coalesces into `current` when `ActTree.same` holds so 60 Hz display streams do not evict `past`. -/
@[expose] def repaint [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) :
    RtState σ Model Msg × List (Out σ) :=
  let v' := app.view s.env s.model
  let w' := v'.toWire
  if w' = s.wire then
    ({ s with view := v' }, [])
  else
    let f' := s.frame + 1
    let snap' := ActTree.ofView v'
    let (cur', past') :=
      if ActTree.same snap' s.current.tree then
        ({ s.current with hi := f' }, s.past)
      else
        ({ lo := f', hi := f', tree := snap' }, (s.current :: s.past).take keep)
    ({ s with view := v', wire := w', frame := f', current := cur', past := past' },
     [.present f' w'])

/-- Settle commands and subscriptions against `b`. -/
@[expose] def settle (app : App σ Model Msg) (b : Book Msg) (m : Model) (c : Cmd Msg) :
    Book Msg × List Ask :=
  let r := b.acts c
  let r' := r.1.sync ((app.subs m).map Sub.key)
  (r'.1, r.2 ++ r'.2)

/-- Run `update` once, settle commands/subscriptions, and repaint if wire changed. -/
@[expose] def turn [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) (m : Msg) :
    RtState σ Model Msg × Array (Out σ) :=
  let u := app.update m s.model
  let r := settle app s.book u.1 u.2
  let p := repaint app { s with model := u.1, book := r.1 }
  (p.1, (r.2.map Out.ask ++ p.2).toArray)

/-- Deliver a subscription value only when the id is live and its key is unambiguous (not duplicated). -/
@[expose] def heard (app : App σ Model Msg) (s : RtState σ Model Msg) (id : Nat) (v : ByteArray) :
    Option Msg :=
  s.book.live.find? (·.2 == id) >>= fun l =>
    match (app.subs s.model).filter (·.key == l.1) with
    | [q] => some (q.k v)
    | _ => none

end RtState

namespace Rt

variable {σ : Schema} [Schema.Data σ] {Model Msg : Type}

/-- The single late-event gate (#157):
- `.edit`: accepted whenever the node is found by ids with the same kind in `s.view`.
- `.act`: accepted only when `e.frame` is kept, the node is found by ids in both frames,
  and the message now equals the message then.
Note: a second tap on the *next* frame (after the first tap's view is drawn) is a fresh tap on
that frame and is not blocked here; apps need their own busy state for in-flight actions. -/
@[expose] def admit [DecidableEq Msg] (s : RtState σ Model Msg) (e : Event) : Except Reject Msg :=
  match s.view.target? e with
  | none => .error .gone
  | some n =>
    match n.slotClass? e.slot with
    | none => .error .badEvent
    | some .edit =>
      match n.fire e.slot e.body with
      | some msgNow => .ok msgNow
      | none => .error .changed
    | some .act =>
      match n.fire e.slot e.body with
      | none => .error .changed
      | some msgNow =>
        match s.findFrame? e.frame with
        | none => .error .stale
        | some oldTree =>
          match oldTree.dispatchAct e with
          | some msgThen => if msgNow = msgThen then .ok msgNow else .error .changed
          | none => .error .changed

@[expose] def start (app : App σ Model Msg) (env : Env) : RtState σ Model Msg × Array (Out σ) :=
  let v0 := app.view env app.init.1
  let w0 := v0.toWire
  let r := RtState.settle app {} app.init.1 app.init.2
  let s0 : RtState σ Model Msg := {
    env
    model := app.init.1
    view := v0
    wire := w0
    frame := 0
    current := { lo := 0, hi := 0, tree := ActTree.ofView v0 }
    past := []
    book := r.1
  }
  (s0, (r.2.map Out.ask ++ [Out.present 0 w0]).toArray)

@[expose] def step [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) :
    Input → RtState σ Model Msg × Array (Out σ)
  | .event e =>
    match admit s e with
    | .ok m => s.turn app m
    | .error why => (s, #[.reject why s.frame s.wire])
  | .signal id x =>
    match s.book.hear id x with
    | some m => ({ s with book := s.book.drop id }).turn app m
    | none => (s, #[])
  | .sub id v =>
    match s.heard app id v with
    | some m => s.turn app m
    | none => (s, #[])
  | .env e =>
    let p := RtState.repaint app { s with env := e }
    (p.1, p.2.toArray)

end Rt

end LN
