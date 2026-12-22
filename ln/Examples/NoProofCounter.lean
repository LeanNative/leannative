module

public import LN.Core.RtProofs
public import LN.Test.Journey
public import LN.UI

/-!
An example app whose view needs **no separate proof** (`ui_sat` is never invoked).

`rawView` can be edited arbitrarily; `guard` maps every raw message into a `Msg` satisfying `Fits m`
before `Tree.mapMsg` wraps the view, so `Tree.sat_guarded` proves `Spec.view_sat` once and for all.
-/

@[expose] public section

namespace Examples.NoProofCounter

open LN LN.Test

def limit : Nat := 3

structure Model where
  count : Nat := 0
  deriving DecidableEq, Repr, Inhabited

inductive RawMsg where
  | inc
  | dec
  | reset
  deriving DecidableEq, Repr

inductive Msg where
  | inc
  | dec
  | reset
  | ignored
  deriving DecidableEq, Repr

/-- Every message allowed for `m` preserves `0 ≤ count ≤ limit`. -/
def Fits (m : Model) : Msg → Prop
  | .inc => m.count < limit
  | .dec => 0 < m.count
  | .reset => True
  | .ignored => True

/-- Total guard: maps out-of-range actions to `.ignored`, so every message satisfies `Fits m`. -/
def guard (m : Model) : RawMsg → Msg
  | .inc => if m.count < limit then .inc else .ignored
  | .dec => if 0 < m.count then .dec else .ignored
  | .reset => .reset

theorem guard_fits (m : Model) (r : RawMsg) : Fits m (guard m r) := by
  cases r <;> simp only [guard] <;> (try split) <;> simp [Fits, *]

def update : Msg → Model → Model × Cmd Msg
  | .inc, m => ({ m with count := if m.count < limit then m.count + 1 else m.count }, .none)
  | .dec, m => ({ m with count := m.count - 1 }, .none)
  | .reset, _ => ({ count := 0 }, .none)
  | .ignored, m => (m, .none)

/-- Unverified raw view — notice no `ui_sat` theorem is written for it. -/
def rawView (_env : Env) (m : Model) : Html RawMsg :=
  .identified "counter-root" <| .screen "Counter" none
    [ .identified "value" <| .text s!"Count: {m.count}" .title
    , .identified "buttons" <| .row
        [ .button "−" .plain (some .dec)
        , .spacer
        , .button "+" .primary (some .inc)
        , .spacer
        , .button "Reset" .plain (some .reset) ] ]

def view (env : Env) (m : Model) : Html Msg :=
  (rawView env m).mapMsg (guard m)

def app : App UI Model Msg where
  init := ({}, .none)
  update := update
  view := view

/-- Zero separate proof over `rawView`: `Tree.sat_guarded` covers any view automatically. -/
def spec : Spec app where
  Inv m := m.count ≤ limit
  Target := Fits
  init_inv := by simp [app, limit]
  update_inv msg m h := by
    cases msg <;> simp only [app, update] <;> (try split) <;> omega
  view_sat env m _ := Tree.sat_guarded (guard_fits m) (rawView env m)

/-- Clamped counter journey on `MemHost`. -/
def journey : UIJourney Model Msg where
  name := "No-proof guarded counter"
  description := "Tapping below 0 or above limit is safely ignored while `Spec.trace_origin` holds without a view proof."
  steps :=
    [ .base .expectValid
    , .see "Count: 0"
    , .click "−"
    , .see "Count: 0"
    , .click "+"
    , .click "+"
    , .click "+"
    , .see "Count: 3"
    , .click "+"
    , .see "Count: 3"
    , .click "Reset"
    , .see "Count: 0" ]

end Examples.NoProofCounter
