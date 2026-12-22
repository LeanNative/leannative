module

public import LN.Core.Sat
public import LN.Core.Wire
public meta import Lean.Elab.Command
public meta import Lean.Elab.Deriving.Basic

/-!
`ui_schema`: a UI language from one declaration.

```
ui_schema UI as Html with Decor where
  /-- `onSubmit = none` means the return key does nothing. -/
  | field (placeholder value : String) (onInput : edit String) (onSubmit : act?)
  | list (children : rows)
  | named alert (title : String) (children : kids [button])
```

`Decor` is the type of what every node may have beside its kind's own; `{}` must be a value of it. A binder is a
property of the node, unless its type is one of these:

| Type | The binder is |
|---|---|
| `act`, `act T`, `edit T` | a handler, of nothing or of a `T`. `LN.SlotClass` says what tells an act from an edit |
| `act?`, `act? T`, `edit? T` | a handler that may be absent |
| `kids`, `kids [a, b]` | the children: any, or only of those kinds. A kind without such a binder has none |
| `rows`, `rows [a, b]` | the children, each of which needs an id |

`T` may name the node's own properties: `act (Fin options.length)`. A property's type may not. `named` before a kind:
each such node needs an id, as does each node with an `edit`. `root` before a kind: a node of this kind may only stand
at the root of a tree (`childRule _ k = false`).

The command makes, for `UI as Html`:

- `UI.Kind`, and for each kind that has any, the structure `UI.FieldProps` and the enumeration `UI.FieldSlot`;
- the schema `UI` and its `Schema.Data`; `Html msg`, the view's type; `UI.toWire`, which is `Tree.toWire`
  (`UI.toWire_eq`) compiled for this language;
- for each kind the function an app calls, `Html.field`, with the binders in the order and with the defaults written;
- what `Sat` says of it, `Html.sat_field`, and what renaming its messages does, `Html.map_field`.

A module that uses the command says `meta import LN.Meta.UiSchema`. In its C, only the functions
`meta_initialize_…` and `initialize_…` name this module; an app's `main` calls `runtime_initialize_…`, which does not,
so an app links without this module's object (`../../README.md`).
-/

public meta section

namespace LN.UiSchema

open Lean Elab Command Parser.Term

/-! ## `deriving Codec`, for structures and enumerations -/

