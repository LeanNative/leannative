module
prelude

public import LN.Core.Wire
meta import Init

/-!
Typed tree patches for any `Schema` and their total semantics `applyPatch` / `applyPatches`.

Every patch targets a node by its child-index path (`List Nat`, `[]` for the root) in the current
`Wire σ`. Operations are minimal, deterministic, and map directly to native view-tree mutations.
-/

public section

namespace LN.Render

open LN

/-- A single atomic mutation on a `Wire σ`. -/
inductive Patch (σ : Schema) where
  | replaceRoot (tree : Wire σ)
  | updateDecor (path : List Nat) (decor : σ.Decor)
  | updateProps (path : List Nat) (kind : σ.Kind) (props : σ.Props kind)
  | updateSlots (path : List Nat) (kind : σ.Kind) (on : σ.Slot kind → Bool)
  | insertChild (path : List Nat) (index : Nat) (child : Wire σ)
  | removeChild (path : List Nat) (index : Nat)
  | moveChild (path : List Nat) (fromIdx toIdx : Nat)

namespace Patch

variable {σ : Schema} [Schema.Data σ]

/-- Structural Boolean equality for `Patch σ`. -/
@[expose] def beq : Patch σ → Patch σ → Bool
  | .replaceRoot a, .replaceRoot b => decide (a = b)
  | .updateDecor p₁ d₁, .updateDecor p₂ d₂ => decide (p₁ = p₂) && decide (d₁ = d₂)
  | .updateProps p₁ k₁ pr₁, .updateProps p₂ k₂ pr₂ =>
    if hk : k₁ = k₂ then
      match k₂, hk, pr₂ with
      | _, rfl, pr₂ => decide (p₁ = p₂) && decide (pr₁ = pr₂)
    else false
  | .updateSlots p₁ k₁ h₁, .updateSlots p₂ k₂ h₂ =>
    if hk : k₁ = k₂ then
      match k₂, hk, h₂ with
      | _, rfl, h₂ => decide (p₁ = p₂) && decide (h₁ = h₂)
    else false
  | .insertChild p₁ i₁ c₁, .insertChild p₂ i₂ c₂ =>
    decide (p₁ = p₂) && decide (i₁ = i₂) && decide (c₁ = c₂)
  | .removeChild p₁ i₁, .removeChild p₂ i₂ =>
    decide (p₁ = p₂) && decide (i₁ = i₂)
  | .moveChild p₁ f₁ t₁, .moveChild p₂ f₂ t₂ =>
    decide (p₁ = p₂) && decide (f₁ = f₂) && decide (t₁ = t₂)
  | _, _ => false

theorem beq_iff (a b : Patch σ) : beq a b = true ↔ a = b := by
  cases a <;> cases b <;> (simp only [beq]; first
    | exact iff_of_false Bool.false_ne_true (by intro h; cases h)
    | try simp only [Bool.and_eq_true, decide_eq_true_eq])
  · exact ⟨fun h => by subst h; rfl, fun h => by cases h; rfl⟩
  · exact ⟨fun ⟨h1, h2⟩ => by subst h1; subst h2; rfl, fun h => by cases h; exact ⟨rfl, rfl⟩⟩
  · split
    · next hk =>
      subst hk; dsimp only
      simp only [Bool.and_eq_true, decide_eq_true_eq]
      exact ⟨fun ⟨h1, h2⟩ => by subst h1; subst h2; rfl, fun h => by cases h; exact ⟨rfl, rfl⟩⟩
    · next hk => exact iff_of_false nofun (fun h => by cases h; exact hk rfl)
  · split
    · next hk =>
      subst hk; dsimp only
      simp only [Bool.and_eq_true, decide_eq_true_eq]
      exact ⟨fun ⟨h1, h2⟩ => by subst h1; subst h2; rfl, fun h => by cases h; exact ⟨rfl, rfl⟩⟩
    · next hk => exact iff_of_false nofun (fun h => by cases h; exact hk rfl)
  · exact ⟨fun ⟨⟨h1, h2⟩, h3⟩ => by subst h1; subst h2; subst h3; rfl,
           fun h => by cases h; exact ⟨⟨rfl, rfl⟩, rfl⟩⟩
  · exact ⟨fun ⟨h1, h2⟩ => by subst h1; subst h2; rfl, fun h => by cases h; exact ⟨rfl, rfl⟩⟩
  · exact ⟨fun ⟨⟨h1, h2⟩, h3⟩ => by subst h1; subst h2; subst h3; rfl,
           fun h => by cases h; exact ⟨⟨rfl, rfl⟩, rfl⟩⟩

