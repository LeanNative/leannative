module
prelude

public import LN.Core.Rt
public import LN.Core.Sat
meta import Init

/-!
Theorems about `Rt.step` over any `Schema` and `App`:
- Well-formedness and coherence (`RtState.WF`, `start_wf`, `step_wf`, `reach_wf`)
- At most one update per step (`step_some`, `step_none`, `step_model`)
- Safe late-event gate tied directly to `e.path` (`admit_dispatch`, `admit_edit_path`, `act_origin`)
- At-most-once completion, scope cancellation, and muted subscriptions (`once`, `cancelled`, `mute_forever`)
- Output guarantees (`start_present`, `step_present`, `step_reject`, `step_requests`, `step_stops`)
- End-to-end trace origin with exact counter/request witness (`Issued`, `Spec.trace_origin`)
-/

public section

namespace LN

variable {σ : Schema} [Schema.Data σ] {Model Msg : Type}

/-! ## One step: at most one update -/

namespace Rt

/-- The message a step runs (at most one). -/
@[expose] def msg? [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) : Input → Option Msg
  | .event e => (admit s e).toOption
  | .signal id x => s.book.hear id x
  | .sub id v => s.heard app id v
  | .env _ => none

/-- State preparation done before `turn`. -/
@[expose] def prep (s : RtState σ Model Msg) : Input → RtState σ Model Msg
  | .signal id _ => { s with book := s.book.drop id }
  | _ => s

theorem step_some [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg} {i : Input} {m : Msg}
    (h : msg? app s i = some m) : step app s i = (prep s i).turn app m := by
  cases i with
  | event e =>
    simp only [msg?, step, prep] at h ⊢
    cases ha : admit s e with
    | error why => simp [ha, Except.toOption] at h
    | ok m' => simp [ha, Except.toOption] at h; subst h; rfl
  | signal id x => simp only [msg?, step, prep] at h ⊢; rw [h]
  | sub id v => simp only [msg?, step, prep] at h ⊢; rw [h]
  | env e => simp [msg?] at h

theorem step_none [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg} {i : Input}
    (h : msg? app s i = none) :
    (step app s i).1 = s ∨
    ∃ e, i = .env e ∧ (step app s i).1 = (RtState.repaint app { s with env := e }).1 := by
  cases i with
  | event e =>
    simp only [msg?, step] at h ⊢
    cases ha : admit s e with
    | error why => exact .inl rfl
    | ok m => simp [ha, Except.toOption] at h
  | signal id x => simp only [msg?, step] at h ⊢; rw [h]; exact .inl rfl
  | sub id v => simp only [msg?, step] at h ⊢; rw [h]; exact .inl rfl
  | env e => exact .inr ⟨e, rfl, rfl⟩

theorem step_model [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) (i : Input) :
    (step app s i).1.model = match msg? app s i with
      | some m => (app.update m s.model).1
      | none => s.model := by
  cases hm : msg? app s i with
  | some m =>
    rw [step_some hm]
    simp only [RtState.turn, RtState.repaint]
    split <;> cases i <;> rfl
  | none =>
    rcases step_none hm with h | ⟨e, _, h⟩
    · rw [h]
    · rw [h]; simp only [RtState.repaint]; split <;> rfl