/-- Whether one of the types has a codec that always writes something. -/
private def anySolid (types : Array Expr) : MetaM Bool := types.anyM fun t => do
  let some c ← Meta.synthInstance? (← Meta.mkAppM ``Codec #[t]) | return false
  return (← Meta.synthInstance? (← Meta.mkAppOptM ``Codec.Solid #[t, c])).isSome

private def structureCodec (n : Name) (i : InductiveVal) : CommandElabM Unit := do
  let id := mkCIdent n
  let fields := getStructureFields (← getEnv) n
  if fields.isEmpty then
    elabCommand <| ← `(instance : LN.Codec $id :=
      .of (β := Unit) (fun _ => ()) (fun _ => {}) (fun _ => rfl) (fun _ => rfl))
    return
  let xs := fields.mapIdx fun i _ => mkIdent (.mkSimple s!"x{i}")
  let reads ← fields.mapM fun f => `(a.$(mkIdent f):ident)
  let to ← `(fun a : $id => ($(reads[0]!), $(reads[1:]),*))
  elabCommand <| ← `(instance : LN.Codec $id :=
    .of $to (fun ($(xs[0]!), $(xs[1:]),*) => ⟨$xs,*⟩) (fun _ => rfl) (fun _ => rfl))
  let solid ← liftTermElabM do
    Meta.forallTelescope (← getConstInfoCtor i.ctors.head!).type fun args _ => do
      anySolid (← args.mapM fun a => Meta.inferType a)
  if solid then elabCommand <| ← `(instance : LN.Codec.Solid $id := .via $to fun _ _ => rfl)

private def enumCodec (n : Name) (i : InductiveVal) : CommandElabM Unit := do
  for c in i.ctors do
    if (← getConstInfoCtor c).numFields > 0 then
      throwError "deriving Codec: `{.ofConstName c}` has fields; only structures and enumerations have a codec made"
  let id := mkCIdent n
  let all := i.ctors.toArray.map mkCIdent
  elabCommand <| ← `(instance : LN.Codec $id :=
    .enum [$all,*] (fun a => a.ctorIdx) (by intro a; cases a <;> rfl) (by decide))
  elabCommand <| ← `(instance : LN.Codec.Solid $id := .via (fun a : $id => a.ctorIdx) fun _ _ => rfl)

def mkCodec (names : Array Name) : CommandElabM Bool := do
  for n in names do
    let some (.inductInfo i) := (← getEnv).find? n | return false
    if i.numParams + i.numIndices > 0 then throwError "deriving Codec: `{.ofConstName n}` has parameters"
    if isStructure (← getEnv) n then structureCodec n i else enumCodec n i
  return true

initialize registerDerivingHandler ``LN.Codec mkCodec

/-! ## Reading a declaration -/

syntax kindRootNamed := &"root " &"named " rawIdent
syntax kindNamedRoot := &"named " &"root " rawIdent
syntax kindRoot := &"root " rawIdent
syntax kindNamed := &"named " rawIdent
syntax kindDecl := ppLine atomic((docComment)? "| ")
  (atomic(kindRootNamed) <|> atomic(kindNamedRoot) <|> atomic(kindRoot) <|> atomic(kindNamed) <|> rawIdent)
  (ppSpace bracketedBinder)*
syntax (name := uiSchema) (docComment)?
  "ui_schema " ident &" as " ident " with " ident " where" kindDecl* : command

inductive Role where
  | prop (type : Term)
  | handler (edit optional : Bool) (payload : Option Term)
  /-- `only`: the kinds allowed, when not all are. -/
  | kids (rows : Bool) (only : Option (Array Ident))

structure Field where
  name : Ident
  role : Role
  default : Option Term

structure KindDecl where
  name : Ident
  named : Bool
  root : Bool
  doc : Option (TSyntax ``Parser.Command.docComment)
  fields : Array Field

def Field.isProp (f : Field) : Bool := f.role matches .prop _
def KindDecl.props (k : KindDecl) := k.fields.filter (·.isProp)
def KindDecl.slots (k : KindDecl) := k.fields.filter (·.role matches .handler ..)
def KindDecl.kids? (k : KindDecl) := k.fields.find? (·.role matches .kids ..)
def KindDecl.str (k : KindDecl) : String := k.name.getId.getString!

private def roleOf (t : Term) : CommandElabM Role := do
  let (head, arg) := match t with
    | `($f:ident $a) => (f.getId, some a)
    | `($f:ident) => (f.getId, none)
    | _ => (.anonymous, none)
  let kids (rows : Bool) : CommandElabM Role := match arg with
    | none => return .kids rows none
    | some a => match a with
      | `([$ks:ident,*]) => return .kids rows (some ks)
      | _ => throwErrorAt a "the kinds that may stand here are written `[button, text]`"
  match head with
  | `act => return .handler false false arg
  | `act? => return .handler false true arg
  | `edit =>
    if arg.isNone then throwErrorAt t "an `edit` carries the control's new value: `edit String`"
    return .handler true false arg
  | `edit? =>
    if arg.isNone then throwErrorAt t "an `edit?` carries the control's new value: `edit? String`"
    return .handler true true arg
  | `kids => kids false
  | `rows => kids true
  | _ => return .prop t

/-- Names Lean gives to parts of every type. -/
private def taken : List String := ["mk", "rec", "recOn", "casesOn", "noConfusion", "noConfusionType", "below",
  "brecOn", "ctorIdx", "toCtorIdx", "ofNat", "ctorElim", "ctorElimType"]

private def readKind (s : TSyntax ``kindDecl) : CommandElabM KindDecl := do
  let (doc, root, named, n, bs) ← match s with
    | `(kindDecl| $[$doc]? | root named $n $bs*) => pure (doc, true, true, n, bs)
    | `(kindDecl| $[$doc]? | named root $n $bs*) => pure (doc, true, true, n, bs)
    | `(kindDecl| $[$doc]? | root $n $bs*) => pure (doc, true, false, n, bs)
    | `(kindDecl| $[$doc]? | named $n $bs*) => pure (doc, false, true, n, bs)
    | `(kindDecl| $[$doc]? | $n:ident $bs*) => pure (doc, false, false, n, bs)
    | _ => throwUnsupportedSyntax
  unless n.getId.isAtomic do throwErrorAt n "a kind's name is one word"
  let name := n.getId.getString!
  if taken.contains name then throwErrorAt n "a kind cannot be called `{name}`: Lean uses the name in every type"
  if (← getEnv).contains (``LN.Tree ++ n.getId) then
    throwErrorAt n "a kind cannot be called `{name}`: `.{name}` after a view is already `LN.Tree.{name}`"
  let mut fields := #[]
  for b in bs do
    let `(bracketedBinder| ($xs* : $t $[:= $d]?)) := b
      | throwErrorAt b "a kind's binder is `(name : type)` or `(name : type := default)`"
    let role ← roleOf t
    for x in xs do
      let `($x:ident) := x | throwErrorAt x "a name is expected"
      if fields.any (·.name.getId == x.getId) then throwErrorAt x "`{x.getId}` is there twice"
      if taken.contains (toString x.getId) then
        throwErrorAt x "a binder cannot be called `{x.getId}`: Lean uses the name in every type"
      fields := fields.push { name := x, role, default := d }
  let kids := fields.filter (·.role matches .kids ..)
  if h : kids.size > 1 then throwErrorAt kids[1].name "`{name}` has its children already, in `{kids[0].name.getId}`"
  return { name := n, named, root, doc, fields }

private partial def mentions (names : Array Name) (s : Syntax) : Option Syntax :=
  match s with
  | .ident _ _ n _ => if names.contains n.getRoot then some s else none
  | .node _ _ args => args.findSome? (mentions names)
  | _ => none

/-- `t` with each of the node's properties read from `p`. -/
private def atProps (props : Array Field) (p : Ident) (t : Term) : CommandElabM Term := do
  let r ← t.raw.replaceM fun s => match s with
    | .ident _ _ n _ =>
      return if props.any (·.name.getId == n.getRoot) then some (mkIdentFrom s (p.getId ++ n)) else none
    | _ => return none
  return ⟨r⟩

/-- An error at the binder, in the declaration's own words, for a type the generated code could do nothing with. -/
private def checkTypes (k : KindDecl) : CommandElabM Unit := do
  let names := k.props.map (·.name.getId)
  for f in k.props do
    let .prop t := f.role | continue
    if let some s := mentions names t then
      throwErrorAt s "`{k.str}`: the type of `{f.name.getId}` depends on the property `{s.getId}`. A property's type \
        stands alone; a handler's may depend, as in `act (Fin n)`"
  let binders ← k.props.mapM fun f => do
    let .prop t := f.role | throwUnsupportedSyntax
    `(bracketedBinder| ($f.name : $t))
  liftTermElabM <| Term.elabBinders binders fun _ => do
    let type (t : Term) : TermElabM Expr := do
      let e ← instantiateMVars (← Term.elabType t)
      Term.synthesizeSyntheticMVarsNoPostponing
      return e
    let needs (f : Field) (t : Term) (e : Expr) (what : String) (cls : Name) : TermElabM Unit := do
      if (← Meta.synthInstance? (← Meta.mkAppM cls #[e])).isNone then
        throwErrorAt t "`{k.str}`: {what} `{f.name.getId}` needs `{.ofConstName cls}` of{indentExpr e}\n\
          A structure or an enumeration of your own gets it with `deriving DecidableEq, LN.Codec`."
    for f in k.fields do
      match f.role with
      | .prop t =>
        let e ← type t
        if (← Meta.whnf e).isForall then
          throwErrorAt t "`{k.str}`: the property `{f.name.getId}` is a function. \
            A handler's type is `act T` or `edit T`"
        needs f t e "the property" ``DecidableEq
        needs f t e "the property" ``Codec
      | .handler _ _ (some t) => needs f t (← type t) "the value of" ``Codec
      | _ => pure ()

private def checkAll (kinds : Array KindDecl) : CommandElabM Unit := do
  if kinds.isEmpty then throwError "a language has one kind at least"
  let names := kinds.map (·.str)
  for k in kinds, i in [0:kinds.size] do
    for other in names.take i do
      if other == k.str then throwErrorAt k.name "`{other}` is there twice"
      if other.capitalize == k.str.capitalize then
        throwErrorAt k.name "`{k.str}` and `{other}` differ only in their first letter, so their types would clash"
    if let some { role := .kids _ (some only), .. } := k.kids? then
      for c in only, j in [0:only.size] do
        unless names.contains (toString c.getId) do throwErrorAt c "there is no kind `{c.getId}`"
        if (only.take j).any (·.getId == c.getId) then throwErrorAt c "`{c.getId}` is there twice"
        if (kinds.find? (·.str == toString c.getId)).any (·.root) then
          throwErrorAt c "`{c.getId}` may only stand at the root"
  kinds.forM checkTypes

/-! ## What it makes -/

private def capital (k : KindDecl) (suffix : String) : Name := .mkSimple (k.str.capitalize ++ suffix)

/-- `ui_schema UI as Html with Decor where …`: see the module's documentation. -/
@[command_elab uiSchema] def elabSchema : CommandElab := fun stx => do
  let `($[$doc]? ui_schema $ui as $html with $decor where $ks*) := stx | throwUnsupportedSyntax
  let kinds ← ks.mapM readKind
  checkAll kinds
  let sub (n : Name) : Ident := mkIdent (ui.getId ++ n)
  let kindT := sub `Kind
  let propsT (k : KindDecl) : CommandElabM Term :=
    if k.props.isEmpty then `(Unit) else return sub (capital k "Props")
  let slotT (k : KindDecl) : CommandElabM Term := if k.slots.isEmpty then `(Empty) else return sub (capital k "Slot")
  let dot (n : Name) : CommandElabM Term := `(.$(mkIdent n):ident)
  let byKind (f : KindDecl → CommandElabM Term) : CommandElabM (TSyntaxArray ``matchAlt) := kinds.mapM fun k => do
    `(matchAltExpr| | $(← dot k.name.getId) => $(← f k))
  let bool (b : Bool) : CommandElabM Term := if b then `(true) else `(false)
  -- the kinds, and what each has
  let ctors ← kinds.mapM fun k =>
    `(Parser.Command.ctor| | $[$k.doc:docComment]? $(mkIdentFrom k.name k.name.getId):ident)
  elabCommand <| ← `(inductive $kindT where $ctors* deriving @[expose] DecidableEq)
  for k in kinds do
    unless k.props.isEmpty do
      let fs ← k.props.mapM fun f => do
        let .prop t := f.role | throwUnsupportedSyntax
        `(Parser.Command.structExplicitBinder| ($f.name : $t))
      elabCommand <| ← `(structure $(sub (capital k "Props")) where $fs:structExplicitBinder*
        deriving @[expose] DecidableEq, LN.Codec)
    unless k.slots.isEmpty do
      let cs ← k.slots.mapM fun f => `(Parser.Command.ctor| | $f.name:ident)
      elabCommand <| ← `(inductive $(sub (capital k "Slot")) where $cs* deriving @[expose] DecidableEq)
  -- the schema
  elabCommand <| ← `(@[expose, reducible] def $(sub `Props) : $kindT → Type $(← byKind propsT):matchAlt*)
  elabCommand <| ← `(@[expose, reducible] def $(sub `Slot) : $kindT → Type $(← byKind slotT):matchAlt*)
  let payloads ← kinds.flatMapM fun k => do
    if k.slots.isEmpty then return #[← `(matchAltExpr| | $(← dot k.name.getId), _, s => nomatch s)]
    k.slots.mapM fun f => do
      let .handler _ _ t := f.role | throwUnsupportedSyntax
      let p ← `(p)
      let t ← match t with
        | some t => atProps k.props ⟨p⟩ t
        | none => `(Unit)
      `(matchAltExpr| | $(← dot k.name.getId), $p, $(← dot f.name.getId) => $t)
  elabCommand <| ← `(set_option linter.unusedVariables false in
    @[expose, reducible] def $(sub `Payload) : (k : $kindT) → $(sub `Props) k → $(sub `Slot) k → Type
      $payloads:matchAlt*)
  elabCommand <| ← `(@[expose] def $(sub `slots) : (k : $kindT) → List ($(sub `Slot) k)
    $(← byKind fun k => do let ss ← k.slots.mapM (dot ·.name.getId); `([$ss,*])):matchAlt*)
  let classes ← kinds.flatMapM fun k => do
    if k.slots.isEmpty then return #[← `(matchAltExpr| | $(← dot k.name.getId), s => nomatch s)]
    k.slots.mapM fun f => do
      let .handler edit _ _ := f.role | throwUnsupportedSyntax
      `(matchAltExpr| | $(← dot k.name.getId), $(← dot f.name.getId) => $(← if edit then `(.edit) else `(.act)))
  let all ← kinds.mapM fun k => dot k.name.getId
  let roots := kinds.filter (·.root)
  elabCommand <| ← `($[$doc:docComment]? @[expose, reducible] def $ui : LN.Schema where
    Kind := $kindT
    Decor := $decor
    Props := $(sub `Props)
    Slot := $(sub `Slot)
    Payload := $(sub `Payload)
    kinds := [$all,*]
    kindNo k := k.ctorIdx
    kinds_no := by intro k; cases k <;> rfl
    no_kinds := by decide
    kindName := (fun $(← byKind fun k => return quote k.str):matchAlt* : $kindT → String)
    slots := $(sub `slots)
    slots_complete := by intro k s; cases k <;> cases s <;> simp [$(sub `slots):ident]
    slots_nodup := by intro k; cases k <;> decide
    slotClass := (fun $classes:matchAlt* : (k : $kindT) → $(sub `Slot) k → LN.SlotClass)
    childRule := (fun $(← byKind fun k => do
      match k.kids? with
      | none => `(fun _ => false)
      | some { role := .kids _ (some only), .. } =>
        let alts ← only.mapM fun c => do `(matchAltExpr| | $(← dot c.getId) => true)
        if only.size == kinds.size then `(fun _ => true) else `(fun $alts:matchAlt* | _ => false)
      | some _ =>
        if roots.isEmpty then `(fun _ => true)
        else if roots.size == kinds.size then `(fun _ => false)
        else
          let alts ← roots.mapM fun r => do `(matchAltExpr| | $(← dot r.name.getId) => false)
          `(fun $alts:matchAlt* | _ => true)):matchAlt* : $kindT → $kindT → Bool)
    named := (fun $(← byKind (bool ·.named)):matchAlt* : $kindT → Bool)
    rows := (fun $(← byKind fun k => bool (k.kids?.any (·.role matches .kids true _))):matchAlt* : $kindT → Bool))
  let inst ← byKind fun _ => `(inferInstance)
  let payloadInst ← kinds.flatMapM fun k => do
    if k.slots.isEmpty then return #[← `(matchAltExpr| | $(← dot k.name.getId), _, s => nomatch s)]
    k.slots.mapM fun f => do
      `(matchAltExpr| | $(← dot k.name.getId), _, $(← dot f.name.getId) => inferInstance)
  let unitInst ← kinds.flatMapM fun k => do
    if k.slots.isEmpty then return #[← `(matchAltExpr| | $(← dot k.name.getId), _, s => nomatch s)]
    k.slots.mapM fun f => do
      let .handler _ _ t := f.role | throwUnsupportedSyntax
      let rhs ← match t with
        | none => `(some ⟨rfl⟩)
        | some _ => `(none)
      `(matchAltExpr| | $(← dot k.name.getId), _, $(← dot f.name.getId) => $rhs)
  -- one closed function for each choice of Booleans; past three slots, one that holds a list of them
  let freezes ← byKind fun k => do
    let slots := k.slots.map (·.name.getId)
    if slots.isEmpty then return ← `(fun _ => ⟨nofun, funext nofun⟩)
    if slots.size > 3 then
      return ← `(fun f => LN.frozen ($(sub `slots) _) (by intro s; cases s <;> simp [$(sub `slots):ident]) f)
    let hs := slots.mapIdx fun i _ => mkIdent (.mkSimple s!"h{i}")
    let mut alts := #[]
    for n in [0:2 ^ slots.size] do
      let bs ← slots.mapIdxM fun i _ => bool (n.testBit i)
      let g ← slots.mapIdxM fun i s => do `(matchAltExpr| | $(← dot s) => $(bs[i]!))
      let e ← slots.mapIdxM fun i s => do `(matchAltExpr| | $(← dot s) => $(hs[i]!).symm)
      alts := alts.push (← `(matchAltExpr| | $bs,* => ⟨fun $g:matchAlt*, funext fun $e:matchAlt*⟩))
    `(fun f => match $[$hs:ident : f $(← slots.mapM dot):term],* with $alts:matchAlt*)
  elabCommand <| ← `(instance : LN.Schema.Data $ui where
    kindEq := inferInstanceAs (DecidableEq $kindT)
    decorEq := inferInstanceAs (DecidableEq $decor)
    propsEq := (fun $inst:matchAlt* : (k : $kindT) → DecidableEq ($(sub `Props) k))
    slotEq := (fun $inst:matchAlt* : (k : $kindT) → DecidableEq ($(sub `Slot) k))
    decorCodec := .orDefault {} (inferInstanceAs (LN.Codec $decor))
    propsCodec := (fun $inst:matchAlt* : (k : $kindT) → LN.Codec ($(sub `Props) k))
    payloadCodec := (fun $payloadInst:matchAlt* :
      (k : $kindT) → (p : $(sub `Props) k) → (s : $(sub `Slot) k) → LN.Codec ($(sub `Payload) k p s))
    freeze := (fun $freezes:matchAlt* :
      (k : $kindT) → (f : $(sub `Slot) k → Bool) → { g : $(sub `Slot) k → Bool // g = f })
    isUnit := (fun $unitInst:matchAlt* :
      (k : $kindT) → (p : $(sub `Props) k) → (s : $(sub `Slot) k) → Option (LN.IsUnit ($(sub `Payload) k p s))))
  -- what an app calls. A binder may be called `msg`; nobody can then write `(msg := …)`
  let msg ← if kinds.any (·.fields.any (·.name.getId == `msg)) then `(msg) else pure ⟨mkIdent `msg⟩
  let msg : Ident := ⟨msg⟩
  elabCommand <| ← `(abbrev $html ($msg : Type) := LN.View $ui $msg)
  elabCommand <| ← `(/-- `LN.Tree.toWire` compiled for this language: strict, and with nothing of the view kept. -/
    @[expose] def $(sub `toWire) {$msg : Type} (t : $html $msg) : LN.Wire $ui := LN.Tree.toWire t)
  elabCommand <| ← `(theorem $(sub `toWire_eq) {$msg : Type} (t : $html $msg) :
    $(sub `toWire) t = LN.Tree.map (fun _ f => f.isSome) t := rfl)
  for k in kinds do
    let binder (defaults : Bool) (f : Field) : CommandElabM (TSyntax ``bracketedBinder) := do
      let t ← match f.role with
        | .prop t => pure t
        | .kids .. => `(List ($html $msg))
        | .handler _ false none => `($msg)
        | .handler _ true none => `(Option $msg)
        | .handler _ false (some t) => `($t → $msg)
        | .handler _ true (some t) => `(Option ($t → $msg))
      match f.default, defaults with
      | some d, true => `(bracketedBinder| ($f.name : $t := $d))
      | _, _ => `(bracketedBinder| ($f.name : $t))
    let props ← if k.props.isEmpty then `(()) else `(⟨$(k.props.map (·.name)),*⟩)
    let hs ← k.slots.mapM fun f => do
      let v ← match f.role with
        | .handler _ false none => `(some fun _ => $f.name)
        | .handler _ true none => `(Option.map (fun m _ => m) $f.name)
        | .handler _ false (some _) => `(some $f.name)
        | _ => `($f.name)
      `(matchAltExpr| | $(← dot f.name.getId) => $v)
    let h ← if hs.isEmpty then `(nofun) else `(fun $hs:matchAlt*)
    let kids ← match k.kids? with
      | some f => `($f.name)
      | none => `([])
    let fn := mkIdentFrom k.name (html.getId ++ k.name.getId)
    elabCommand <| ← `($[$k.doc:docComment]? @[expose] def $fn {$msg : Type} $(← k.fields.mapM (binder true))* :
      $html $msg := LN.Tree.node (σ := $ui) $(← dot k.name.getId) none {} $props $h $kids)
    let plain := k.fields.map (·.name)
    let binders ← k.fields.mapM (binder false)
    -- what `Sat` says of it
    let mut conj : Array Term := #[]
    for f in k.fields do
      match f.role with
      | .handler _ false none => conj := conj.push (← `(P $f.name))
      | .handler _ true none => conj := conj.push (← `(LN.Tree.Ok P $f.name))
      | .handler _ false (some _) => conj := conj.push (← `(∀ v, P ($f.name v)))
      | .handler _ true (some _) => conj := conj.push (← `(LN.Tree.Ok (fun f => ∀ v, P (f v)) $f.name))
      | _ => pure ()
    if let some f := k.kids? then conj := conj.push (← `(LN.Tree.SatAll P $f.name))
    let rhs ← if conj.isEmpty then `(True) else
      conj[:conj.size-1].toArray.foldrM (fun a b => `($a ∧ $b)) conj.back!
    elabCommand <| ← `(@[simp] theorem $(mkIdent (html.getId ++ .mkSimple s!"sat_{k.str}"))
      {$msg : Type} {P : $msg → Prop} $binders* : LN.Tree.Sat P ($fn $plain*) ↔ $rhs := by
        simp only [$fn:ident, LN.Tree.sat_slots, $(sub `slots):ident, List.forall_mem_cons, List.forall_mem_nil]
        simp [LN.Tree.ok_iff, LN.Tree.satAll_iff, and_assoc])
    -- and what renaming its messages does
    let args ← k.fields.mapM fun x => match x.role with
      | .prop _ => `($x.name)
      | .kids .. => `(List.map (LN.Tree.mapMsg g) $x.name)
      | .handler _ false none => `(g $x.name)
      | .handler _ true none => `(Option.map g $x.name)
      | .handler _ false (some _) => `(fun v => g ($x.name v))
      | .handler _ true (some _) => `(Option.map (fun h v => g (h v)) $x.name)
    elabCommand <| ← `(@[simp] theorem $(mkIdent (html.getId ++ .mkSimple s!"map_{k.str}"))
      {$msg msg' : Type} {g : $msg → msg'} $binders* : LN.Tree.mapMsg g ($fn $plain*) = $fn $args* := by
        simp only [$fn:ident, LN.Tree.mapMsg_node, List.map_nil]
        congr 1 <;> (funext s; cases s) <;> simp [Function.comp_def])

end LN.UiSchema