instance : DecidableEq (Patch σ) := fun a b => decidable_of_iff _ (beq_iff a b)

end Patch

/-! ## Total list operations for child manipulation -/

/-- Insert `x` at position `i` (`0 ≤ i ≤ xs.length`). -/
@[expose] def insertAt {α : Type} (i : Nat) (x : α) (xs : List α) : Option (List α) :=
  if i ≤ xs.length then some (xs.take i ++ x :: xs.drop i) else none

/-- Remove the element at position `i` (`i < xs.length`). -/
@[expose] def removeAt {α : Type} (i : Nat) (xs : List α) : Option (List α) :=
  if i < xs.length then some (xs.take i ++ xs.drop (i + 1)) else none

/-- Remove the element at `fromIdx` and insert it at `toIdx` (`fromIdx, toIdx < xs.length`). -/
@[expose] def moveAt {α : Type} (fromIdx toIdx : Nat) (xs : List α) : Option (List α) :=
  match xs[fromIdx]? with
  | none => none
  | some x =>
    let rest := xs.take fromIdx ++ xs.drop (fromIdx + 1)
    if toIdx ≤ rest.length then some (rest.take toIdx ++ x :: rest.drop toIdx) else none

/-! ## Total tree modification and patch application -/

section
variable {σ : Schema}

/-- Apply `f` to the subtree at child-index path `path`. -/
@[expose] def modifyAt : List Nat → (Wire σ → Option (Wire σ)) → Wire σ → Option (Wire σ)
  | [], f, t => f t
  | i :: p, f, .node k id d props on cs =>
    match cs[i]? with
    | none => none
    | some c =>
      match modifyAt p f c with
      | none => none
      | some c' => some (.node k id d props on (cs.set i c'))

/-- Replace the subtree at `path` with `sub`. -/
@[expose] def replaceSubtree (path : List Nat) (sub root : Wire σ) : Option (Wire σ) :=
  modifyAt path (fun _ => some sub) root

/-- Apply a single `Patch` to a `Wire σ`. Returns `none` if the path, index, or node kind is invalid. -/
@[expose] def applyPatch [Schema.Data σ] : Patch σ → Wire σ → Option (Wire σ)
  | .replaceRoot t, _ => some t
  | .updateDecor path d, root =>
    modifyAt path (fun | .node k i _ p h cs => some (.node k i d p h cs)) root
  | .updateProps path k p, root =>
    modifyAt path (fun
      | .node k' i d _ h cs =>
        if hk : k' = k then some (.node k i d p (hk ▸ h) cs) else none) root
  | .updateSlots path k h, root =>
    modifyAt path (fun
      | .node k' i d p _ cs =>
        if hk : k' = k then some (.node k i d (hk ▸ p) h cs) else none) root
  | .insertChild path idx c, root =>
    modifyAt path (fun
      | .node k i d p h cs =>
        (insertAt idx c cs).map fun cs' => .node k i d p h cs') root
  | .removeChild path idx, root =>
    modifyAt path (fun
      | .node k i d p h cs =>
        (removeAt idx cs).map fun cs' => .node k i d p h cs') root
  | .moveChild path fromIdx toIdx, root =>
    modifyAt path (fun
      | .node k i d p h cs =>
        (moveAt fromIdx toIdx cs).map fun cs' => .node k i d p h cs') root

/-- Apply a sequence of patches in order, failing on the first invalid patch. -/
@[expose] def applyPatches [Schema.Data σ] : List (Patch σ) → Wire σ → Option (Wire σ)
  | [], t => some t
  | p :: ps, t => applyPatch p t >>= applyPatches ps

@[simp] theorem applyPatches_nil [Schema.Data σ] (t : Wire σ) :
    applyPatches ([] : List (Patch σ)) t = some t := rfl

@[simp] theorem applyPatches_cons [Schema.Data σ] (p : Patch σ) (ps : List (Patch σ)) (t : Wire σ) :
    applyPatches (p :: ps) t = applyPatch p t >>= applyPatches ps := rfl

theorem applyPatches_append [Schema.Data σ] : ∀ (ps qs : List (Patch σ)) (t : Wire σ),
    applyPatches (ps ++ qs) t = applyPatches ps t >>= applyPatches qs
  | [], qs, t => by simp [applyPatches]
  | p :: ps, qs, t => by
    simp only [List.cons_append, applyPatches, Option.bind_eq_bind]
    cases applyPatch p t with
    | none => rfl
    | some t' => exact applyPatches_append ps qs t'

end

end LN.Render
