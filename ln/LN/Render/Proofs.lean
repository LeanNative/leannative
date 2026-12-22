module
prelude

public import LN.Render.Diff
meta import Init

/-!
Correctness proofs for the pure-Lean reconciler (`LN.Render`):
- `diff_self`: `diff a a = []`
- `apply_diff`: `applyPatches (diff a b) a = some b`

Zero `sorry`, zero non-standard axioms.
-/

public section

namespace LN.Render

open LN

/-! ## Basic list lemmas for `insertAt`, `removeAt`, `moveAt` -/

theorem insertAt_append {α : Type} (pre cur : List α) (x : α) :
    insertAt pre.length x (pre ++ cur) = some (pre ++ x :: cur) := by
  simp [insertAt]

theorem removeAt_append_cons {α : Type} (pre cur : List α) (a : α) :
    removeAt pre.length (pre ++ a :: cur) = some (pre ++ cur) := by
  have hlt : pre.length < (pre ++ a :: cur).length := by simp
  simp only [removeAt, hlt, ite_true, Option.some.injEq]
  rw [List.take_left, show pre.length + 1 = (pre ++ [a]).length by simp,
      show pre ++ a :: cur = (pre ++ [a]) ++ cur by simp, List.drop_left]

theorem moveAt_append {α : Type} (pre cur : List α) (off : Nat) (x : α)
    (hx : cur[off]? = some x) :
    moveAt (pre.length + off) pre.length (pre ++ cur) =
      some (pre ++ x :: (cur.take off ++ cur.drop (off + 1))) := by
  have hget : (pre ++ cur)[pre.length + off]? = some x := by
    rw [List.getElem?_append_right (Nat.le_add_right _ _)]
    simpa [Nat.add_sub_cancel_left] using hx
  have htake : (pre ++ cur).take (pre.length + off) = pre ++ cur.take off := by
    rw [List.take_append, List.take_of_length_le (Nat.le_add_right _ _), Nat.add_sub_cancel_left]
  have hdrop : (pre ++ cur).drop (pre.length + off + 1) = cur.drop (off + 1) := by
    rw [List.drop_append, List.drop_of_length_le (by omega), List.nil_append]
    congr 1; omega
  have hrest : (pre ++ cur).take (pre.length + off) ++ (pre ++ cur).drop (pre.length + off + 1) =
      pre ++ (cur.take off ++ cur.drop (off + 1)) := by
    rw [htake, hdrop, List.append_assoc]
  unfold moveAt
  rw [hget]
  dsimp only
  rw [hrest]
  have hle : pre.length ≤ (pre ++ (cur.take off ++ cur.drop (off + 1))).length := by simp
  rw [ite_eq_left hle, List.take_left, List.drop_left]

/-! ## Path / `modifyAt` / `replaceSubtree` lemmas -/

section
variable {σ : Schema}

