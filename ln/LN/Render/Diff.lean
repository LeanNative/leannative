module
prelude

public import LN.Render.Patch
meta import Init

/-!
Pure tree reconciler `diff : Wire σ → Wire σ → List (Patch σ)` for any `Schema`.

- Reuses equal subtrees with zero patches (`if a = b then []`).
- Reuses same-kind / same-id siblings in place (updating only changed `decor`, `props`, `slots`,
  and children).
- Matches keyed siblings (`id = some key`, same `kind`) across moves via `moveChild`, and prunes
  removed keyed siblings early via `removeChild` so deleting from the front of a list emits a
  single removal instead of shifting every trailing sibling.
-/

public section

namespace LN.Render

open LN

section
variable {σ : Schema} [Schema.Data σ]

/-- Find the first node in `xs` with `id = some key` and `kind = k`, returning its offset and node. -/
@[expose] def findKeyed? (k : σ.Kind) (key : String) : List (Wire σ) → Nat → Option (Nat × Wire σ)
  | [], _ => none
  | c :: cs, off =>
    if c.id = some key ∧ c.kind = k then some (off, c)
    else findKeyed? k key cs (off + 1)

/-- Whether any node in `tgt` has `id = some key` and `kind = k`. -/
@[expose] def hasKeyed (k : σ.Kind) (key : String) (tgt : List (Wire σ)) : Bool :=
  tgt.any fun c => decide (c.id = some key ∧ c.kind = k)

mutual
/-- Reconcile two nodes at `path` that have the same `kind` and `id`. -/
@[expose] def diffNode (path : List Nat) (a b : Wire σ) : List (Patch σ) :=
  if a = b then []
  else
    match a, b with
    | .node ka _ da pa ha csa, .node kb _ db pb hb csb =>
      if hk : ka = kb then
        let pDecor := if da = db then [] else [.updateDecor path db]
        let pProps := if hk ▸ pa = pb then [] else [.updateProps path kb pb]
        let pSlots := if hk ▸ ha = hb then [] else [.updateSlots path kb hb]
        pDecor ++ pProps ++ pSlots ++ diffKids path 0 csa csb
      else []
termination_by (sizeOf b, 0)
decreasing_by
  simp_wf
  exact Prod.Lex.left _ _ (by simp; omega)

/-- Reconcile remaining current children `cur` into target children `tgt` starting at index `idx`
under parent `path`. -/
@[expose] def diffKids (path : List Nat) (idx : Nat) (cur tgt : List (Wire σ)) : List (Patch σ) :=
  match tgt with
  | [] => List.replicate cur.length (.removeChild path idx)
  | b :: bs =>
    match cur with
    | [] => .insertChild path idx b :: diffKids path (idx + 1) [] bs
    | a :: as =>
      if a = b then
        diffKids path (idx + 1) as bs
      else if a.kind = b.kind ∧ a.id = b.id then
        diffNode (path ++ [idx]) a b ++ diffKids path (idx + 1) as bs
      else
        match a.id with
        | some ka =>
          if !hasKeyed a.kind ka (b :: bs) then
            .removeChild path idx :: diffKids path idx as (b :: bs)
          else
            match b.id with
            | some kb =>
              match findKeyed? b.kind kb as 1 with
              | some (off, c) =>
                let rest := (a :: as).take off ++ (a :: as).drop (off + 1)
                .moveChild path (idx + off) idx ::
                  diffNode (path ++ [idx]) c b ++ diffKids path (idx + 1) rest bs
              | none =>
                .insertChild path idx b :: diffKids path (idx + 1) (a :: as) bs
            | none =>
              .insertChild path idx b :: diffKids path (idx + 1) (a :: as) bs
        | none =>
          match b.id with
          | some kb =>
            match findKeyed? b.kind kb as 1 with
            | some (off, c) =>
              let rest := (a :: as).take off ++ (a :: as).drop (off + 1)
              .moveChild path (idx + off) idx ::
                diffNode (path ++ [idx]) c b ++ diffKids path (idx + 1) rest bs
            | none =>
              .insertChild path idx b :: diffKids path (idx + 1) (a :: as) bs
          | none =>
            .insertChild path idx b :: diffKids path (idx + 1) (a :: as) bs
termination_by (sizeOf tgt, cur.length)
decreasing_by
  all_goals simp_wf
  all_goals first
    | (apply Prod.Lex.left; omega)
    | (apply Prod.Lex.right; omega)
end

/-- Compute a minimal patch sequence transforming `a` into `b`. -/
@[expose] def diff (a b : Wire σ) : List (Patch σ) :=
  if a = b then []
  else if a.kind = b.kind ∧ a.id = b.id then
    diffNode [] a b
  else
    [.replaceRoot b]

end

end LN.Render