theorem step_reject [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg} {e : Event} {why : Reject}
    (h : admit s e = .error why) : step app s (.event e) = (s, #[.reject why s.frame s.wire]) := by
  simp [step, h]

/-! ## Gate theorems (tying admitted events directly to `e.path`) -/

theorem admit_dispatch [DecidableEq Msg] {s : RtState σ Model Msg} {e : Event} {m : Msg}
    (h : admit s e = .ok m) : s.view.dispatch e = some m := by
  unfold admit at h
  cases ht : s.view.target? e with
  | none => rw [ht] at h; cases h
  | some n =>
    rw [ht] at h; dsimp only at h
    cases hc : n.slotClass? e.slot with
    | none => rw [hc] at h; cases h
    | some cls =>
      rw [hc] at h
      cases cls with
      | edit =>
        cases hf : n.fire e.slot e.body with
        | none => rw [hf] at h; cases h
        | some msgNow =>
          rw [hf] at h; cases h
          simp [Tree.dispatch, ht, hf]
      | act =>
        cases hf : n.fire e.slot e.body with
        | none => rw [hf] at h; cases h
        | some msgNow =>
          rw [hf] at h; dsimp only at h
          cases hfr : s.findFrame? e.frame with
          | none => rw [hfr] at h; cases h
          | some oldTree =>
            rw [hfr] at h; dsimp only at h
            cases hd : oldTree.dispatchAct e with
            | none => rw [hd] at h; cases h
            | some msgThen =>
              rw [hd] at h; dsimp only at h
              split at h <;> cases h
              simp [Tree.dispatch, ht, hf]

theorem admit_advertises [DecidableEq Msg] {s : RtState σ Model Msg} {e : Event} {m : Msg}
    (h : admit s e = .ok m) : s.view.toWire.advertises e = true :=
  (Tree.advertises_iff s.view e).2 (by simp [admit_dispatch h])

theorem admit_edit_path [DecidableEq Msg] {s : RtState σ Model Msg} (hv : s.view.Valid) {e : Event} {m : Msg}
    (_h : admit s e = .ok m) (hc : (s.view.target? e).bind (·.slotClass? e.slot) = some .edit) :
    ∀ a ∈ e.path, ∃ id, id ≠ "" ∧ a = .id id := by
  cases ht : s.view.target? e with
  | none => simp [ht] at hc
  | some n =>
    rw [ht, Option.bind_some] at hc
    exact Tree.path_of_edit hv ht hc

theorem admit_act_frame [DecidableEq Msg] {s : RtState σ Model Msg} {e : Event} {m : Msg}
    (h : admit s e = .ok m) (hc : (s.view.target? e).bind (·.slotClass? e.slot) = some .act) :
    ∃ oldTree, s.findFrame? e.frame = some oldTree ∧ oldTree.dispatchAct e = some m := by
  unfold admit at h
  cases ht : s.view.target? e with
  | none => rw [ht] at h; cases h
  | some n =>
    rw [ht] at h hc; dsimp only at h
    rw [Option.bind_some] at hc
    rw [hc] at h; dsimp only at h
    cases hf : n.fire e.slot e.body with
    | none => rw [hf] at h; cases h
    | some msgNow =>
      rw [hf] at h; dsimp only at h
      cases hfr : s.findFrame? e.frame with
      | none => rw [hfr] at h; cases h
      | some oldTree =>
        rw [hfr] at h; dsimp only at h
        cases hd : oldTree.dispatchAct e with
        | none => rw [hd] at h; cases h
        | some msgThen =>
          rw [hd] at h; dsimp only at h
          split at h <;> cases h
          next heq => exact ⟨oldTree, rfl, heq ▸ hd⟩

end Rt

/-! ## Book invariants and output lemmas -/

namespace Book

/-- Every number in use is below `next`, no two waits share an id, and `live` matches `keys`. -/
structure WF (b : Book Msg) (keys : List SubKey) : Prop where
  waits_lt : ∀ w ∈ b.waits, w.id < b.next
  uniq : ∀ v ∈ b.waits, ∀ w ∈ b.waits, v.id = w.id → v = w
  live_lt : ∀ l ∈ b.live, l.2 < b.next
  live_iff : ∀ k, (∃ id, (k, id) ∈ b.live) ↔ k ∈ keys

theorem acts_next_le : ∀ (as : Cmd Msg) (b : Book Msg), b.next ≤ (b.acts as).1.next
  | [], _ => Nat.le_refl _
  | a :: as, b =>
    Nat.le_trans (by cases a <;> simp [act, await]) (acts_next_le as (b.act a).1)

theorem acts_wf {keys : List SubKey} (as : Cmd Msg) : ∀ {b : Book Msg}, b.WF keys → (b.acts as).1.WF keys := by
  induction as with
  | nil => exact id
  | cons a as ih =>
    intro b h
    refine ih ?_
    obtain ⟨h1, h2, h3, h4⟩ := h
    cases a <;> constructor <;> grind [act, await]

theorem sync_wf {b : Book Msg} {keys : List SubKey} (want : List SubKey) (h : b.WF keys) :
    (b.sync want).1.WF want := by
  obtain ⟨h1, h2, h3, h4⟩ := h
  refine ⟨fun w hw => Nat.lt_of_lt_of_le (h1 w hw) (Nat.le_add_right ..), h2, ?_, ?_⟩
  · intro l hl
    simp only [sync, List.mem_append, List.mem_filter] at hl ⊢
    rcases hl with hl | hl
    · exact Nat.lt_of_lt_of_le (h3 l hl.1) (Nat.le_add_right ..)
    · obtain ⟨k, i⟩ := l; have := List.mem_zipIdx hl; grind
  · intro k
    simp only [sync, List.mem_append, List.mem_filter, List.contains_iff_mem]
    constructor
    · rintro ⟨id, h | h⟩
      · exact h.2
      · have := List.fst_mem_of_mem_zipIdx h; simp at this; exact this.1
    · intro hk
      by_cases hl : ∃ id, (k, id) ∈ b.live
      · obtain ⟨id, hl⟩ := hl; exact ⟨id, .inl ⟨hl, hk⟩⟩
      · have hm : k ∈ (want.filter fun k => !b.live.any (·.1 == k)).eraseDups := by
          simp only [List.mem_eraseDups, List.mem_filter, hk, true_and, Bool.not_eq_true', List.any_eq_false, beq_iff_eq]
          rintro ⟨k', id⟩ hk' rfl; exact hl ⟨id, hk'⟩
        obtain ⟨n, hn, e⟩ := List.getElem_of_mem hm
        exact ⟨b.next + n, .inr (List.mem_iff_getElem?.2 ⟨n, by simp [List.getElem?_zipIdx, List.getElem?_eq_getElem hn, e]⟩)⟩

theorem drop_wf {b : Book Msg} {keys : List SubKey} (id : Nat) (h : b.WF keys) : (b.drop id).WF keys :=
  ⟨fun w hw => h.1 w (List.mem_filter.1 hw).1,
   fun v hv w hw => h.2 v (List.mem_filter.1 hv).1 w (List.mem_filter.1 hw).1, h.3, h.4⟩

theorem hear_some {b : Book Msg} {id : Nat} {x : Signal} {m : Msg} (h : b.hear id x = some m) :
    ∃ w ∈ b.waits, w.id = id ∧ w.want.on x = some m := by
  simp only [hear, Option.bind_eq_bind, Option.bind_eq_some_iff] at h
  obtain ⟨w, hw, hx⟩ := h
  exact ⟨w, List.mem_of_find?_eq_some hw, by simpa using List.find?_some hw, hx⟩

/-- A wait number that was allocated and is no longer outstanding. -/
@[expose] def Gone (b : Book Msg) (id : Nat) : Prop := id < b.next ∧ ∀ w ∈ b.waits, w.id ≠ id

theorem acts_gone (id : Nat) (as : Cmd Msg) : ∀ {b : Book Msg}, b.Gone id → (b.acts as).1.Gone id := by
  induction as with
  | nil => exact fun h => h
  | cons a as ih =>
    intro b h; refine ih ?_
    obtain ⟨h1, h2⟩ := h
    cases a <;> simp only [act, await, Gone, List.mem_cons, List.mem_filter] <;> grind

theorem acts_cancel {id : Nat} {sc : ScopeId} (as : Cmd Msg) : ∀ {b : Book Msg}, id < b.next →
    (∀ w ∈ b.waits, w.id = id → w.scope = sc) → .cancel sc ∈ as → (b.acts as).1.Gone id := by
  induction as with
  | nil => intro b _ _ h; cases h
  | cons a as ih =>
    intro b h1 h2 h
    by_cases e : a = .cancel sc
    · subst e; exact acts_gone id as ⟨h1, by simp only [act, List.mem_filter]; grind⟩
    · refine ih ?_ ?_ (by grind) <;> cases a <;> simp only [act, await, List.mem_cons, List.mem_filter] <;> grind

/-- A subscription number that was allocated and is not currently live. -/
@[expose] def Mute (b : Book Msg) (id : Nat) : Prop := id < b.next ∧ ∀ l ∈ b.live, l.2 ≠ id

omit [Schema.Data σ] in
theorem settle_mute {app : App σ Model Msg} {b : Book Msg} {id : Nat} (h : b.Mute id) (m : Model) (c : Cmd Msg) :
    (RtState.settle app b m c).1.Mute id := by
  have acts (as : Cmd Msg) : ∀ {b : Book Msg}, b.Mute id → (b.acts as).1.Mute id := by
    induction as with
    | nil => exact fun h => h
    | cons a as ih =>
      intro b h; refine ih ?_
      cases a <;> first | exact h | exact ⟨Nat.lt_succ_of_lt h.1, h.2⟩
  have h := acts c h
  refine ⟨Nat.lt_of_lt_of_le h.1 (Nat.le_add_right ..), fun l hl => ?_⟩
  rcases List.mem_append.1 hl with hl | hl
  · exact h.2 l (List.mem_filter.1 hl).1
  · have := (List.mem_zipIdx hl).1; have := h.1; omega

/-! ### Output lemmas for `Book.acts` and `Book.sync` -/

/-- Every new wait in `b.acts as` comes from an action in `as` whose exact `Ask` (carrying `w.id`) was emitted. -/
theorem acts_waits_with_ask (as : Cmd Msg) : ∀ {b : Book Msg} {w : Wait Msg},
    w ∈ (b.acts as).1.waits →
    w ∈ b.waits ∨
      (b.next ≤ w.id ∧ w.id < (b.acts as).1.next ∧
       ∃ a ∈ as, ∃ ask ∈ (b.acts as).2, a.wait w.id = some w ∧ a.askWith w.id = some ask) := by
  induction as with
  | nil => intro b w hw; exact .inl hw
  | cons a as ih =>
    intro b w hw
    rcases ih hw with h1 | ⟨hle, hlt, a', ha', ask, hask, hwait, haskw⟩
    · cases a with
      | call cap req k sc =>
        simp only [act, await, List.mem_cons] at h1
        rcases h1 with rfl | hb
        · refine .inr ⟨Nat.le_refl _, Nat.lt_of_lt_of_le (Nat.lt_succ_self _) (acts_next_le as (b.await sc (.reply k))),
            .call cap req k sc, List.mem_cons_self, .call b.next cap req, ?_, rfl, rfl⟩
          simp [acts, act]
        · exact .inl hb
      | withSecret ref op args k sc =>
        simp only [act, await, List.mem_cons] at h1
        rcases h1 with rfl | hb
        · refine .inr ⟨Nat.le_refl _, Nat.lt_of_lt_of_le (Nat.lt_succ_self _) (acts_next_le as (b.await sc (.reply k))),
            .withSecret ref op args k sc, List.mem_cons_self, .withSecret b.next ref op args, ?_, rfl, rfl⟩
          simp [acts, act]
        · exact .inl hb
      | after ms m sc =>
        simp only [act, await, List.mem_cons] at h1
        rcases h1 with rfl | hb
        · refine .inr ⟨Nat.le_refl _, Nat.lt_of_lt_of_le (Nat.lt_succ_self _) (acts_next_le as (b.await sc (.tick m))),
            .after ms m sc, List.mem_cons_self, .timer b.next ms, ?_, rfl, rfl⟩
          simp [acts, act]
        · exact .inl hb
      | send cap req => exact .inl h1
      | cancel sc => exact .inl (List.mem_filter.1 h1).1
    · have hstep : b.next ≤ (b.act a).1.next := by cases a <;> simp [act, await]
      refine .inr ⟨Nat.le_trans hstep hle, hlt, a', List.mem_cons_of_mem _ ha', ask, ?_, hwait, haskw⟩
      exact List.mem_append_right _ hask

/-- The wait id carried by a request `Ask` (`call`, `withSecret`, or `timer`). -/
@[expose] def Ask.waitId? : Ask → Option Nat
  | .call id _ _ | .withSecret id _ _ _ | .timer id _ => some id
  | _ => none

/-- Every request `Ask` emitted by `b.acts as` carries an id in `[b.next, next')` matching an action in `as`. -/
theorem acts_asks_match (as : Cmd Msg) : ∀ {b : Book Msg} {ask : Ask} {id : Nat},
    ask ∈ (b.acts as).2 → Ask.waitId? ask = some id →
    b.next ≤ id ∧ id < (b.acts as).1.next ∧ ∃ a ∈ as, a.askWith id = some ask := by
  induction as with
  | nil => intro b ask id h; cases h
  | cons a as ih =>
    intro b ask id h hwid
    simp only [acts, List.mem_append] at h
    rcases h with h1 | h2
    · cases a with
      | call cap req k sc =>
        simp only [act, List.mem_singleton] at h1; subst h1
        cases hwid
        exact ⟨Nat.le_refl _, Nat.lt_of_lt_of_le (Nat.lt_succ_self _) (acts_next_le as (b.await sc (.reply k))),
          .call cap req k sc, List.mem_cons_self, rfl⟩
      | withSecret ref op args k sc =>
        simp only [act, List.mem_singleton] at h1; subst h1
        cases hwid
        exact ⟨Nat.le_refl _, Nat.lt_of_lt_of_le (Nat.lt_succ_self _) (acts_next_le as (b.await sc (.reply k))),
          .withSecret ref op args k sc, List.mem_cons_self, rfl⟩
      | after ms m sc =>
        simp only [act, List.mem_singleton] at h1; subst h1
        cases hwid
        exact ⟨Nat.le_refl _, Nat.lt_of_lt_of_le (Nat.lt_succ_self _) (acts_next_le as (b.await sc (.tick m))),
          .after ms m sc, List.mem_cons_self, rfl⟩
      | send cap req =>
        simp only [act, List.mem_singleton] at h1; subst h1; cases hwid
      | cancel sc =>
        simp only [act, List.mem_map] at h1
        obtain ⟨w, _, rfl⟩ := h1; cases hwid
    · obtain ⟨hle, hlt, a', ha', haskw⟩ := ih h2 hwid
      have hstep : b.next ≤ (b.act a).1.next := by cases a <;> simp [act, await]
      exact ⟨Nat.le_trans hstep hle, hlt, a', List.mem_cons_of_mem _ ha', haskw⟩

/-- Every wait present before `b.acts as` that is removed emits `.stop w.id`. -/
theorem acts_stops (as : Cmd Msg) : ∀ {b : Book Msg} {w : Wait Msg},
    w ∈ b.waits → w ∉ (b.acts as).1.waits → .stop w.id ∈ (b.acts as).2 := by
  induction as with
  | nil => intro b w hw hnot; exact absurd hw hnot
  | cons a as ih =>
    intro b w hw hnot
    by_cases h1 : w ∈ (b.act a).1.waits
    · exact List.mem_append_right _ (ih h1 hnot)
    · refine List.mem_append_left _ ?_
      cases a with
      | call cap req k sc => exact absurd (List.mem_cons_of_mem _ hw) h1
      | withSecret ref op args k sc => exact absurd (List.mem_cons_of_mem _ hw) h1
      | after ms m sc => exact absurd (List.mem_cons_of_mem _ hw) h1
      | send cap req => exact absurd hw h1
      | cancel sc =>
        simp only [act, List.mem_filter, ne_eq, decide_eq_true_eq, not_and, Decidable.not_not] at h1
        have hsc : w.scope = sc := h1 hw
        exact List.mem_map.2 ⟨w, List.mem_filter.2 ⟨hw, by simp [hsc]⟩, rfl⟩

/-- Every live subscription removed by `b.sync want` emits `.stop id`. -/
theorem sync_stops {b : Book Msg} {want : List SubKey} {l : SubKey × Nat}
    (hl : l ∈ b.live) (hnot : l ∉ (b.sync want).1.live) : .stop l.2 ∈ (b.sync want).2 := by
  simp only [sync, List.mem_append, List.mem_filter, not_or, not_and] at hnot ⊢
  have hnc : want.contains l.1 = false := Bool.eq_false_iff.2 (hnot.1 hl)
  exact .inl (List.mem_map.2 ⟨l, List.mem_filter.2 ⟨hl, by simp only [hnc, Bool.not_false]⟩, rfl⟩)

/-- Every newly opened live subscription in `b.sync want` emits `.listen id k.1 k.2`. -/
theorem sync_listens {b : Book Msg} {want : List SubKey} {l : SubKey × Nat}
    (hl : l ∈ (b.sync want).1.live) (hnot : l ∉ b.live) :
    .listen l.2 l.1.1 l.1.2 ∈ (b.sync want).2 := by
  simp only [sync, List.mem_append, List.mem_filter] at hl ⊢
  rcases hl with ⟨h1, _⟩ | h2
  · exact absurd h1 hnot
  · exact .inr (List.mem_map.2 ⟨l, h2, rfl⟩)

end Book

/-! ## Well-formed runtime states and runs -/

structure RtState.WF (app : App σ Model Msg) (s : RtState σ Model Msg) : Prop where
  /-- Coherence: `s.view` is always `app.view s.env s.model`. -/
  coherent : s.view = app.view s.env s.model
  /-- `s.wire` is always `s.view.toWire`. -/
  wire_eq : s.wire = s.view.toWire
  book : s.book.WF ((app.subs s.model).map Sub.key)
  cur_hi : s.current.hi = s.frame
  cur_le : s.current.lo ≤ s.current.hi
  past_lt : ∀ sp ∈ s.past, sp.lo ≤ sp.hi ∧ sp.hi < s.current.lo

namespace Rt

theorem start_wf (app : App σ Model Msg) (env : Env) : (start app env).1.WF app :=
  ⟨rfl, rfl, Book.sync_wf _ (keys := []) (Book.acts_wf _ ⟨by simp, by simp, by simp, by simp⟩),
   rfl, Nat.le_refl _, by simp [start]⟩

private theorem repaint_book [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) :
    (RtState.repaint app s).1.book = s.book := by
  simp only [RtState.repaint]
  split
  · rfl
  · split <;> rfl

theorem repaint_wf [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg}
    (hb : s.book.WF ((app.subs s.model).map Sub.key))
    (hhi : s.current.hi = s.frame) (hle : s.current.lo ≤ s.current.hi)
    (hpl : ∀ sp ∈ s.past, sp.lo ≤ sp.hi ∧ sp.hi < s.current.lo) :
    (RtState.repaint app s).1.WF app := by
  unfold RtState.repaint; dsimp only
  split
  · next heq => exact ⟨rfl, heq.symm, hb, hhi, hle, hpl⟩
  · split
    · refine ⟨rfl, rfl, hb, rfl, ?_, hpl⟩; dsimp only; omega
    · refine ⟨rfl, rfl, hb, rfl, Nat.le_refl _, fun sp hsp => ?_⟩
      have hm := List.mem_of_mem_take hsp
      rcases List.mem_cons.1 hm with rfl | hp
      · exact ⟨hle, by dsimp only; omega⟩
      · have := hpl sp hp; exact ⟨this.1, by dsimp only; omega⟩

theorem step_wf [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg}
    (h : s.WF app) (i : Input) : (step app s i).1.WF app := by
  cases hm : msg? app s i with
  | some m =>
    rw [step_some hm]
    have hb : (prep s i).book.WF ((app.subs s.model).map Sub.key) := by
      cases i <;> first | exact h.book | exact Book.drop_wf _ h.book
    have hset : (RtState.settle app (prep s i).book (app.update m s.model).1 (app.update m s.model).2).1.WF
        ((app.subs (app.update m s.model).1).map Sub.key) :=
      Book.sync_wf _ (Book.acts_wf _ hb)
    have hmod : (prep s i).model = s.model := by cases i <;> rfl
    have hhi : (prep s i).current.hi = (prep s i).frame := by cases i <;> exact h.cur_hi
    have hle : (prep s i).current.lo ≤ (prep s i).current.hi := by cases i <;> exact h.cur_le
    have hpl : ∀ sp ∈ (prep s i).past, sp.lo ≤ sp.hi ∧ sp.hi < (prep s i).current.lo := by
      cases i <;> exact h.past_lt
    unfold RtState.turn; dsimp only
    rw [hmod]
    exact repaint_wf hset hhi hle hpl
  | none =>
    rcases step_none hm with e | ⟨e, _, e'⟩
    · rw [e]; exact h
    · rw [e']; exact repaint_wf h.book h.cur_hi h.cur_le h.past_lt

@[expose] def run [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) (is : List Input) :
    RtState σ Model Msg :=
  is.foldl (fun s i => (step app s i).1) s

@[expose] def reach [DecidableEq Msg] (app : App σ Model Msg) (env : Env) (is : List Input) :
    RtState σ Model Msg :=
  run app (start app env).1 is

theorem run_append [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) (is js : List Input) :
    run app s (is ++ js) = run app (run app s is) js := List.foldl_append

theorem reach_snoc [DecidableEq Msg] (app : App σ Model Msg) (env : Env) (is : List Input) (i : Input) :
    reach app env (is ++ [i]) = (step app (reach app env is) i).1 := by simp [reach, run]

theorem run_wf [DecidableEq Msg] {app : App σ Model Msg} (is : List Input) :
    ∀ {s : RtState σ Model Msg}, s.WF app → (run app s is).WF app := by
  induction is with
  | nil => exact id
  | cons i is ih => intro s h; exact ih (step_wf h i)

theorem reach_wf [DecidableEq Msg] {app : App σ Model Msg} {env : Env} (is : List Input) :
    (reach app env is).WF app :=
  run_wf is (start_wf app env)

theorem run_inv [DecidableEq Msg] {app : App σ Model Msg} {I : Model → Prop}
    (hI : ∀ m x, I x → I (app.update m x).1) (is : List Input) :
    ∀ {s : RtState σ Model Msg}, I s.model → I (run app s is).model := by
  induction is with
  | nil => exact id
  | cons i is ih =>
    intro s h; refine ih ?_
    rw [step_model]; split <;> first | exact hI _ _ h | exact h

/-- Induction on a list from the end. -/
theorem snoc_ind {α : Type} {P : List α → Prop} (h0 : P []) (h1 : ∀ l a, P l → P (l ++ [a])) (l : List α) : P l := by
  have : ∀ r : List α, P r.reverse := by
    intro r; induction r with
    | nil => exact h0
    | cons a r ih => simpa using h1 _ a ih
  simpa using this l.reverse

/-! ## Kept-frame soundness (`act_origin`) -/

/-- Every kept frame number in `current` or `past` really was shown at an earlier prefix of the run,
with an `ActTree` that dispatches every `.act` event identically to that prefix's view. -/
theorem span_real [DecidableEq Msg] {app : App σ Model Msg} {env : Env} {is : List Input} :
    ∀ {sp : FrameSpan σ Msg}, sp ∈ (reach app env is).current :: (reach app env is).past →
    ∀ {f : Nat}, sp.lo ≤ f → f ≤ sp.hi →
      ∃ pre post, is = pre ++ post ∧ (reach app env pre).frame = f ∧
        ∀ e, (∀ n, (reach app env pre).view.target? e = some n → n.slotClass? e.slot = some .act) →
          sp.tree.dispatchAct e = (reach app env pre).view.dispatch e := by
  induction is using snoc_ind with
  | h0 =>
    intro sp hsp f hlo hhi
    simp only [reach, run, List.foldl_nil, start, List.mem_cons, List.not_mem_nil, or_false] at hsp
    subst hsp
    dsimp only at hlo hhi
    have hf : f = 0 := by omega
    subst hf
    exact ⟨[], [], rfl, rfl, fun e hcls => ActTree.dispatchAct_ofView _ e hcls⟩
  | h1 is i ih =>
    have extend : ∀ {sp : FrameSpan σ Msg} {f : Nat},
        sp ∈ (reach app env is).current :: (reach app env is).past → sp.lo ≤ f → f ≤ sp.hi →
        ∃ pre post, is ++ [i] = pre ++ post ∧ (reach app env pre).frame = f ∧
          ∀ e, (∀ n, (reach app env pre).view.target? e = some n → n.slotClass? e.slot = some .act) →
            sp.tree.dispatchAct e = (reach app env pre).view.dispatch e := by
      intro sp f hsp hlo hhi
      obtain ⟨pre, post, heq, hfr, hdisp⟩ := ih hsp hlo hhi
      exact ⟨pre, post ++ [i], by simp [heq], hfr, hdisp⟩
    have repaint_real : ∀ (s : RtState σ Model Msg) {sp : FrameSpan σ Msg} {f : Nat},
        s.frame = (reach app env is).frame →
        s.current = (reach app env is).current →
        s.past = (reach app env is).past →
        (reach app env (is ++ [i])) = (RtState.repaint app s).1 →
        sp ∈ (RtState.repaint app s).1.current :: (RtState.repaint app s).1.past →
        sp.lo ≤ f → f ≤ sp.hi →
        ∃ pre post, is ++ [i] = pre ++ post ∧ (reach app env pre).frame = f ∧
          ∀ e, (∀ n, (reach app env pre).view.target? e = some n → n.slotClass? e.slot = some .act) →
            sp.tree.dispatchAct e = (reach app env pre).view.dispatch e := by
      intro s sp f hfr hcur hpast hreach hsp hlo hhi
      have hwf := reach_wf (app := app) (env := env) is
      have hcur_hi : s.current.hi = s.frame := hcur ▸ hfr ▸ hwf.cur_hi
      unfold RtState.repaint at hsp hreach; dsimp only at hsp hreach
      split at hsp
      · next hweq =>
        rw [hcur, hpast] at hsp
        exact extend hsp hlo hhi
      · next hwne =>
        split at hsp
        · next hsame =>
          simp only [List.mem_cons] at hsp
          rcases hsp with rfl | hp
          · dsimp only at hlo hhi
            by_cases hfeq : f = s.frame + 1
            · subst hfeq
              refine ⟨is ++ [i], [], by simp, ?_, fun e hcls => ?_⟩
              · rw [hreach]; simp [hwne, hsame]
              · have hv : (reach app env (is ++ [i])).view = app.view s.env s.model := by
                  rw [hreach]; simp [hwne, hsame]
                rw [hv] at hcls ⊢
                exact (ActTree.same_dispatch hsame e).symm.trans (ActTree.dispatchAct_ofView _ e hcls)
            · have hfhi : f ≤ (reach app env is).current.hi := by
                have : f ≤ s.frame := by omega
                rw [← hcur_hi] at this; exact hcur ▸ this
              have hflo : (reach app env is).current.lo ≤ f := hcur ▸ hlo
              have hres := extend (sp := (reach app env is).current) List.mem_cons_self hflo hfhi
              simpa [hcur] using hres
          · exact extend (List.mem_cons_of_mem _ (hpast ▸ hp)) hlo hhi
        · next hnsame =>
          simp only [List.mem_cons] at hsp
          rcases hsp with rfl | hp
          · dsimp only at hlo hhi
            have hfeq : f = s.frame + 1 := by omega
            subst hfeq
            refine ⟨is ++ [i], [], by simp, ?_, fun e hcls => ?_⟩
            · rw [hreach]; simp [hwne, hnsame]
            · have hv : (reach app env (is ++ [i])).view = app.view s.env s.model := by
                rw [hreach]; simp [hwne, hnsame]
              rw [hv] at hcls ⊢
              exact ActTree.dispatchAct_ofView _ e hcls
          · have hm := List.mem_of_mem_take hp
            rw [hcur, hpast] at hm
            exact extend hm hlo hhi
    intro sp hsp f hlo hhi
    have hsnoc : reach app env (is ++ [i]) = (step app (reach app env is) i).1 := reach_snoc app env is i
    cases hm : msg? app (reach app env is) i with
    | some m =>
      have hst := step_some hm
      let s_next : RtState σ Model Msg := { prep (reach app env is) i with
        model := (app.update m (prep (reach app env is) i).model).1,
        book := (RtState.settle app (prep (reach app env is) i).book
          (app.update m (prep (reach app env is) i).model).1
          (app.update m (prep (reach app env is) i).model).2).1 }
      have hreach : reach app env (is ++ [i]) = (RtState.repaint app s_next).1 := by
        rw [hsnoc, hst]; rfl
      rw [hreach] at hsp
      exact repaint_real s_next (by cases i <;> rfl) (by cases i <;> rfl) (by cases i <;> rfl) hreach hsp hlo hhi
    | none =>
      rcases step_none hm with heq | ⟨e, _, heq⟩
      · have hr : reach app env (is ++ [i]) = reach app env is := hsnoc.trans heq
        rw [hr] at hsp
        exact extend hsp hlo hhi
      · let s_env : RtState σ Model Msg := { reach app env is with env := e }
        have hreach : reach app env (is ++ [i]) = (RtState.repaint app s_env).1 := hsnoc.trans heq
        rw [hreach] at hsp
        exact repaint_real s_env rfl rfl rfl hreach hsp hlo hhi

/-- WHAT RUNS FOR AN ACT IS WHAT WAS ON THE TOUCHED FRAME: in any reachable run, an admitted `.act`
event runs the exact message that the frame `e.frame` (really shown at an earlier point `pre`) had
at `e.path` — and still has at `e.path` now. -/
theorem act_origin [DecidableEq Msg] {app : App σ Model Msg} {env : Env} {is : List Input}
    {e : Event} {m : Msg}
    (h : admit (reach app env is) e = .ok m)
    (hc : ((reach app env is).view.target? e).bind (·.slotClass? e.slot) = some .act) :
    ∃ pre post, is = pre ++ post ∧ (reach app env pre).frame = e.frame ∧
      (reach app env pre).view.dispatch e = some m ∧ (reach app env is).view.dispatch e = some m := by
  have hnow := admit_dispatch h
  obtain ⟨oldTree, hfr, hdisp⟩ := admit_act_frame h hc
  have hsp : ∃ sp ∈ (reach app env is).current :: (reach app env is).past,
      sp.lo ≤ e.frame ∧ e.frame ≤ sp.hi ∧ sp.tree = oldTree := by
    unfold RtState.findFrame? at hfr
    split at hfr
    · next hrange => cases hfr; exact ⟨_, List.mem_cons_self, hrange.1, hrange.2, rfl⟩
    · obtain ⟨sp, hfind, rfl⟩ := Option.map_eq_some_iff.1 hfr
      have hcond := List.find?_some hfind
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hcond
      exact ⟨sp, List.mem_cons_of_mem _ (List.mem_of_find?_eq_some hfind), hcond.1, hcond.2, rfl⟩
  obtain ⟨sp, hspm, hlo, hhi, htree⟩ := hsp
  obtain ⟨pre, post, heq, hframe, hsame⟩ := span_real hspm hlo hhi
  -- Every node targeted by `e` in `pre` has the same kind `e.kind` as the node targeted now, hence slotClass = .act!
  have hcls_pre : ∀ n', (reach app env pre).view.target? e = some n' → n'.slotClass? e.slot = some .act := by
    intro n' hn'
    cases ht : (reach app env is).view.target? e with
    | none => simp [ht] at hc
    | some n =>
      rw [ht, Option.bind_some] at hc
      have hk1 : σ.kindNo n.kind = e.kind := by
        simp only [Tree.target?, Option.filter_eq_some_iff, beq_iff_eq] at ht; exact ht.2
      have hk2 : σ.kindNo n'.kind = e.kind := by
        simp only [Tree.target?, Option.filter_eq_some_iff, beq_iff_eq] at hn'; exact hn'.2
      have hkeq : n'.kind = n.kind := Schema.kindNo_inj σ (hk2.trans hk1.symm)
      rw [Tree.slotClass?, hkeq]
      exact hc
  have hprev : (reach app env pre).view.dispatch e = some m := by
    rw [← hsame e hcls_pre, htree, hdisp]
  exact ⟨pre, post, heq, hframe, hprev, hnow⟩

/-! ## At-most-once completion, cancellation, and muted subscriptions -/

theorem step_gone [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg} {id : Nat}
    (h : s.book.Gone id) (i : Input) : (step app s i).1.book.Gone id := by
  have sync {b : Book Msg} (w) (h : b.Gone id) : (b.sync w).1.Gone id :=
    ⟨Nat.lt_of_lt_of_le h.1 (Nat.le_add_right ..), h.2⟩
  cases hm : msg? app s i with
  | some m =>
    rw [step_some hm]; unfold RtState.turn; dsimp only; rw [repaint_book]
    refine sync _ (Book.acts_gone id _ ?_)
    cases i <;> first | exact h | exact ⟨h.1, fun w hw => h.2 w (List.mem_filter.1 hw).1⟩
  | none =>
    rcases step_none hm with e | ⟨e, _, e'⟩
    · rw [e]; exact h
    · rw [e', repaint_book]; exact h

theorem gone_forever [DecidableEq Msg] {app : App σ Model Msg} {id : Nat} (js : List Input) :
    ∀ {s : RtState σ Model Msg}, s.book.Gone id → ∀ y, msg? app (run app s js) (.signal id y) = none := by
  induction js with
  | nil =>
    intro s h y
    cases e : msg? app s (.signal id y) with
    | none => exact e
    | some m => obtain ⟨w, hw, hi, _⟩ := Book.hear_some e; exact absurd hi (h.2 w hw)
  | cons j js ih => intro s h; exact ih (step_gone h j)

/-- A call or timer completes at most once. -/
theorem once [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg} (hs : s.WF app)
    {id : Nat} {x : Signal} {m : Msg} (h : msg? app s (.signal id x) = some m)
    (js : List Input) (y : Signal) :
    msg? app (run app s (.signal id x :: js)) (.signal id y) = none := by
  refine gone_forever js ?_ y
  obtain ⟨w, hw, hi, _⟩ := Book.hear_some h
  show (step app s (.signal id x)).1.book.Gone id
  rw [step_some h]
  unfold RtState.turn; dsimp only; rw [repaint_book]
  have hg : (s.book.drop id).Gone id :=
    ⟨hi ▸ hs.book.waits_lt w hw, fun v hv => by simpa using (List.mem_filter.1 hv).2⟩
  have := Book.acts_gone id (app.update m s.model).2 hg
  exact ⟨Nat.lt_of_lt_of_le this.1 (Nat.le_add_right ..), this.2⟩

/-- Once an update cancels `w.scope`, `w.id` never produces a message again. -/
theorem cancelled [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg} (hs : s.WF app)
    {i : Input} {m : Msg} (h : msg? app s i = some m) {w : Wait Msg} (hw : w ∈ s.book.waits)
    (hc : .cancel w.scope ∈ (app.update m s.model).2) (js : List Input) (y : Signal) :
    msg? app (run app s (i :: js)) (.signal w.id y) = none := by
  refine gone_forever js ?_ y
  show (step app s i).1.book.Gone w.id
  rw [step_some h]
  unfold RtState.turn; dsimp only; rw [repaint_book]
  have uniq : ∀ v ∈ s.book.waits, v.id = w.id → v.scope = w.scope :=
    fun v hv e => by rw [hs.book.uniq v hv w hw e]
  have e : (prep s i).model = s.model := by cases i <;> rfl
  rw [e]
  have : ((prep s i).book.acts (app.update m s.model).2).1.Gone w.id := by
    refine Book.acts_cancel _ ?_ ?_ hc
    · cases i <;> exact hs.book.waits_lt w hw
    · cases i <;> first | exact uniq | exact fun v hv => uniq v (List.mem_filter.1 hv).1
  exact ⟨Nat.lt_of_lt_of_le this.1 (Nat.le_add_right ..), this.2⟩

/-- A stopped subscription number never speaks again. -/
theorem mute_forever [DecidableEq Msg] {app : App σ Model Msg} {id : Nat} (js : List Input) :
    ∀ {s : RtState σ Model Msg}, s.book.Mute id → ∀ v, msg? app (run app s js) (.sub id v) = none := by
  induction js with
  | nil =>
    intro s h v
    cases e : msg? app s (.sub id v) with
    | none => exact e
    | some m =>
      simp only [msg?, RtState.heard, Option.bind_eq_bind, Option.bind_eq_some_iff] at e
      obtain ⟨l, hl, _⟩ := e
      have h1 := List.mem_of_find?_eq_some hl
      have h2 : l.2 = id := by simpa using List.find?_some hl
      exact absurd h2 (h.2 l h1)
  | cons j js ih =>
    intro s h; refine ih ?_
    show (step app s j).1.book.Mute id
    cases hm : msg? app s j with
    | some m =>
      rw [step_some hm]; unfold RtState.turn; dsimp only; rw [repaint_book]
      exact Book.settle_mute (by cases j <;> exact h) _ _
    | none =>
      rcases step_none hm with e | ⟨e, _, e'⟩
      · rw [e]; exact h
      · rw [e', repaint_book]; exact h

/-! ## Output theorems (`present`, `requests`, `stops`) -/

/-- Extract all `(frame, wire)` `present` outputs in order. -/
@[expose] def presents (outs : List (Out σ)) : List (Nat × Wire σ) :=
  outs.filterMap fun | .present f w => some (f, w) | _ => none

omit [Schema.Data σ] in
theorem presents_map_ask (asks : List Ask) : presents (σ := σ) (asks.map Out.ask) = [] := by
  induction asks with
  | nil => rfl
  | cons a as ih => simp [presents]

omit [Schema.Data σ] in
theorem presents_append (xs ys : List (Out σ)) : presents (xs ++ ys) = presents xs ++ presents ys := by
  simp [presents, List.filterMap_append]

/-- `Rt.start` emits exactly one `present`, at frame `0`, with the initial wire. -/
theorem start_present (app : App σ Model Msg) (env : Env) :
    presents (start app env).2.toList = [(0, (start app env).1.wire)] := by
  simp [start, presents]

theorem repaint_present [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) :
    let r := RtState.repaint app s
    (r.1.wire ≠ s.wire → presents r.2 = [(r.1.frame, r.1.wire)] ∧ r.1.frame = s.frame + 1) ∧
    (r.1.wire = s.wire → presents r.2 = [] ∧ r.1.frame = s.frame) := by
  simp only [RtState.repaint]
  split
  · next heq => exact ⟨fun hne => absurd rfl hne, fun _ => ⟨rfl, rfl⟩⟩
  · next hne =>
    split <;> exact ⟨fun _ => ⟨rfl, rfl⟩, fun heq => absurd heq hne⟩

/-- `Rt.step` emits one `present` (with `frame = s.frame + 1`) iff the wire changed, and none otherwise. -/
theorem step_present [DecidableEq Msg] (app : App σ Model Msg) (s : RtState σ Model Msg) (i : Input) :
    let r := step app s i
    (r.1.wire ≠ s.wire → presents r.2.toList = [(r.1.frame, r.1.wire)] ∧ r.1.frame = s.frame + 1) ∧
    (r.1.wire = s.wire → presents r.2.toList = [] ∧ r.1.frame = s.frame) := by
  cases hm : msg? app s i with
  | some m =>
    rw [step_some hm]
    simp only [RtState.turn, List.toList_toArray, presents_append, presents_map_ask, List.nil_append]
    have hw : (prep s i).wire = s.wire := by cases i <;> rfl
    have hfr : (prep s i).frame = s.frame := by cases i <;> rfl
    have hr := repaint_present app { prep s i with
      model := (app.update m (prep s i).model).1,
      book := (RtState.settle app (prep s i).book (app.update m (prep s i).model).1
        (app.update m (prep s i).model).2).1 }
    simpa [hw, hfr] using hr
  | none =>
    cases i with
    | event e =>
      cases ha : admit s e with
      | ok m => simp [msg?, ha, Except.toOption] at hm
      | error why =>
        dsimp only
        rw [step_reject ha]
        exact ⟨fun hne => absurd rfl hne, fun _ => ⟨rfl, rfl⟩⟩
    | signal id x =>
      simp only [msg?] at hm
      dsimp only
      simp only [step, hm]
      exact ⟨fun hne => absurd rfl hne, fun _ => ⟨rfl, trivial⟩⟩
    | sub id v =>
      simp only [msg?] at hm
      dsimp only
      simp only [step, hm]
      exact ⟨fun hne => absurd rfl hne, fun _ => ⟨rfl, trivial⟩⟩
    | env e =>
      dsimp only
      simp only [step, List.toList_toArray]
      exact repaint_present app { s with env := e }

/-- Every newly opened wait in `Rt.step` has a matching request `Ask` carrying its exact `w.id` in `outs`. -/
theorem step_requests [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg} {i : Input}
    {w : Wait Msg} (hw : w ∈ (step app s i).1.book.waits) (hnew : w ∉ s.book.waits) :
    ∃ m, msg? app s i = some m ∧ s.book.next ≤ w.id ∧ w.id < (step app s i).1.book.next ∧
      ∃ a ∈ (app.update m s.model).2, ∃ ask, Out.ask ask ∈ (step app s i).2.toList ∧
        a.wait w.id = some w ∧ a.askWith w.id = some ask := by
  cases hm : msg? app s i with
  | none =>
    rcases step_none hm with e | ⟨e, _, e'⟩
    · rw [e] at hw; exact absurd hw hnew
    · rw [e', repaint_book] at hw; exact absurd hw hnew
  | some m =>
    rw [step_some hm] at hw ⊢
    unfold RtState.turn at hw ⊢; dsimp only at hw ⊢
    rw [repaint_book] at hw ⊢
    have hmod : (prep s i).model = s.model := by cases i <;> rfl
    have hnext : (prep s i).book.next = s.book.next := by cases i <;> rfl
    rw [hmod] at hw ⊢
    simp only [RtState.settle, Book.sync] at hw ⊢
    rcases Book.acts_waits_with_ask (app.update m s.model).2 hw with hold | ⟨hle, hlt, a, ha, ask, hask, hwt, haskw⟩
    · have : w ∈ s.book.waits := by
        cases i <;> first | exact hold | exact (List.mem_filter.1 hold).1
      exact absurd this hnew
    · refine ⟨m, rfl, hnext ▸ hle, Nat.lt_of_lt_of_le hlt (Nat.le_add_right ..), a, ha, ask, ?_, hwt, haskw⟩
      exact List.mem_append_left _ (List.mem_map.2 ⟨ask, List.mem_append_left _ hask, rfl⟩)

/-- Every wait or subscription removed in `Rt.step` (other than a wait consumed by its own `.signal`) emits `.stop`,
and every newly added subscription emits `.listen`. -/
theorem step_stops [DecidableEq Msg] {app : App σ Model Msg} {s : RtState σ Model Msg} {i : Input} :
    let r := step app s i
    (∀ w ∈ s.book.waits, w ∉ r.1.book.waits →
      (∃ x, i = .signal w.id x ∧ (s.book.hear w.id x).isSome) ∨ Out.ask (.stop w.id) ∈ r.2.toList) ∧
    (∀ l ∈ s.book.live, l ∉ r.1.book.live → Out.ask (.stop l.2) ∈ r.2.toList) ∧
    (∀ l ∈ r.1.book.live, l ∉ s.book.live → Out.ask (.listen l.2 l.1.1 l.1.2) ∈ r.2.toList) := by
  dsimp only
  cases hm : msg? app s i with
  | none =>
    rcases step_none hm with e | ⟨e, _, e'⟩
    · rw [e]
      exact ⟨fun w hw hnot => absurd hw hnot, fun l hl hnot => absurd hl hnot, fun l hl hnot => absurd hl hnot⟩
    · rw [e', repaint_book]
      exact ⟨fun w hw hnot => absurd hw hnot, fun l hl hnot => absurd hl hnot, fun l hl hnot => absurd hl hnot⟩
  | some m =>
    rw [step_some hm]
    unfold RtState.turn; dsimp only
    rw [repaint_book]
    have hmod : (prep s i).model = s.model := by cases i <;> rfl
    have hlive : (prep s i).book.live = s.book.live := by cases i <;> rfl
    rw [hmod]
    refine ⟨?_, ?_, ?_⟩
    · intro w hw hnot
      by_cases hp : w ∈ (prep s i).book.waits
      · right
        have hst := Book.acts_stops (app.update m s.model).2 hp hnot
        exact List.mem_append_left _ (List.mem_map.2 ⟨.stop w.id, List.mem_append_left _ hst, rfl⟩)
      · left
        cases i with
        | signal id x =>
          simp only [prep, Book.drop, List.mem_filter, ne_eq, decide_eq_true_eq, not_and,
            Decidable.not_not] at hp
          have hid : w.id = id := hp hw
          subst hid
          exact ⟨x, rfl, by simp [msg?] at hm; simp [hm]⟩
        | event _ => exact absurd hw hp
        | sub _ _ => exact absurd hw hp
        | env _ => exact absurd hw hp
    · intro l hl hnot
      have hacts_live : ∀ (as : Cmd Msg) (b : Book Msg), (b.acts as).1.live = b.live := by
        intro as; induction as with
        | nil => intro b; rfl
        | cons a as ih => intro b; rw [Book.acts, ih]; cases a <;> rfl
      have hl' : l ∈ (((prep s i).book.acts (app.update m s.model).2).1).live := by
        rw [hacts_live, hlive]; exact hl
      have hst := Book.sync_stops hl' hnot
      exact List.mem_append_left _ (List.mem_map.2 ⟨.stop l.2, List.mem_append_right _ hst, rfl⟩)
    · intro l hl hnot
      have hacts_live : ∀ (as : Cmd Msg) (b : Book Msg), (b.acts as).1.live = b.live := by
        intro as; induction as with
        | nil => intro b; rfl
        | cons a as ih => intro b; rw [Book.acts, ih]; cases a <;> rfl
      have hnot' : l ∉ (((prep s i).book.acts (app.update m s.model).2).1).live := by
        rw [hacts_live, hlive]; exact hnot
      have hli := Book.sync_listens hl hnot'
      exact List.mem_append_left _ (List.mem_map.2 ⟨.listen l.2 l.1.1 l.1.2, List.mem_append_right _ hli, rfl⟩)

/-! ## Fixed `Issued` and `Spec.trace_origin` -/

/-- Some update (or `init`) earlier in `is` opened `w` under its exact assigned counter `w.id`
and emitted the corresponding `Out.ask` carrying `w.id`. -/
inductive Issued [DecidableEq Msg] (app : App σ Model Msg) (env : Env) (is : List Input) (w : Wait Msg) : Prop
  | init (a ask) : a ∈ app.init.2 → Out.ask ask ∈ (start app env).2.toList →
      w.id < (start app env).1.book.next → a.wait w.id = some w → a.askWith w.id = some ask →
      Issued app env is w
  | step (pre i post m a ask) : is = pre ++ i :: post →
      msg? app (reach app env pre) i = some m →
      a ∈ (app.update m (reach app env pre).model).2 →
      Out.ask ask ∈ (step app (reach app env pre) i).2.toList →
      (reach app env pre).book.next ≤ w.id →
      w.id < (step app (reach app env pre) i).1.book.next →
      a.wait w.id = some w → a.askWith w.id = some ask →
      Issued app env is w

theorem issued [DecidableEq Msg] {app : App σ Model Msg} {env : Env} {is : List Input} :
    ∀ {w : Wait Msg}, w ∈ (reach app env is).book.waits → Issued app env is w := by
  induction is using snoc_ind with
  | h0 =>
    intro w hw
    simp only [reach, run, List.foldl_nil, start, RtState.settle, Book.sync] at hw
    rcases Book.acts_waits_with_ask app.init.2 hw with h0 | ⟨_, hlt, a, ha, ask, hask, hwt, haskw⟩
    · simp at h0
    · refine .init a ask ha ?_ (Nat.lt_of_lt_of_le hlt (Nat.le_add_right ..)) hwt haskw
      exact List.mem_append_left _ (List.mem_map.2 ⟨ask, List.mem_append_left _ hask, rfl⟩)
  | h1 is i ih =>
    have grow : ∀ {w}, Issued app env is w → Issued app env (is ++ [i]) w := by
      rintro w (⟨a, ask, h1, h2, h3, h4, h5⟩ | ⟨pre, j, post, m, a, ask, rfl, h1, h2, h3, h4, h5, h6, h7⟩)
      · exact .init a ask h1 h2 h3 h4 h5
      · exact .step pre j (post ++ [i]) m a ask (by simp) h1 h2 h3 h4 h5 h6 h7
    intro w hw
    rw [reach_snoc] at hw
    by_cases hold : w ∈ (reach app env is).book.waits
    · exact grow (ih hold)
    · obtain ⟨m, hm, hle, hlt, a, ha, ask, hask, hwt, haskw⟩ := step_requests hw hold
      exact .step is i [] m a ask rfl hm ha hask hle hlt hwt haskw

end Rt

/-- What an app author proves to obtain `Spec.trace_origin`. -/
structure Spec (app : App σ Model Msg) where
  Inv : Model → Prop
  Target : Model → Msg → Prop
  init_inv : Inv app.init.1
  update_inv : ∀ msg m, Inv m → Inv (app.update msg m).1
  view_sat : ∀ env m, Inv m → Tree.Sat (Target m) (app.view env m)

namespace Spec

variable {app : App σ Model Msg} {env : Env}

theorem reachable_inv [DecidableEq Msg] (S : Spec app) (is : List Input) :
    S.Inv (Rt.reach app env is).model :=
  Rt.run_inv S.update_inv is S.init_inv

/-- Origin of every message in every run:
- an event dispatched at `e.path` on `s.view` (advertised by `s.wire`, satisfying `Target`, and if `.act`,
  also present on the shown frame `e.frame` with the same message),
- an answer/tick for an outstanding wait truly issued earlier with its exact counter and emitted `Ask`,
- or a value for a live unambiguous subscription requested by `s.model`. -/
theorem trace_origin [DecidableEq Msg] (S : Spec app) (is : List Input) (i : Input) (m : Msg)
    (h : Rt.msg? app (Rt.reach app env is) i = some m) :
    let s := Rt.reach app env is
    s.WF app ∧ S.Inv s.model ∧
    ((∃ e, i = .event e ∧ s.view.toWire.advertises e = true ∧ s.view.dispatch e = some m ∧
        S.Target s.model m) ∨
     (∃ w x, i = .signal w.id x ∧ w ∈ s.book.waits ∧ w.want.on x = some m ∧ Rt.Issued app env is w) ∨
     (∃ q id v, i = .sub id v ∧ q ∈ app.subs s.model ∧ (q.key, id) ∈ s.book.live ∧ m = q.k v)) := by
  intro s
  have wf : s.WF app := Rt.reach_wf is
  have inv : S.Inv s.model := S.reachable_inv is
  refine ⟨wf, inv, ?_⟩
  cases i with
  | event e =>
    have ha : Rt.admit s e = .ok m := by
      simp only [Rt.msg?, Except.toOption] at h
      cases he : Rt.admit s e with
      | error _ => simp [s, he] at h
      | ok m' => simp [s, he] at h; exact h ▸ rfl
    have hd := Rt.admit_dispatch ha
    exact .inl ⟨e, rfl, Rt.admit_advertises ha, hd, (wf.coherent ▸ S.view_sat _ _ inv).dispatch hd⟩
  | signal id x =>
    obtain ⟨w, hw, hid, hwant⟩ := Book.hear_some h
    exact .inr (.inl ⟨w, x, by rw [hid], hw, hwant, Rt.issued hw⟩)
  | sub id v =>
    simp only [Rt.msg?, RtState.heard, Option.bind_eq_bind, Option.bind_eq_some_iff] at h
    obtain ⟨⟨k, j⟩, hl, hfilt⟩ := h
    have h1 := List.mem_of_find?_eq_some hl
    have h2 : j = id := by simpa using List.find?_some hl
    subst h2
    split at hfilt
    · next q hq =>
      cases hfilt
      have hqm : q ∈ (app.subs s.model).filter (·.key == k) := by rw [hq]; exact List.mem_singleton_self _
      have ⟨hsub, hkey⟩ := List.mem_filter.1 hqm
      have hkeq : q.key = k := beq_iff_eq.1 hkey
      exact .inr (.inr ⟨q, j, v, rfl, hsub, hkeq ▸ h1, rfl⟩)
    · cases hfilt
  | env e => simp [Rt.msg?] at h

end Spec

end LN
