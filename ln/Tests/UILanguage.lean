module

public import LN.UI
import Lean.Elab.Tactic.Guard
meta import LN.Meta.UiSchema
meta import Lean.Elab.GuardMsgs

/-! What the UI language gives an app's author, checked as this file is compiled: `ui_sat` on the shapes views are
written in, matching on a view, and `ui_schema` on other languages and on declarations it refuses. -/

@[expose] public section

open LN

namespace Tests.UISat

inductive Msg | a (i : Nat) | b | s (x : String)
structure M where
  xs : List Nat
  ys : Array Nat
  o : Option Nat
  busy : Bool
  e : Except String Nat
def T (m : M) : Msg → Prop | .a i => i ∈ m.xs ∨ i ∈ m.ys ∨ m.o = some i | .b => m.busy = false | .s _ => True
def btn (i : Nat) : Html Msg := .button "x" .plain (some (.a i))

def option (m : M) : Html Msg := .col (match m.o with | some i => [btn i] | none => [])
example (m) : Tree.Sat (T m) (option m) := by ui_sat [option, btn, T]
def filterMap (m : M) : Html Msg := .col (m.xs.filterMap fun i => if i > 3 then some (btn i) else none)
example (m) : Tree.Sat (T m) (filterMap m) := by ui_sat [filterMap, btn, T]
def array (m : M) : Html Msg := .col (m.ys.map btn).toList
example (m) : Tree.Sat (T m) (array m) := by ui_sat [array, btn, T]
def takeReverse (m : M) : Html Msg := .col ((m.xs.reverse.take 5).map btn)
example (m) : Tree.Sat (T m) (takeReverse m) := by ui_sat [takeReverse, btn, T]
def reverseTake (m : M) : Html Msg := .col ((m.xs.map btn).reverse.take 5)
example (m) : Tree.Sat (T m) (reverseTake m) := by ui_sat [reverseTake, btn, T]
def dropped (m : M) : Html Msg := .col ((m.xs.map btn).drop 5)
example (m) : Tree.Sat (T m) (dropped m) := by ui_sat [dropped, btn, T]
def takeAppend (m : M) : Html Msg := .col ((m.xs.map btn ++ [Html.divider]).take 3)
example (m) : Tree.Sat (T m) (takeAppend m) := by ui_sat [takeAppend, btn, T]
def separated (m : M) : Html Msg := .col ((m.xs.map btn).intersperse .divider)
example (m) : Tree.Sat (T m) (separated m) := by ui_sat [separated, btn, T]
def toList (m : M) : Html Msg := .col ((m.o.map btn).toList ++ [.divider])
example (m) : Tree.Sat (T m) (toList m) := by ui_sat [toList, btn, T]
def handlerMatch (m : M) : Html Msg := .button "x" .plain (match m.o with | some i => some (.a i) | none => none)
example (m) : Tree.Sat (T m) (handlerMatch m) := by ui_sat [handlerMatch, T]
def handlerGuard (m : M) : Html Msg := .button "x" .plain (do guard (!m.busy); return .b)
example (m) : Tree.Sat (T m) (handlerGuard m) := by ui_sat [handlerGuard, T]
def handlerFilter (m : M) : Html Msg := .button "x" .plain (m.o.filter (· > 2) |>.map .a)
example (m) : Tree.Sat (T m) (handlerFilter m) := by ui_sat [handlerFilter, T]
def handlerElse (m : M) : Html Msg := .button "x" .plain (m.o.map .a <|> (if m.busy then none else some .b))
example (m) : Tree.Sat (T m) (handlerElse m) := by ui_sat [handlerElse, T]
def ifLet (m : M) : Html Msg :=
  let c := if let some i := m.o then btn i else .divider
  .col [c, if m.busy then .divider else .button "b" .plain (some .b)]
example (m) : Tree.Sat (T m) (ifLet m) := by ui_sat [ifLet, btn, T]
def payloadIf (m : M) : Html Msg :=
  .picker "p" (m.xs.map toString) 0 fun i => if h : i < m.xs.length then .a m.xs[i] else .s ""
example (m) : Tree.Sat (T m) (payloadIf m) := by ui_sat [payloadIf, T]
def payloadMatch (m : M) : Html Msg :=
  .picker "p" (m.xs.map toString) 0 fun i => match m.xs[i]? with | some x => .a x | none => .s ""
