import Lean.Expr

/-! Not LeanNative code: it marks where the link recipe stops. `Lean.Expr` needs an inline that no Init or Std module
calls (lean_expr_data) and functions that only libleancpp has (lean_expr_mk_data and its relatives). -/

@[noinline] def data (e : Lean.Expr) : UInt64 := e.data
@[noinline] def hashOf (e : Lean.Expr) : UInt64 := e.hash
unsafe def main : IO Unit := do
  let e := Lean.Expr.app (.bvar 3) (.sort .zero)
  IO.println s!"{data e} {hashOf e} {e} {isExclusiveUnsafe #[1, 2]}"