theorem modifyAt_eq_of_at? : ∀ (path : List Nat) (f : Wire σ → Option (Wire σ)) (root t : Wire σ),
    root.at? path = some t →
    modifyAt path f root = (f t).bind (replaceSubtree path · root)
  | [], f, root, t, hat => by
    simp only [Tree.at?, Option.some.injEq] at hat
    subst hat
    simp only [modifyAt]
    cases f root <;> rfl
  | i :: p, f, .node k id d props on cs, t, hat => by
    simp only [Tree.at?, Tree.kids, Option.bind_eq_bind, Option.bind_eq_some_iff] at hat
    obtain ⟨c, hc, hat'⟩ := hat
    simp only [modifyAt, hc]
    rw [modifyAt_eq_of_at? p f c t hat']
    cases hft : f t with
    | none => rfl
    | some t' =>
      simp only [Option.bind_some, replaceSubtree, modifyAt, hc]

theorem replaceSubtree_isSome_of_at? : ∀ (path : List Nat) (root t sub : Wire σ),
    root.at? path = some t → ∃ root', replaceSubtree path sub root = some root'
  | [], _, _, sub, _ => ⟨sub, rfl⟩
  | i :: p, .node k id d props on cs, t, sub, hat => by
    simp only [Tree.at?, Tree.kids, Option.bind_eq_bind, Option.bind_eq_some_iff] at hat
    obtain ⟨c, hc, hat'⟩ := hat
    obtain ⟨c', hc'⟩ := replaceSubtree_isSome_of_at? p c t sub hat'
    simp only [replaceSubtree] at hc'
    exact ⟨.node k id d props on (cs.set i c'), by simp [replaceSubtree, modifyAt, hc, hc']⟩

theorem at?_replaceSubtree : ∀ (path : List Nat) (root sub root' : Wire σ),
    replaceSubtree path sub root = some root' → root'.at? path = some sub
  | [], _, sub, root', h => by
    simp only [replaceSubtree, modifyAt, Option.some.injEq] at h
    subst h; rfl
  | i :: p, .node k id d props on cs, sub, root', h => by
    simp only [replaceSubtree, modifyAt] at h
    split at h
    · cases h
    · next c hc =>
      split at h
      · cases h
      · next c' hc' =>
        cases h
        have hi : i < cs.length := (List.getElem?_eq_some_iff.1 hc).1
        simp only [Tree.at?, Tree.kids, List.getElem?_set_self hi]
        exact at?_replaceSubtree p c sub c' hc'

theorem replaceSubtree_replaceSubtree : ∀ (path : List Nat) (root s₁ s₂ root' : Wire σ),
    replaceSubtree path s₁ root = some root' →
    replaceSubtree path s₂ root' = replaceSubtree path s₂ root
  | [], _, _, _, _, _ => rfl
  | i :: p, .node k id d props on cs, s₁, s₂, root', h => by
    simp only [replaceSubtree, modifyAt] at h
    split at h
    · cases h
    · next c hc =>
      split at h
      · cases h
      · next c' hc' =>
        cases h
        have hi : i < cs.length := (List.getElem?_eq_some_iff.1 hc).1
        simp only [replaceSubtree, modifyAt, List.getElem?_set_self hi, hc]
        have ih := replaceSubtree_replaceSubtree p c s₁ s₂ c' hc'
        simp only [replaceSubtree] at ih
        rw [ih]
        cases modifyAt p (fun _ => some s₂) c with
        | none => rfl
        | some c'' => simp [List.set_set]

theorem at?_append_singleton : ∀ (path : List Nat) (root : Wire σ)
    {k id d p h cs} (i : Nat) {c : Wire σ},
    root.at? path = some (.node k id d p h cs) →
    cs[i]? = some c →
    root.at? (path ++ [i]) = some c
  | [], _, _, _, _, _, _, _, i, _, hat, hci => by
    cases hat
    simp only [List.nil_append, Tree.at?, Tree.kids, hci]
    rfl
  | j :: rest, .node k' id' d' p' h' cs', _, _, _, _, _, _, i, _, hat, hci => by
    simp only [Tree.at?, Tree.kids, Option.bind_eq_bind, Option.bind_eq_some_iff] at hat
    obtain ⟨child, hchild, hat'⟩ := hat
    simp only [List.cons_append, Tree.at?, Tree.kids, hchild]
    exact at?_append_singleton rest child i hat' hci

theorem replaceSubtree_append_singleton : ∀ (path : List Nat) (root : Wire σ)
    {k id d p h cs} (i : Nat) {c c' : Wire σ},
    root.at? path = some (.node k id d p h cs) →
    cs[i]? = some c →
    replaceSubtree (path ++ [i]) c' root = replaceSubtree path (.node k id d p h (cs.set i c')) root
  | [], _, _, _, _, _, _, _, i, _, _, hat, hci => by
    cases hat
    simp only [List.nil_append, replaceSubtree, modifyAt, hci]
  | j :: rest, .node k' id' d' p' h' cs', _, _, _, _, _, _, i, _, c', hat, hci => by
    simp only [Tree.at?, Tree.kids, Option.bind_eq_bind, Option.bind_eq_some_iff] at hat
    obtain ⟨child, hchild, hat'⟩ := hat
    simp only [List.cons_append, replaceSubtree, modifyAt, hchild]
    have ih := replaceSubtree_append_singleton rest child i (c' := c') hat' hci
    simp only [replaceSubtree] at ih
    rw [ih]

theorem replaceSubtree_self : ∀ (path : List Nat) (root t : Wire σ),
    root.at? path = some t → replaceSubtree path t root = some root
  | [], _, _, h => by cases h; rfl
  | j :: q, .node rk ri rd rp rh rcs, t, hr => by
    simp only [Tree.at?, Tree.kids, Option.bind_eq_bind, Option.bind_eq_some_iff] at hr
    obtain ⟨c, hc, hq⟩ := hr
    simp only [replaceSubtree, modifyAt, hc]
    have ih := replaceSubtree_self q c t hq
    simp only [replaceSubtree] at ih
    rw [ih]
    dsimp only
    have hj : j < rcs.length := (List.getElem?_eq_some_iff.1 hc).1
    have hget : rcs[j] = c := (List.getElem?_eq_some_iff.1 hc).2
    rw [← hget, List.set_getElem_self]

end

section
variable {σ : Schema} [Schema.Data σ]

theorem findKeyed?_spec {k : σ.Kind} {key : String} :
    ∀ {xs : List (Wire σ)} {base off : Nat} {c : Wire σ},
      findKeyed? k key xs base = some (off, c) →
      base ≤ off ∧ xs[off - base]? = some c ∧ c.id = some key ∧ c.kind = k
  | [], _, _, _, h => by simp [findKeyed?] at h
  | x :: xs, base, off, c, h => by
    unfold findKeyed? at h
    split at h
    · next hcond =>
      cases h
      exact ⟨Nat.le_refl _, by simp, hcond.1, hcond.2⟩
    · next _ =>
      obtain ⟨hle, hget, hid, hkind⟩ := findKeyed?_spec h
      have hsub : off - base = (off - (base + 1)) + 1 := by omega
      rw [hsub]
      exact ⟨by omega, by simpa using hget, hid, hkind⟩

/-! ## Removing remaining children (`List.replicate`) -/

theorem applyPatches_removeTail (path : List Nat) (k : σ.Kind) (id : Option String) (d : σ.Decor)
    (p : σ.Props k) (h : σ.Slot k → Bool) (pre : List (Wire σ)) :
    ∀ (cur : List (Wire σ)) (root : Wire σ),
      root.at? path = some (.node k id d p h (pre ++ cur)) →
      applyPatches (List.replicate cur.length (.removeChild path pre.length)) root =
        replaceSubtree path (.node k id d p h pre) root
  | [], root, hat => by
    simp only [List.length_nil, List.replicate_zero, applyPatches_nil, List.append_nil] at hat ⊢
    exact (replaceSubtree_self path root _ hat).symm
  | a :: as, root, hat => by
    simp only [List.length_cons, List.replicate_succ, applyPatches_cons, Option.bind_eq_bind]
    have hstep : applyPatch (.removeChild path pre.length) root =
        replaceSubtree path (.node k id d p h (pre ++ as)) root := by
      simp only [applyPatch]
      rw [modifyAt_eq_of_at? path _ root _ hat]
      simp [removeAt_append_cons]
    rw [hstep]
    obtain ⟨root', hroot'⟩ := replaceSubtree_isSome_of_at? path root _ (.node k id d p h (pre ++ as)) hat
    rw [hroot', Option.bind_some]
    rw [applyPatches_removeTail path k id d p h pre as root' (at?_replaceSubtree path root _ root' hroot')]
    exact replaceSubtree_replaceSubtree path root _ _ root' hroot'

/-! ## Main correctness theorems: `diff_self` and `apply_diff` -/

theorem diffNode_self (path : List Nat) (a : Wire σ) : diffNode path a a = [] := by
  unfold diffNode; simp

/-- Diffing a tree against itself always produces an empty patch list. -/
theorem diff_self (a : Wire σ) : diff a a = [] := by
  simp [diff]

-- Joint soundness of `diffNode` and `diffKids`, by well-founded induction on `(sizeOf b, 0)` and `(sizeOf tgt, cur.length)`.
mutual
theorem applyPatches_diffNode (path : List Nat) (a : Wire σ) : ∀ (b : Wire σ),
    a.kind = b.kind → a.id = b.id → ∀ (root : Wire σ), root.at? path = some a →
    applyPatches (diffNode path a b) root = replaceSubtree path b root
  | .node kb ib db pb hb csb, hk, hi, root, hat => by
    unfold diffNode
    by_cases hab : a = .node kb ib db pb hb csb
    · subst hab
      simp only [ite_true, applyPatches_nil]
      exact (replaceSubtree_self path root _ hat).symm
    · rw [ite_eq_right hab]
      cases a with | node ka ia da pa ha csa =>
      simp only [Tree.kind, Tree.id] at hk hi
      subst hk; subst hi
      simp only [dite_true]
      have h1 : applyPatches (if da = db then [] else [.updateDecor path db]) root =
          replaceSubtree path (.node ka ia db pa ha csa) root := by
        split
        · next hdeq => subst hdeq; simp only [applyPatches_nil]; exact (replaceSubtree_self path root _ hat).symm
        · simp only [applyPatches_cons, Option.bind_eq_bind, applyPatch]
          rw [modifyAt_eq_of_at? path _ root _ hat]
          simp only [Option.bind_some]
          cases replaceSubtree path (.node ka ia db pa ha csa) root <;> rfl
      have h2 : ∀ r₁, r₁.at? path = some (.node ka ia db pa ha csa) →
          applyPatches (if pa = pb then [] else [.updateProps path ka pb]) r₁ =
            replaceSubtree path (.node ka ia db pb ha csa) r₁ := by
        intro r₁ hr₁
        split
        · next hpeq => subst hpeq; simp only [applyPatches_nil]; exact (replaceSubtree_self path r₁ _ hr₁).symm
        · simp only [applyPatches_cons, Option.bind_eq_bind, applyPatch]
          rw [modifyAt_eq_of_at? path _ r₁ _ hr₁]
          simp only [dite_true, Option.bind_some]
          cases replaceSubtree path (.node ka ia db pb ha csa) r₁ <;> rfl
      have h3 : ∀ r₂, r₂.at? path = some (.node ka ia db pb ha csa) →
          applyPatches (if ha = hb then [] else [.updateSlots path ka hb]) r₂ =
            replaceSubtree path (.node ka ia db pb hb csa) r₂ := by
        intro r₂ hr₂
        split
        · next hheq => subst hheq; simp only [applyPatches_nil]; exact (replaceSubtree_self path r₂ _ hr₂).symm
        · simp only [applyPatches_cons, Option.bind_eq_bind, applyPatch]
          rw [modifyAt_eq_of_at? path _ r₂ _ hr₂]
          simp only [dite_true, Option.bind_some]
          cases replaceSubtree path (.node ka ia db pb hb csa) r₂ <;> rfl
      simp only [applyPatches_append, Option.bind_eq_bind]
      rw [h1]
      obtain ⟨r₁, hr₁⟩ := replaceSubtree_isSome_of_at? path root _ (.node ka ia db pa ha csa) hat
      rw [hr₁, Option.bind_some, h2 r₁ (at?_replaceSubtree path root _ r₁ hr₁),
          replaceSubtree_replaceSubtree path root _ _ r₁ hr₁]
      obtain ⟨r₂, hr₂⟩ := replaceSubtree_isSome_of_at? path root _ (.node ka ia db pb ha csa) hat
      rw [hr₂, Option.bind_some, h3 r₂ (at?_replaceSubtree path root _ r₂ hr₂),
          replaceSubtree_replaceSubtree path root _ _ r₂ hr₂]
      obtain ⟨r₃, hr₃⟩ := replaceSubtree_isSome_of_at? path root _ (.node ka ia db pb hb csa) hat
      rw [hr₃, Option.bind_some]
      have hat₃ : r₃.at? path = some (.node ka ia db pb hb ([] ++ csa)) := by
        simpa using at?_replaceSubtree path root _ r₃ hr₃
      have hkids := applyPatches_diffKids path ka ia db pb hb [] csa csb r₃ hat₃
      simp only [List.length_nil, List.nil_append] at hkids
      rw [hkids, replaceSubtree_replaceSubtree path root _ _ r₃ hr₃]
termination_by b => (sizeOf b, 0)
decreasing_by
  simp_wf
  exact Prod.Lex.left _ _ (by omega)

theorem applyPatches_diffKids (path : List Nat) (k : σ.Kind) (id : Option String) (d : σ.Decor)
    (p : σ.Props k) (h : σ.Slot k → Bool) (pre : List (Wire σ)) :
    ∀ (cur tgt : List (Wire σ)) (root : Wire σ),
      root.at? path = some (.node k id d p h (pre ++ cur)) →
      applyPatches (diffKids path pre.length cur tgt) root =
        replaceSubtree path (.node k id d p h (pre ++ tgt)) root
  | cur, [], root, hat => by
    unfold diffKids
    simpa using applyPatches_removeTail path k id d p h pre cur root hat
  | [], b :: bs, root, hat => by
    unfold diffKids
    simp only [applyPatches_cons, Option.bind_eq_bind, applyPatch]
    rw [modifyAt_eq_of_at? path _ root _ hat]
    simp only [insertAt_append, Option.map_some, Option.bind_some]
    obtain ⟨r', hr'⟩ := replaceSubtree_isSome_of_at? path root _ (.node k id d p h (pre ++ b :: [])) hat
    rw [hr', Option.bind_some]
    have hlen : pre.length + 1 = (pre ++ [b]).length := by simp
    have hr'at : r'.at? path = some (.node k id d p h ((pre ++ [b]) ++ [])) := by
      simpa [List.append_assoc] using at?_replaceSubtree path root _ r' hr'
    rw [hlen, applyPatches_diffKids path k id d p h (pre ++ [b]) [] bs r' hr'at,
        replaceSubtree_replaceSubtree path root _ _ r' hr']
    simp [List.append_assoc]
  | a :: as, b :: bs, root, hat => by
    have handleInsert :
        (∀ r', r'.at? path = some (.node k id d p h ((pre ++ [b]) ++ (a :: as))) →
          applyPatches (diffKids path (pre ++ [b]).length (a :: as) bs) r' =
            replaceSubtree path (.node k id d p h ((pre ++ [b]) ++ bs)) r') →
        applyPatches (.insertChild path pre.length b :: diffKids path (pre.length + 1) (a :: as) bs) root =
          replaceSubtree path (.node k id d p h (pre ++ b :: bs)) root := by
      intro hih
      simp only [applyPatches_cons, Option.bind_eq_bind, applyPatch]
      rw [modifyAt_eq_of_at? path _ root _ hat]
      simp only [insertAt_append, Option.map_some, Option.bind_some]
      obtain ⟨r', hr'⟩ := replaceSubtree_isSome_of_at? path root _ (.node k id d p h (pre ++ b :: a :: as)) hat
      rw [hr', Option.bind_some]
      have hlen : pre.length + 1 = (pre ++ [b]).length := by simp
      have hr'at : r'.at? path = some (.node k id d p h ((pre ++ [b]) ++ (a :: as))) := by
        simpa [List.append_assoc] using at?_replaceSubtree path root _ r' hr'
      rw [hlen, hih r' hr'at, replaceSubtree_replaceSubtree path root _ _ r' hr']
      simp [List.append_assoc]
    have handleMove : ∀ (off : Nat) (c : Wire σ),
        (a :: as)[off]? = some c →
        (∀ r₁, r₁.at? (path ++ [pre.length]) = some c →
          applyPatches (diffNode (path ++ [pre.length]) c b) r₁ =
            replaceSubtree (path ++ [pre.length]) b r₁) →
        (∀ r₂, r₂.at? path = some (.node k id d p h ((pre ++ [b]) ++ ((a :: as).take off ++ (a :: as).drop (off + 1)))) →
          applyPatches (diffKids path (pre ++ [b]).length ((a :: as).take off ++ (a :: as).drop (off + 1)) bs) r₂ =
            replaceSubtree path (.node k id d p h ((pre ++ [b]) ++ bs)) r₂) →
        applyPatches (.moveChild path (pre.length + off) pre.length ::
          (diffNode (path ++ [pre.length]) c b ++
           diffKids path (pre.length + 1) ((a :: as).take off ++ (a :: as).drop (off + 1)) bs)) root =
          replaceSubtree path (.node k id d p h (pre ++ b :: bs)) root := by
      intro off c hget hnode hrest
      let tail := (a :: as).take off ++ (a :: as).drop (off + 1)
      simp only [applyPatches_cons, Option.bind_eq_bind, applyPatch]
      rw [modifyAt_eq_of_at? path _ root _ hat]
      dsimp only
      rw [moveAt_append pre (a :: as) off c hget]
      simp only [Option.map_some, Option.bind_some]
      obtain ⟨r₁, hr₁⟩ := replaceSubtree_isSome_of_at? path root _ (.node k id d p h (pre ++ c :: tail)) hat
      rw [hr₁, Option.bind_some]
      have hr₁at : r₁.at? path = some (.node k id d p h (pre ++ c :: tail)) :=
        at?_replaceSubtree path root _ r₁ hr₁
      have hci : (pre ++ c :: tail)[pre.length]? = some c := by simp
      have hr₁child : r₁.at? (path ++ [pre.length]) = some c :=
        at?_append_singleton path r₁ pre.length hr₁at hci
      rw [applyPatches_append, Option.bind_eq_bind]
      rw [hnode r₁ hr₁child, replaceSubtree_append_singleton path r₁ pre.length hr₁at hci]
      have hset : (pre ++ c :: tail).set pre.length b = (pre ++ [b]) ++ tail := by
        simp [List.set_append_right]
      rw [hset, replaceSubtree_replaceSubtree path root _ _ r₁ hr₁]
      obtain ⟨r₂, hr₂⟩ := replaceSubtree_isSome_of_at? path root _ (.node k id d p h ((pre ++ [b]) ++ tail)) hat
      rw [hr₂, Option.bind_some]
      have hlen : pre.length + 1 = (pre ++ [b]).length := by simp
      rw [hlen, hrest r₂ (at?_replaceSubtree path root _ r₂ hr₂),
          replaceSubtree_replaceSubtree path root _ _ r₂ hr₂]
      simp [List.append_assoc]
    unfold diffKids
    dsimp only
    by_cases hab : a = b
    · rw [ite_eq_left hab]
      subst hab
      have hlen : pre.length + 1 = (pre ++ [a]).length := by simp
      have hat' : root.at? path = some (.node k id d p h ((pre ++ [a]) ++ as)) := by
        simpa [List.append_assoc] using hat
      rw [hlen]
      simpa [List.append_assoc] using
        applyPatches_diffKids path k id d p h (pre ++ [a]) as bs root hat'
    · rw [ite_eq_right hab]
      by_cases hki : a.kind = b.kind ∧ a.id = b.id
      · rw [ite_eq_left hki]
        simp only [applyPatches_append, Option.bind_eq_bind]
        have hai : (pre ++ a :: as)[pre.length]? = some a := by simp
        have hchild := at?_append_singleton path root pre.length hat hai
        rw [applyPatches_diffNode (path ++ [pre.length]) a b hki.1 hki.2 root hchild]
        rw [replaceSubtree_append_singleton path root pre.length hat hai]
        have hset : (pre ++ a :: as).set pre.length b = (pre ++ [b]) ++ as := by
          simp [List.set_append_right]
        rw [hset]
        obtain ⟨r', hr'⟩ := replaceSubtree_isSome_of_at? path root _ (.node k id d p h ((pre ++ [b]) ++ as)) hat
        rw [hr', Option.bind_some]
        have hlen : pre.length + 1 = (pre ++ [b]).length := by simp
        rw [hlen, applyPatches_diffKids path k id d p h (pre ++ [b]) as bs r' (at?_replaceSubtree path root _ r' hr'),
            replaceSubtree_replaceSubtree path root _ _ r' hr']
        simp [List.append_assoc]
      · rw [ite_eq_right hki]
        cases hai : a.id with
        | some ka =>
          dsimp only
          by_cases hkeep : (!hasKeyed a.kind ka (b :: bs)) = true
          · rw [ite_eq_left hkeep]
            simp only [applyPatches_cons, Option.bind_eq_bind, applyPatch]
            rw [modifyAt_eq_of_at? path _ root _ hat]
            simp only [removeAt_append_cons, Option.map_some, Option.bind_some]
            obtain ⟨r', hr'⟩ := replaceSubtree_isSome_of_at? path root _ (.node k id d p h (pre ++ as)) hat
            rw [hr', Option.bind_some]
            rw [applyPatches_diffKids path k id d p h pre as (b :: bs) r' (at?_replaceSubtree path root _ r' hr')]
            exact replaceSubtree_replaceSubtree path root _ _ r' hr'
          · rw [ite_eq_right hkeep]
            cases hbi : b.id with
            | some kb =>
              dsimp only
              cases hf : findKeyed? b.kind kb as 1 with
              | none =>
                exact handleInsert fun r' hr' =>
                  applyPatches_diffKids path k id d p h (pre ++ [b]) (a :: as) bs r' hr'
              | some oc =>
                rcases oc with ⟨off, c⟩
                obtain ⟨hle, hget, hcid, hck⟩ := findKeyed?_spec hf
                have hget' : (a :: as)[off]? = some c := by
                  obtain ⟨m, rfl⟩ : ∃ m, off = m + 1 := ⟨off - 1, by omega⟩
                  simpa using hget
                exact handleMove off c hget'
                  (fun r₁ hr₁ => applyPatches_diffNode (path ++ [pre.length]) c b hck (hcid.trans hbi.symm) r₁ hr₁)
                  (fun r₂ hr₂ => applyPatches_diffKids path k id d p h (pre ++ [b]) _ bs r₂ hr₂)
            | none =>
              exact handleInsert fun r' hr' =>
                applyPatches_diffKids path k id d p h (pre ++ [b]) (a :: as) bs r' hr'
        | none =>
          dsimp only
          cases hbi : b.id with
          | some kb =>
            dsimp only
            cases hf : findKeyed? b.kind kb as 1 with
            | none =>
              exact handleInsert fun r' hr' =>
                applyPatches_diffKids path k id d p h (pre ++ [b]) (a :: as) bs r' hr'
            | some oc =>
              rcases oc with ⟨off, c⟩
              obtain ⟨hle, hget, hcid, hck⟩ := findKeyed?_spec hf
              have hget' : (a :: as)[off]? = some c := by
                obtain ⟨m, rfl⟩ : ∃ m, off = m + 1 := ⟨off - 1, by omega⟩
                simpa using hget
              exact handleMove off c hget'
                (fun r₁ hr₁ => applyPatches_diffNode (path ++ [pre.length]) c b hck (hcid.trans hbi.symm) r₁ hr₁)
                (fun r₂ hr₂ => applyPatches_diffKids path k id d p h (pre ++ [b]) _ bs r₂ hr₂)
          | none =>
            exact handleInsert fun r' hr' =>
              applyPatches_diffKids path k id d p h (pre ++ [b]) (a :: as) bs r' hr'
termination_by cur tgt => (sizeOf tgt, cur.length)
decreasing_by
  all_goals simp_wf
  all_goals first
    | (apply Prod.Lex.left; omega)
    | (apply Prod.Lex.right; omega)
end

/-- Applying `diff a b` to `a` always produces `some b`. -/
theorem apply_diff (a b : Wire σ) : applyPatches (diff a b) a = some b := by
  unfold diff
  by_cases hab : a = b
  · subst hab; simp
  · rw [ite_eq_right hab]
    by_cases hki : a.kind = b.kind ∧ a.id = b.id
    · rw [ite_eq_left hki]
      exact applyPatches_diffNode [] a b hki.1 hki.2 a rfl
    · rw [ite_eq_right hki]
      rfl

end

end LN.Render