example (m) : Tree.Sat (T m) (payloadMatch m) := by ui_sat [payloadMatch, T]
def zipIdx (m : M) : Html Msg := .col (m.xs.zipIdx.map fun (x, _) => btn x)
example (m) : Tree.Sat (T m) (zipIdx m) := by ui_sat [zipIdx, btn, T]
def mapIdx (m : M) : Html Msg := .col (m.xs.mapIdx fun i x => .identified s!"row-{i}" (btn x))
example (m) : Tree.Sat (T m) (mapIdx m) := by ui_sat [mapIdx, btn, T]
def except (m : M) : Html Msg := .col (match m.e with
  | .ok _ => [.button "b" .plain (if m.busy then none else some .b)]
  | .error s => [.text s .body, .button "b" .plain (if !m.busy then some .b else none)])
example (m) : Tree.Sat (T m) (except m) := by ui_sat [except, T]

-- a helper that calls itself needs its own lemma, by induction
def rows : List Nat → List (Html Msg) | [] => [] | i :: is => btn i :: rows is
theorem satAll_rows {P : Msg → Prop} : ∀ {is}, Tree.SatAll P (rows is) ↔ ∀ i ∈ is, P (.a i)
  | [] => by simp [rows]
  | i :: is => by simp [rows, btn, satAll_rows (is := is)]
def recursive (m : M) : Html Msg := .col (rows m.xs)
example (m) : Tree.Sat (T m) (recursive m) := by ui_sat [recursive, satAll_rows, T]

-- a view that sends what it may not is not proven, and what is missing is shown
def bad (_ : M) : Html Msg := .col [.button "b" .plain (some .b)]
/--
error: unsolved goals
m : M
⊢ m.busy = false
-/
#guard_msgs in example (m) : Tree.Sat (T m) (bad m) := by simp [bad, T]
/--
error: unsolved goals
m : M
⊢ m.busy = false
-/
#guard_msgs in example (m) : Tree.Sat (T m) (bad m) := by ui_sat [bad, T]
end Tests.UISat

namespace Tests.UIMatch

/-! Taking a view apart, on both sides: the view an app wrote and the wire a host has. -/

def label? {msg} : Html msg → Option String
  | .node .button (props := ⟨label, _⟩) .. => some label
  | .node .text (props := p) .. => some p.s
  | _ => none

def tapped? {msg} : Html msg → Option msg
  | .node .button (on := h) .. => (h .onClick).map (· ())
  | _ => none

def enabled : Wire UI → Bool
  | .node .button (on := h) .. => h .onClick
  | .node .input (on := h) .. => h .onInput && h .onSubmit
  | _ => false

example : label? (msg := Nat) (.button "Go" .plain (some 3)) = some "Go" := rfl
example : label? (msg := Nat) (.identified "t" (.text "a" .body)) = some "a" := rfl
example : tapped? (msg := Nat) (.button "Go" .plain (some 3)) = some 3 := rfl
example : enabled (UI.toWire (msg := Nat) (.button "Go" .plain none)) = false := rfl
example : enabled (UI.toWire (msg := String) (.input .plain "" "" "" id (some "x"))) = true := rfl

end Tests.UIMatch

/-! Languages that try the command: values that depend on the node, names the generated code could have captured, many
slots, no slots at all. -/
namespace Tests.UISchemas

structure Plain where
  deriving @[expose] DecidableEq, Codec

ui_schema Mini as View with Plain where
  | label (s : String)
  | choice (options : List String) (onSelect : edit (Fin options.length)) (onPeek : act? (Fin options.length) := none)
  | named box (title : String) (onTap : act) (children : rows [label, choice]) (wide : Bool := false)
  | root shell (children : kids)

inductive Msg | pick (s : String) | tap
  deriving @[expose] DecidableEq
def opts := ["a", "b", "c"]
def v : View Msg := .box "t" .tap [.label "x", .choice opts (fun i => .pick opts[i])] (wide := true)
def tapBox : Event := { frame := 0, path := [], kind := 2, slot := 0, body := .empty }
example : v.dispatch tapBox = some .tap := rfl
example : v.toWire.advertises tapBox = true := rfl
example : Mini.childRule .box .label = true := rfl
example : Mini.childRule .box .box = false := rfl
example : Mini.childRule .label .label = false := rfl
example : Mini.childRule .shell .label = true := rfl
example : Mini.childRule .shell .shell = false := rfl
example : Mini.slotClass .choice .onSelect = .edit := rfl
example : Mini.needsId .choice = true := rfl
example : Mini.needsId .label = false := rfl
example (P : Msg → Prop) (h : ∀ s, P (.pick s)) (t : P .tap) : Tree.Sat P v := by ui_sat [v, h, t]

ui_schema N1 as V1 with Plain where
  | one (P f Q g : String) (p : Nat) (t σ : Bool) (onA : act (Fin p))
ui_schema N2 as V2 with Plain where
  | one (msg m x0 h0 : String) (onA : act?)
ui_schema N3 as V3 with Plain where
  | one (n : Nat) (s v h k : String) (a b c onA : act? (Fin n)) (onB : edit (List Nat)) (id decor : act)
ui_schema N4 as V4 with Plain where
  | one (list : List (String × Nat)) (onA : act (Fin list.length × Bool))
  | two (x : Option Nat) (w : Int) (onA onB onC : act?)
  | three (onA : act)
ui_schema N5 as V5 with Plain where
  | sat (map : String) (onA onB : act)
  | list (l : List Nat)

/-! Declarations it refuses, and what it says. -/

/-- error: a kind cannot be called `node`: `.node` after a view is already `LN.Tree.node` -/
#guard_msgs in ui_schema X as Y with Plain where
  | node (a : String)
/-- error: a kind cannot be called `rec`: Lean uses the name in every type -/
#guard_msgs in ui_schema X as Y with Plain where
  | rec (a : String)
/-- error: `one` is there twice -/
#guard_msgs in ui_schema X as Y with Plain where
  | one (a : String)
  | one (b : String)
/-- error: `one` and `One` differ only in their first letter, so their types would clash -/
#guard_msgs in ui_schema X as Y with Plain where
  | One (a : String)
  | one (b : String)
/-- error: there is no kind `buton` -/
#guard_msgs in ui_schema X as Y with Plain where
  | button (label : String)
  | bar (children : kids [button, buton])
/-- error: `a` is there twice -/
#guard_msgs in ui_schema X as Y with Plain where
  | a (s : String)
  | b (children : kids [a, a])
/-- error: `r` may only stand at the root -/
#guard_msgs in ui_schema X as Y with Plain where
  | root r (s : String)
  | b (children : kids [r])
/-- error: `one` has its children already, in `a` -/
#guard_msgs in ui_schema X as Y with Plain where
  | one (a b : kids)
/-- error: `a` is there twice -/
#guard_msgs in ui_schema X as Y with Plain where
  | one (a : String) (a : Nat)
/-- error: a binder cannot be called `mk`: Lean uses the name in every type -/
#guard_msgs in ui_schema X as Y with Plain where
  | one (mk : String)
/-- error: an `edit` carries the control's new value: `edit String` -/
#guard_msgs in ui_schema X as Y with Plain where
  | one (onA : edit)
/-- error: `one`: the type of `i` depends on the property `n`. A property's type stands alone; a handler's may depend, as in `act (Fin n)` -/
#guard_msgs in ui_schema X as Y with Plain where
  | one (n : Nat) (i : Fin n)
/-- error: `one`: the property `f` is a function. A handler's type is `act T` or `edit T` -/
#guard_msgs in ui_schema X as Y with Plain where
  | one (f : String → Nat)

inductive Shape | round (r : Nat) | square
  deriving DecidableEq
/--
error: `one`: the property `s` needs `Codec` of
  Shape
A structure or an enumeration of your own gets it with `deriving DecidableEq, LN.Codec`.
-/
#guard_msgs in ui_schema X as Y with Plain where
  | one (s : Shape)
/--
error: `one`: the value of `onA` needs `Codec` of
  Shape
A structure or an enumeration of your own gets it with `deriving DecidableEq, LN.Codec`.
-/
#guard_msgs in ui_schema X as Y with Plain where
  | one (onA : act Shape)
/-- error: deriving Codec: `Shape.round` has fields; only structures and enumerations have a codec made -/
#guard_msgs in deriving instance Codec for Shape

end Tests.UISchemas
