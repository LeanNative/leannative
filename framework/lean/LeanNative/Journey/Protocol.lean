import Lean.Data.Json

/-! # Journey v2 Wire Protocol & Core Types

Typed definitions and JSON codecs for the shared 10-op Journey v2 driver protocol
(plus `end` session teardown). Addresses elements strictly by visible role, label,
and structural scope (`Target`) — there is no general accessibility-ID selector.
Dynamic list rows with colliding visible text may use an explicitly audited
`Scope.rowKey domain key`, which is forbidden on static controls and printed in
`trace.md`. -/

namespace LeanNative.Journey
open Lean

/-- Strip zero-width characters shells insert into long words for wrapping. -/
def stripZeroWidth (s : String) : String :=
  s.foldl (fun acc c =>
    if c == '\u200B' || c == '\u200C' || c == '\u200D' || c == '\uFEFF' then acc
    else acc.push c) ""

/-- Read an optional JSON object field, treating both omission and `null` as `none`. -/
def getOptField? [FromJson α] (j : Json) (key : String) : Except String (Option α) :=
  match j.getObjVal? key with
  | .error _ => .ok none
  | .ok .null => .ok none
  | .ok v => some <$> fromJson? v

/-- Encode an optional field as `(key, toJson v)` when present, or omit it. -/
def optField [ToJson α] (key : String) : Option α → List (String × Json)
  | some v => [(key, toJson v)]
  | none => []

/-- A point in screen coordinates (points on UIKit, pixels on framebuffer targets). -/
structure Point where
  x : Float := 0
  y : Float := 0
  deriving Repr, BEq, Inhabited

instance : ToString Point := ⟨fun p => s!"({p.x}, {p.y})"⟩

instance : ToJson Point where
  toJson p := Json.mkObj [("x", toJson p.x), ("y", toJson p.y)]

instance : FromJson Point where
  fromJson? j := do
    let x ← j.getObjValAs? Float "x"
    let y ← j.getObjValAs? Float "y"
    return { x, y }

/-- An element's frame on screen from the top-left corner. -/
structure Rect where
  x : Float := 0
  y : Float := 0
  width : Float := 0
  height : Float := 0
  deriving Repr, BEq, Inhabited

instance : ToString Rect := ⟨fun r => s!"\{\{{r.x}, {r.y}}, \{{r.width}, {r.height}}}"⟩

instance : ToJson Rect where
  toJson r := Json.mkObj [
    ("x", toJson r.x),
    ("y", toJson r.y),
    ("w", toJson r.width),
    ("h", toJson r.height)
  ]

instance : FromJson Rect where
  fromJson? j := do
    let x ← j.getObjValAs? Float "x"
    let y ← j.getObjValAs? Float "y"
    let w ← j.getObjValAs? Float "w"
    let h ← j.getObjValAs? Float "h"
    return { x, y, width := w, height := h }

/-- Parse `NSStringFromCGRect`'s format, `{{x, y}, {w, h}}`, into a `Rect`. -/
def Rect.parse (s : String) : Option Rect := do
  let nums := (s.split (fun c => c == '{' || c == '}' || c == ',')).toList.map
      (·.toString.trimAscii.toString)
    |>.filter (!·.isEmpty)
  let [x, y, w, h] ← nums.mapM parseFloat | none
  return { x, y, width := w, height := h }
where
  parseFloat (t : String) : Option Float :=
    match (Json.parse t).toOption with
    | some (.num n) => some n.toFloat
    | _ => none

def Rect.isEmpty (r : Rect) : Bool := r.width ≤ 0 || r.height ≤ 0

def Rect.containsPoint (r : Rect) (p : Point) : Bool :=
  p.x ≥ r.x && p.x ≤ r.x + r.width && p.y ≥ r.y && p.y ≤ r.y + r.height

def Rect.containsRect (outer inner : Rect) : Bool :=
  inner.x ≥ outer.x && inner.y ≥ outer.y &&
    inner.x + inner.width ≤ outer.x + outer.width &&
    inner.y + inner.height ≤ outer.y + outer.height

def Rect.intersects (a b : Rect) : Bool :=
  a.x < b.x + b.width && b.x < a.x + a.width &&
    a.y < b.y + b.height && b.y < a.y + a.height

/-- Semantic role of a node on either UIKit VoiceOver or a Unikernel framebuffer shell. -/
inductive Role where
  | button
  | field
  | secureField
  | textArea
  | toggle
  | picker
  | tab
  | screen
  | sheet
  | alert
  | navBar
  | tabBar
  | toolbar
  | statusBadge
  | navBack
  | dockItem
  | row
  | labeled
  | text
  | disclosure
  | stepper
  | list
  | sectionHeader
  | sectionFooter
  | group
  | link
  | progress
  | icon
  | qr
  | share
  | empty
  | keyboard
  | other
  deriving Repr, BEq, DecidableEq, Inhabited

def Role.toWire : Role → String
  | .button => "button"
  | .field => "field"
  | .secureField => "secureField"
  | .textArea => "textArea"
  | .toggle => "toggle"
  | .picker => "picker"
  | .tab => "tab"
  | .screen => "screen"
  | .sheet => "sheet"
  | .alert => "alert"
  | .navBar => "navBar"
  | .tabBar => "tabBar"
  | .toolbar => "toolbar"
  | .statusBadge => "statusBadge"
  | .navBack => "navBack"
  | .dockItem => "dockItem"
  | .row => "row"
  | .labeled => "labeled"
  | .text => "text"
  | .disclosure => "disclosure"
  | .stepper => "stepper"
  | .list => "list"
  | .sectionHeader => "sectionHeader"
  | .sectionFooter => "sectionFooter"
  | .group => "group"
  | .link => "link"
  | .progress => "progress"
  | .icon => "icon"
  | .qr => "qr"
  | .share => "share"
  | .empty => "empty"
  | .keyboard => "keyboard"
  | .other => "other"

def Role.ofWire? : String → Option Role
  | "button" => some .button
  | "field" => some .field
  | "secureField" => some .secureField
  | "textArea" => some .textArea
  | "toggle" => some .toggle
  | "picker" => some .picker
  | "tab" => some .tab
  | "screen" => some .screen
  | "sheet" => some .sheet
  | "alert" => some .alert
  | "navBar" => some .navBar
  | "tabBar" => some .tabBar
  | "toolbar" => some .toolbar
  | "statusBadge" => some .statusBadge
  | "navBack" => some .navBack
  | "dockItem" => some .dockItem
  | "row" => some .row
  | "labeled" => some .labeled
  | "text" => some .text
  | "disclosure" => some .disclosure
  | "stepper" => some .stepper
  | "list" => some .list
  | "sectionHeader" => some .sectionHeader
  | "sectionFooter" => some .sectionFooter
  | "group" => some .group
  | "link" => some .link
  | "progress" => some .progress
  | "icon" => some .icon
  | "qr" => some .qr
  | "share" => some .share
  | "empty" => some .empty
  | "keyboard" => some .keyboard
  | "other" => some .other
  | _ => none

instance : ToString Role := ⟨Role.toWire⟩
instance : ToJson Role := ⟨fun r => Json.str r.toWire⟩
instance : FromJson Role where
  fromJson? j := do
    let s ← j.getStr?
    match Role.ofWire? s with
    | some r => pure r
    | none => throw s!"unknown Role: {s}"

/-- Structural scope narrowing a visible-label `Target`. `rowKey` is restricted to
dynamic list rows whose visible text collides, and is audited in `trace.md`. -/
inductive Scope where
  | any
  | inScreen (title : String)
  | inSheet (title : String)
  | inAlert (title : String)
  | inStatusBar
  | inDock
  | inKeyboard
  | inRowContaining (anchor : String)
  | rowKey (domain key : String)
  | nth (index : Nat) (scope : Scope)
  | inside (outer inner : Scope)
  deriving Repr, BEq, Inhabited

/-- Collect every audited `(domain, key)` referenced by `Scope.rowKey` inside `s`. -/
def Scope.rowKeys : Scope → List (String × String)
  | .rowKey d k => [(d, k)]
  | .nth _ s => s.rowKeys
  | .inside o i => o.rowKeys ++ i.rowKeys
  | _ => []

def Scope.describe : Scope → String
  | .any => ""
  | .inScreen t => s!"in screen \"{t}\""
  | .inSheet t => s!"in sheet \"{t}\""
  | .inAlert t => s!"in alert \"{t}\""
  | .inStatusBar => "in status bar"
  | .inDock => "in dock"
  | .inKeyboard => "in keyboard"
  | .inRowContaining a => s!"in row containing \"{a}\""
  | .rowKey d k => s!"in rowKey {d}:{k}"
  | .nth i s =>
    let inner := s.describe
    if inner.isEmpty then s!"[{i}]" else s!"[{i}] {inner}"
  | .inside o i =>
    let os := o.describe
    let is := i.describe
    if os.isEmpty then is else if is.isEmpty then os else s!"{is} {os}"

partial def Scope.toJson : Scope → Json
  | .any => Json.mkObj [("kind", Json.str "any")]
  | .inScreen t => Json.mkObj [("kind", Json.str "inScreen"), ("title", Json.str t)]
  | .inSheet t => Json.mkObj [("kind", Json.str "inSheet"), ("title", Json.str t)]
  | .inAlert t => Json.mkObj [("kind", Json.str "inAlert"), ("title", Json.str t)]
  | .inStatusBar => Json.mkObj [("kind", Json.str "inStatusBar")]
  | .inDock => Json.mkObj [("kind", Json.str "inDock")]
  | .inKeyboard => Json.mkObj [("kind", Json.str "inKeyboard")]
  | .inRowContaining a => Json.mkObj [("kind", Json.str "inRowContaining"), ("anchor", Json.str a)]
  | .rowKey d k => Json.mkObj [("kind", Json.str "rowKey"), ("domain", Json.str d), ("key", Json.str k)]
  | .nth i s => Json.mkObj [("kind", Json.str "nth"), ("index", Lean.toJson i), ("scope", s.toJson)]
  | .inside o i => Json.mkObj [("kind", Json.str "inside"), ("outer", o.toJson), ("inner", i.toJson)]

partial def Scope.fromJson? (j : Json) : Except String Scope := do
  let kind ← j.getObjValAs? String "kind"
  match kind with
  | "any" => return .any
  | "inScreen" => return .inScreen (← j.getObjValAs? String "title")
  | "inSheet" => return .inSheet (← j.getObjValAs? String "title")
  | "inAlert" => return .inAlert (← j.getObjValAs? String "title")
  | "inStatusBar" => return .inStatusBar
  | "inDock" => return .inDock
  | "inKeyboard" => return .inKeyboard
  | "inRowContaining" => return .inRowContaining (← j.getObjValAs? String "anchor")
  | "rowKey" => return .rowKey (← j.getObjValAs? String "domain") (← j.getObjValAs? String "key")
  | "nth" =>
    let i ← j.getObjValAs? Nat "index"
    let s ← Scope.fromJson? (← j.getObjVal? "scope")
    return .nth i s
  | "inside" =>
    let o ← Scope.fromJson? (← j.getObjVal? "outer")
    let i ← Scope.fromJson? (← j.getObjVal? "inner")
    return .inside o i
  | other => throw s!"unknown Scope kind: {other}"

instance : ToJson Scope := ⟨Scope.toJson⟩
instance : FromJson Scope := ⟨Scope.fromJson?⟩

/-- Visible-label target addressed by `(role, label, scope)`.
There is intentionally no general accessibility-ID selector. -/
structure Target where
  role : Role
  label : String
  scope : Scope := .any
  deriving Repr, BEq, Inhabited

def Target.describe (t : Target) : String :=
  let lbl := if t.label.isEmpty then s!"{t.role}" else s!"{t.role} \"{t.label}\""
  let sc := t.scope.describe
  if sc.isEmpty then lbl else s!"{lbl} ({sc})"

instance : ToString Target := ⟨Target.describe⟩

instance : ToJson Target where
  toJson t := Json.mkObj [
    ("role", toJson t.role),
    ("label", Json.str t.label),
    ("scope", toJson t.scope)
  ]

instance : FromJson Target where
  fromJson? j := do
    let role ← j.getObjValAs? Role "role"
    let label ← j.getObjValAs? String "label"
    let scope := (← getOptField? (α := Scope) j "scope").getD .any
    return { role, label, scope }

namespace Target
def button (label : String) (scope : Scope := .any) : Target := { role := .button, label, scope }
def field (label : String) (scope : Scope := .any) : Target := { role := .field, label, scope }
def secureField (label : String) (scope : Scope := .any) : Target := { role := .secureField, label, scope }
def textArea (label : String) (scope : Scope := .any) : Target := { role := .textArea, label, scope }
def toggle (label : String) (scope : Scope := .any) : Target := { role := .toggle, label, scope }
def picker (label : String) (scope : Scope := .any) : Target := { role := .picker, label, scope }
def tab (label : String) (scope : Scope := .any) : Target := { role := .tab, label, scope }
def screen (title : String) (scope : Scope := .any) : Target := { role := .screen, label := title, scope }
def sheet (title : String) (scope : Scope := .any) : Target := { role := .sheet, label := title, scope }
def alert (title : String) (scope : Scope := .any) : Target := { role := .alert, label := title, scope }
def navBack (scope : Scope := .any) : Target := { role := .navBack, label := "", scope }
def dockItem (label : String) (scope : Scope := .any) : Target := { role := .dockItem, label, scope }
def row (label : String := "") (scope : Scope := .any) : Target := { role := .row, label, scope }
def labeled (label : String) (scope : Scope := .any) : Target := { role := .labeled, label, scope }
def text (label : String) (scope : Scope := .any) : Target := { role := .text, label, scope }
def disclosure (label : String) (scope : Scope := .any) : Target := { role := .disclosure, label, scope }
def stepper (label : String) (scope : Scope := .any) : Target := { role := .stepper, label, scope }
def link (label : String) (scope : Scope := .any) : Target := { role := .link, label, scope }
def progress (label : String := "") (scope : Scope := .any) : Target := { role := .progress, label, scope }
def qr (label : String := "") (scope : Scope := .any) : Target := { role := .qr, label, scope }
def share (label : String) (scope : Scope := .any) : Target := { role := .share, label, scope }
def empty (label : String := "") (scope : Scope := .any) : Target := { role := .empty, label, scope }
end Target

/-- Accessibility and geometry state flags for a `NodeView`. -/
structure NodeState where
  enabled : Bool := true
  selected : Bool := false
  expanded : Bool := false
  focused : Bool := false
  hidden : Bool := false
  obscured : Bool := false
  deriving Repr, BEq, Inhabited

instance : ToJson NodeState where
  toJson s := Json.mkObj [
    ("enabled", Json.bool s.enabled),
    ("selected", Json.bool s.selected),
    ("expanded", Json.bool s.expanded),
    ("focused", Json.bool s.focused),
    ("hidden", Json.bool s.hidden),
    ("obscured", Json.bool s.obscured)
  ]

instance : FromJson NodeState where
  fromJson? j := do
    return {
      enabled := (← getOptField? j "enabled").getD true
      selected := (← getOptField? j "selected").getD false
      expanded := (← getOptField? j "expanded").getD false
      focused := (← getOptField? j "focused").getD false
      hidden := (← getOptField? j "hidden").getD false
      obscured := (← getOptField? j "obscured").getD false
    }

/-- User actions a node advertises (including row swipe and context-menu actions). -/
inductive NodeAction where
  | tap
  | press
  | focus
  | type
  | toggle
  | select
  | dismiss
  | scroll
  | refresh
  | swipeLeading
  | swipeTrailing
  | contextMenu
  deriving Repr, BEq, DecidableEq, Inhabited

def NodeAction.toWire : NodeAction → String
  | .tap => "tap"
  | .press => "press"
  | .focus => "focus"
  | .type => "type"
  | .toggle => "toggle"
  | .select => "select"
  | .dismiss => "dismiss"
  | .scroll => "scroll"
  | .refresh => "refresh"
  | .swipeLeading => "swipeLeading"
  | .swipeTrailing => "swipeTrailing"
  | .contextMenu => "contextMenu"

def NodeAction.ofWire? : String → Option NodeAction
  | "tap" => some .tap
  | "press" => some .press
  | "focus" => some .focus
  | "type" => some .type
  | "toggle" => some .toggle
  | "select" => some .select
  | "dismiss" => some .dismiss
  | "scroll" => some .scroll
  | "refresh" => some .refresh
  | "swipeLeading" => some .swipeLeading
  | "swipeTrailing" => some .swipeTrailing
  | "contextMenu" => some .contextMenu
  | _ => none

instance : ToJson NodeAction := ⟨fun a => Json.str a.toWire⟩
instance : FromJson NodeAction where
  fromJson? j := do
    let s ← j.getStr?
    match NodeAction.ofWire? s with
    | some a => pure a
    | none => throw s!"unknown NodeAction: {s}"

/-- A single element in a driver `Snapshot`. -/
structure NodeView where
  handle : String
  parent : Option String := none
  role : Role
  label : String
  value : String := ""
  placeholder : Option String := none
  state : NodeState := {}
  frame : Rect := {}
  clipFrame : Rect := {}
  z : Int := 0
  container : Option String := none
  rowKey : Option String := none
  actions : List NodeAction := []
  deriving Repr, BEq, Inhabited

/-- Value exposed for `readValue` and `expectValue*` assertions. -/
def NodeView.displayValue (n : NodeView) : String :=
  match n.role with
  | .field | .secureField | .textArea | .labeled => n.value
  | _ => if n.value.isEmpty then n.label else n.value

instance : ToJson NodeView where
  toJson n := Json.mkObj ([
    ("handle", Json.str n.handle),
    ("parent", match n.parent with | some p => Json.str p | none => Json.null),
    ("role", toJson n.role),
    ("label", Json.str n.label),
    ("value", Json.str n.value),
    ("placeholder", match n.placeholder with | some p => Json.str p | none => Json.null),
    ("state", toJson n.state),
    ("frame", toJson n.frame),
    ("clipFrame", toJson n.clipFrame),
    ("z", toJson n.z),
    ("container", match n.container with | some c => Json.str c | none => Json.null),
    ("rowKey", match n.rowKey with | some k => Json.str k | none => Json.null),
    ("actions", toJson n.actions)
  ])

instance : FromJson NodeView where
  fromJson? j := do
    return {
      handle := ← j.getObjValAs? String "handle"
      parent := ← getOptField? j "parent"
      role := ← j.getObjValAs? Role "role"
      label := (← getOptField? j "label").getD ""
      value := (← getOptField? j "value").getD ""
      placeholder := ← getOptField? j "placeholder"
      state := (← getOptField? j "state").getD {}
      frame := (← getOptField? j "frame").getD {}
      clipFrame := (← getOptField? j "clipFrame").getD {}
      z := (← getOptField? j "z").getD 0
      container := ← getOptField? j "container"
      rowKey := ← getOptField? j "rowKey"
      actions := (← getOptField? j "actions").getD []
    }

/-- Atomic accessibility/layout snapshot returned by the driver. -/
structure Snapshot where
  frameId : Nat
  viewport : Rect
  safeArea : Rect
  nodes : List NodeView
  frameHash : String
  deriving Repr, BEq, Inhabited

instance : ToJson Snapshot where
  toJson s := Json.mkObj [
    ("frameId", toJson s.frameId),
    ("viewport", toJson s.viewport),
    ("safeArea", toJson s.safeArea),
    ("nodes", toJson s.nodes),
    ("frameHash", Json.str s.frameHash)
  ]

instance : FromJson Snapshot where
  fromJson? j := do
    return {
      frameId := ← j.getObjValAs? Nat "frameId"
      viewport := ← j.getObjValAs? Rect "viewport"
      safeArea := ← j.getObjValAs? Rect "safeArea"
      nodes := (← getOptField? j "nodes").getD []
      frameHash := (← getOptField? j "frameHash").getD ""
    }

/-- Structural visual defect reported by `auditVisual`. -/
structure VisualIssue where
  kind : String
  label : String
  detail : String
  rect : Rect := {}
  deriving Repr, BEq, Inhabited

instance : ToString VisualIssue :=
  ⟨fun i => s!"{i.kind} on \"{i.label}\" at {i.rect}: {i.detail}"⟩

instance : ToJson VisualIssue where
  toJson i := Json.mkObj [
    ("kind", Json.str i.kind),
    ("label", Json.str i.label),
    ("detail", Json.str i.detail),
    ("rect", toJson i.rect)
  ]

instance : FromJson VisualIssue where
  fromJson? j := do
    return {
      kind := ← j.getObjValAs? String "kind"
      label := (← getOptField? j "label").getD ""
      detail := (← getOptField? j "detail").getD ""
      rect := (← getOptField? j "rect").getD {}
    }

/-- Structural audit checks requested of `auditVisual`.
`minContrastX10` defaults to `25` (`2.5:1`): stock iOS 27.2 `systemBlue` on
`grayButtonConfiguration` measures `2.9:1` and `secondaryLabelColor` measures `3.3:1`,
while `2.5:1` still catches invisible `fg == bg` (`1.0:1`) and wrong-theme regressions.
Strict WCAG AA callers (e.g. Unikernel framebuffer or custom palettes) pass
`{ minContrastX10 := 45 }` explicitly. -/
structure AuditRules where
  safeTop : Float := 0
  safeBottom : Float := 0
  minContrastX10 : Nat := 25
  checkOcclusion : Bool := true
  checkClipping : Bool := true
  checkTruncation : Bool := true
  checkBlank : Bool := true
  checkContrast : Bool := true
  deriving Repr, BEq, Inhabited

instance : ToJson AuditRules where
  toJson r := Json.mkObj [
    ("safeTop", toJson r.safeTop),
    ("safeBottom", toJson r.safeBottom),
    ("minContrastX10", toJson r.minContrastX10),
    ("checkOcclusion", Json.bool r.checkOcclusion),
    ("checkClipping", Json.bool r.checkClipping),
    ("checkTruncation", Json.bool r.checkTruncation),
    ("checkBlank", Json.bool r.checkBlank),
    ("checkContrast", Json.bool r.checkContrast)
  ]

instance : FromJson AuditRules where
  fromJson? j := do
    return {
      safeTop := (← getOptField? j "safeTop").getD 0
      safeBottom := (← getOptField? j "safeBottom").getD 0
      minContrastX10 := (← getOptField? j "minContrastX10").getD 25
      checkOcclusion := (← getOptField? j "checkOcclusion").getD true
      checkClipping := (← getOptField? j "checkClipping").getD true
      checkTruncation := (← getOptField? j "checkTruncation").getD true
      checkBlank := (← getOptField? j "checkBlank").getD true
      checkContrast := (← getOptField? j "checkContrast").getD true
    }

/-- Hash/region-first pixel summary returned by `pixels`. -/
structure PixelStats where
  frameId : Nat
  width : Nat
  height : Nat
  sha256 : String
  blank : Bool
  changedPct : Float := 0
  pngPath : Option String := none
  deriving Repr, BEq, Inhabited

instance : ToJson PixelStats where
  toJson p := Json.mkObj [
    ("frameId", toJson p.frameId),
    ("width", toJson p.width),
    ("height", toJson p.height),
    ("sha256", Json.str p.sha256),
    ("blank", Json.bool p.blank),
    ("changedPct", toJson p.changedPct),
    ("pngPath", match p.pngPath with | some s => Json.str s | none => Json.null)
  ]

instance : FromJson PixelStats where
  fromJson? j := do
    return {
      frameId := ← j.getObjValAs? Nat "frameId"
      width := ← j.getObjValAs? Nat "width"
      height := ← j.getObjValAs? Nat "height"
      sha256 := ← j.getObjValAs? String "sha256"
      blank := ← j.getObjValAs? Bool "blank"
      changedPct := (← getOptField? j "changedPct").getD 0
      pngPath := ← getOptField? j "pngPath"
    }

/-- Result of executing a `frameId`-guarded `act` command. -/
structure ActResult where
  frameId : Nat
  hitPoint : Point
  beforeHash : String
  afterHash : String
  deriving Repr, BEq, Inhabited

instance : ToJson ActResult where
  toJson r := Json.mkObj [
    ("frameId", toJson r.frameId),
    ("hitPoint", toJson r.hitPoint),
    ("beforeHash", Json.str r.beforeHash),
    ("afterHash", Json.str r.afterHash)
  ]

instance : FromJson ActResult where
  fromJson? j := do
    return {
      frameId := ← j.getObjValAs? Nat "frameId"
      hitPoint := ← j.getObjValAs? Point "hitPoint"
      beforeHash := ← j.getObjValAs? String "beforeHash"
      afterHash := ← j.getObjValAs? String "afterHash"
    }

/-- Action payload carried inside the `act` wire command. -/
inductive ActKind where
  | tap (times : Nat := 1)
  | press (seconds : Float) (offset : Option Point := none)
  | drag (dx dy : Int)
  | type (text : String)
  | toggle (on : Bool)
  | choose (option : String)
  | key (key : String) (modifiers : List String)
  | scroll
  | swipeLeading
  | swipeTrailing
  | contextMenu (item : String)
  deriving Repr, BEq, Inhabited

def ActKind.name : ActKind → String
  | .tap n => if n > 1 then s!"tap×{n}" else "tap"
  | .press s _ => s!"press({s}s)"
  | .drag dx dy => s!"drag({dx},{dy})"
  | .type _ => "type"
  | .toggle on => s!"toggle({on})"
  | .choose opt => s!"choose({opt})"
  | .key k mods => if mods.isEmpty then s!"key({k})" else s!"key({"+".intercalate (mods ++ [k])})"
  | .scroll => "scroll"
  | .swipeLeading => "swipeLeading"
  | .swipeTrailing => "swipeTrailing"
  | .contextMenu item => s!"contextMenu({item})"

instance : ToJson ActKind where
  toJson
    | .tap n => Json.mkObj [("kind", Json.str "tap"), ("times", toJson n)]
    | .press secs offset => Json.mkObj [
        ("kind", Json.str "press"),
        ("seconds", toJson secs),
        ("offset", match offset with | some p => toJson p | none => Json.null)
      ]
    | .drag dx dy => Json.mkObj [("kind", Json.str "drag"), ("dx", toJson dx), ("dy", toJson dy)]
    | .type txt => Json.mkObj [("kind", Json.str "type"), ("text", Json.str txt)]
    | .toggle on => Json.mkObj [("kind", Json.str "toggle"), ("on", Json.bool on)]
    | .choose opt => Json.mkObj [("kind", Json.str "choose"), ("option", Json.str opt)]
    | .key k mods => Json.mkObj [("kind", Json.str "key"), ("key", Json.str k), ("modifiers", toJson mods)]
    | .scroll => Json.mkObj [("kind", Json.str "scroll")]
    | .swipeLeading => Json.mkObj [("kind", Json.str "swipeLeading")]
    | .swipeTrailing => Json.mkObj [("kind", Json.str "swipeTrailing")]
    | .contextMenu item => Json.mkObj [("kind", Json.str "contextMenu"), ("item", Json.str item)]

instance : FromJson ActKind where
  fromJson? j := do
    match ← j.getObjValAs? String "kind" with
    | "tap" => return .tap ((← getOptField? j "times").getD 1)
    | "press" => return .press (← j.getObjValAs? Float "seconds") (← getOptField? j "offset")
    | "drag" => return .drag (← j.getObjValAs? Int "dx") (← j.getObjValAs? Int "dy")
    | "type" => return .type (← j.getObjValAs? String "text")
    | "toggle" => return .toggle (← j.getObjValAs? Bool "on")
    | "choose" => return .choose (← j.getObjValAs? String "option")
    | "key" => return .key (← j.getObjValAs? String "key") ((← getOptField? j "modifiers").getD [])
    | "scroll" => return .scroll
    | "swipeLeading" => return .swipeLeading
    | "swipeTrailing" => return .swipeTrailing
    | "contextMenu" => return .contextMenu (← j.getObjValAs? String "item")
    | other => throw s!"unknown ActKind: {other}"

/-- Device/environment configuration options for the `configure` wire command. -/
structure ConfigureOpts where
  appearance : Option String := none
  textScale : Option Float := none
  locale : Option String := none
  deriving Repr, BEq, Inhabited

instance : ToJson ConfigureOpts where
  toJson c := Json.mkObj [
    ("appearance", match c.appearance with | some a => Json.str a | none => Json.null),
    ("textScale", match c.textScale with | some s => toJson s | none => Json.null),
    ("locale", match c.locale with | some l => Json.str l | none => Json.null)
  ]

instance : FromJson ConfigureOpts where
  fromJson? j := do
    return {
      appearance := ← getOptField? j "appearance"
      textScale := ← getOptField? j "textScale"
      locale := ← getOptField? j "locale"
    }

/-- App/device lifecycle transitions for the `lifecycle` wire command. -/
inductive LifecycleAction where
  | background
  | foreground
  | lock
  | powerBtn
  | terminate
  deriving Repr, BEq, DecidableEq, Inhabited

def LifecycleAction.toWire : LifecycleAction → String
  | .background => "background"
  | .foreground => "foreground"
  | .lock => "lock"
  | .powerBtn => "powerBtn"
  | .terminate => "terminate"

def LifecycleAction.ofWire? : String → Option LifecycleAction
  | "background" => some .background
  | "foreground" => some .foreground
  | "lock" => some .lock
  | "powerBtn" => some .powerBtn
  | "terminate" => some .terminate
  | _ => none

instance : ToString LifecycleAction := ⟨LifecycleAction.toWire⟩
instance : ToJson LifecycleAction := ⟨fun a => Json.str a.toWire⟩
instance : FromJson LifecycleAction where
  fromJson? j := do
    let s ← j.getStr?
    match LifecycleAction.ofWire? s with
    | some a => pure a
    | none => throw s!"unknown LifecycleAction: {s}"

/-- Named keys accepted by `parseKey` (any other key is a single character). -/
def keyNames : List String := ["return", "escape", "tab", "space", "delete", "up", "down", "left", "right"]

/-- Modifier prefixes accepted by `parseKey`. -/
def keyModifiers : List String := ["cmd", "shift", "alt", "ctrl"]

/-- Parse a key spec such as `"down"`, `"cmd+k"`, `"cmd+shift+n"`, or `"cmd++"`. -/
def parseKey (spec : String) : Except String (String × List String) := do
  let s := spec.toLower
  let (mods, name) :=
    if s == "+" then ([], "+")
    else if s.endsWith "++" then (((s.dropEnd 2).toString.splitOn "+"), "+")
    else match (s.splitOn "+").reverse with
      | name :: mods => (mods.reverse, name)
      | [] => ([], "")
  if let some m := mods.find? (!keyModifiers.contains ·) then
    throw s!"{(Json.str spec).compress}: {(Json.str m).compress} is not a modifier ({", ".intercalate keyModifiers})"
  unless keyNames.contains name || name.length == 1 do
    throw s!"{(Json.str spec).compress} is not a key: one character, or {", ".intercalate keyNames}, after any modifiers joined with +"
  return (name, mods)

/-- Full 10-op Journey v2 wire request (plus `end`). -/
inductive WireRequest where
  | launch (env : List (String × String))
  | snapshot (includeHidden : Bool := false)
  | act (frameId : Option Nat) (target : Option Target) (action : ActKind) (timeoutMs : Nat := 20000)
  | waitIdle (timeoutMs : Nat := 10000)
  | pixels (region : Option Rect := none) (saveTo : Option String := none) (prevHash : Option String := none)
  | auditVisual (rules : AuditRules := {})
  | configure (opts : ConfigureOpts)
  | lifecycle (action : LifecycleAction)
  | log (message : String)
  | fail (message : String)
  | endSession
  deriving Repr, BEq, Inhabited

def WireRequest.opName : WireRequest → String
  | .launch _ => "launch"
  | .snapshot _ => "snapshot"
  | .act .. => "act"
  | .waitIdle _ => "waitIdle"
  | .pixels .. => "pixels"
  | .auditVisual _ => "auditVisual"
  | .configure _ => "configure"
  | .lifecycle _ => "lifecycle"
  | .log _ => "log"
  | .fail _ => "fail"
  | .endSession => "end"

instance : ToJson WireRequest where
  toJson
    | .launch env => Json.mkObj [
        ("op", Json.str "launch"),
        ("env", Json.mkObj (env.map fun (k, v) => (k, Json.str v)))
      ]
    | .snapshot includeHidden => Json.mkObj [
        ("op", Json.str "snapshot"),
        ("includeHidden", Json.bool includeHidden)
      ]
    | .act frameId target action timeoutMs => Json.mkObj [
        ("op", Json.str "act"),
        ("frameId", match frameId with | some f => toJson f | none => Json.null),
        ("target", match target with | some t => toJson t | none => Json.null),
        ("action", toJson action),
        ("timeoutMs", toJson timeoutMs)
      ]
    | .waitIdle timeoutMs => Json.mkObj [
        ("op", Json.str "waitIdle"),
        ("timeoutMs", toJson timeoutMs)
      ]
    | .pixels region saveTo prevHash => Json.mkObj [
        ("op", Json.str "pixels"),
        ("region", match region with | some r => toJson r | none => Json.null),
        ("saveTo", match saveTo with | some s => Json.str s | none => Json.null),
        ("prevHash", match prevHash with | some h => Json.str h | none => Json.null)
      ]
    | .auditVisual rules => Json.mkObj [
        ("op", Json.str "auditVisual"),
        ("rules", toJson rules)
      ]
    | .configure opts => Json.mkObj [
        ("op", Json.str "configure"),
        ("appearance", match opts.appearance with | some a => Json.str a | none => Json.null),
        ("textScale", match opts.textScale with | some s => toJson s | none => Json.null),
        ("locale", match opts.locale with | some l => Json.str l | none => Json.null)
      ]
    | .lifecycle action => Json.mkObj [
        ("op", Json.str "lifecycle"),
        ("action", toJson action)
      ]
    | .log message => Json.mkObj [("op", Json.str "log"), ("message", Json.str message)]
    | .fail message => Json.mkObj [("op", Json.str "fail"), ("message", Json.str message)]
    | .endSession => Json.mkObj [("op", Json.str "end")]

instance : FromJson WireRequest where
  fromJson? j := do
    match ← j.getObjValAs? String "op" with
    | "launch" =>
      let envObj ← match j.getObjVal? "env" with
        | .ok (.obj kvs) => kvs.toList.mapM fun (k, v) => return (k, ← v.getStr?)
        | .ok .null | .error _ => pure []
        | .ok _ => throw "launch.env must be an object"
      return .launch envObj
    | "snapshot" =>
      return .snapshot ((← getOptField? j "includeHidden").getD false)
    | "act" =>
      let frameId ← getOptField? (α := Nat) j "frameId"
      let target ← getOptField? (α := Target) j "target"
      let action ← j.getObjValAs? ActKind "action"
      let timeoutMs := (← getOptField? j "timeoutMs").getD 20000
      return .act frameId target action timeoutMs
    | "waitIdle" =>
      return .waitIdle ((← getOptField? j "timeoutMs").getD 10000)
    | "pixels" =>
      return .pixels (← getOptField? j "region") (← getOptField? j "saveTo") (← getOptField? j "prevHash")
    | "auditVisual" =>
      return .auditVisual ((← getOptField? j "rules").getD {})
    | "configure" =>
      return .configure (← fromJson? j)
    | "lifecycle" =>
      return .lifecycle (← j.getObjValAs? LifecycleAction "action")
    | "log" =>
      return .log (← j.getObjValAs? String "message")
    | "fail" =>
      return .fail (← j.getObjValAs? String "message")
    | "end" =>
      return .endSession
    | other => throw s!"unknown wire op: {other}"

/-! ### Pure-Lean `Snapshot` scope & target resolution

Mirrors the driver's exact matching rules: strict `count == 1`, zero-width stripping,
and refusal of `Scope.rowKey` on non-row / static controls. -/

private def matchesRowKey (rk : Option String) (domain key : String) : Bool :=
  match rk with
  | none => false
  | some s =>
    let norm := s!"{domain}:{key}"
    s == norm || s == s!"rowKey:{norm}"

private def nodeByHandle (snap : Snapshot) (handle : String) : Option NodeView :=
  snap.nodes.find? (·.handle == handle)

/-- True if `node` is equal to `anc` or descends from `anc` (cycle-safe by fuel). -/
private def isInSubtree (snap : Snapshot) (anc node : NodeView) : Bool :=
  go snap.nodes.length node
where
  go : Nat → NodeView → Bool
    | 0, _ => false
    | fuel + 1, cur =>
      if cur.handle == anc.handle then true
      else match cur.parent.bind (nodeByHandle snap) with
        | some p => go fuel p
        | none => false

/-- All nodes in `snap` strictly or non-strictly inside any container satisfying `pred`. -/
private def nodesInContainers (snap : Snapshot) (pred : NodeView → Bool) : List NodeView :=
  let containers := snap.nodes.filter pred
  snap.nodes.filter fun n => containers.any fun c => isInSubtree snap c n

/-- True if `n` itself is a `.row` with matching `rowKey`, or has a `.row` ancestor with matching `rowKey`. -/
private def hasRowAncestorWithKey (snap : Snapshot) (domain key : String) (n : NodeView) : Bool :=
  go snap.nodes.length n
where
  go : Nat → NodeView → Bool
    | 0, _ => false
    | fuel + 1, cur =>
      if cur.role == .row && matchesRowKey cur.rowKey domain key then true
      else match cur.parent.bind (nodeByHandle snap) with
        | some p => go fuel p
        | none => false

private def matchesLabel (n : NodeView) (expected : String) : Bool :=
  if expected.isEmpty then true
  else
    let want := stripZeroWidth expected
    let got := stripZeroWidth n.label
    if got == want then true
    else match n.role, n.placeholder with
      | .field, some ph | .secureField, some ph | .textArea, some ph =>
        stripZeroWidth ph == want
      | _, _ => false

/-- Filter `pool` by `scope`, rejecting any `Scope.rowKey` usage on non-row/static controls. -/
private partial def filterByScope (snap : Snapshot) (pool : List NodeView) (scope : Scope) :
    Except String (List NodeView) := do
  match scope with
  | .any => return pool
  | .inScreen t =>
    let inScope := nodesInContainers snap fun n =>
      n.role == .screen && (t.isEmpty || stripZeroWidth n.label == stripZeroWidth t)
    return pool.filter fun n => inScope.any (·.handle == n.handle)
  | .inSheet t =>
    let inScope := nodesInContainers snap fun n =>
      n.role == .sheet && (t.isEmpty || stripZeroWidth n.label == stripZeroWidth t)
    return pool.filter fun n => inScope.any (·.handle == n.handle)
  | .inAlert t =>
    let inScope := nodesInContainers snap fun n =>
      n.role == .alert && (t.isEmpty || stripZeroWidth n.label == stripZeroWidth t)
    return pool.filter fun n => inScope.any (·.handle == n.handle)
  | .inStatusBar =>
    let inScope := nodesInContainers snap fun n =>
      n.role == .statusBadge || n.container == some "statusBar"
    return pool.filter fun n =>
      n.container == some "statusBar" || inScope.any (·.handle == n.handle)
  | .inDock =>
    let inScope := nodesInContainers snap fun n =>
      n.role == .dockItem || n.role == .tabBar || n.container == some "dock"
    return pool.filter fun n =>
      n.container == some "dock" || inScope.any (·.handle == n.handle)
  | .inKeyboard =>
    let inScope := nodesInContainers snap fun n =>
      n.role == .keyboard || n.container == some "keyboard"
    return pool.filter fun n =>
      n.container == some "keyboard" || inScope.any (·.handle == n.handle)
  | .inRowContaining anchor =>
    let want := stripZeroWidth anchor
    let rows := snap.nodes.filter fun r =>
      r.role == .row && snap.nodes.any fun d =>
        isInSubtree snap r d &&
          ((stripZeroWidth d.label).contains want || (stripZeroWidth d.value).contains want)
    return pool.filter fun n => rows.any fun r => isInSubtree snap r n
  | .rowKey domain key =>
    -- Refuse if any non-row static node directly carries this rowKey without a row ancestor.
    if let some bad := snap.nodes.find? (fun n =>
      matchesRowKey n.rowKey domain key && !hasRowAncestorWithKey snap domain key n) then
      throw s!"Scope.rowKey {domain}:{key} is forbidden on static control {bad.role} \"{bad.label}\""
    let matched := pool.filter (hasRowAncestorWithKey snap domain key)
    return matched
  | .nth idx inner =>
    let xs ← filterByScope snap pool inner
    match xs[idx]? with
    | some x => return [x]
    | none => return []
  | .inside outer inner =>
    let outerNodes ← filterByScope snap pool outer
    filterByScope snap outerNodes inner

/-- Find all visible nodes matching `target`, enforcing the `Scope.rowKey` static-control ban. -/
def Snapshot.findAll (snap : Snapshot) (target : Target) (includeHidden : Bool := false) :
    Except String (List NodeView) := do
  let pool := if includeHidden then snap.nodes else snap.nodes.filter (!·.state.hidden)
  let roleLabelMatches := pool.filter fun n => n.role == target.role && matchesLabel n target.label
  let inScope ← filterByScope snap pool target.scope
  let matches_ := inScope.filter fun n => roleLabelMatches.any (·.handle == n.handle)
  -- Extra static-control guard: if caller used `rowKey` targeting a non-row node that does
  -- exist by (role, label) outside any keyed row, surface a crisp refusal rather than "not found".
  let rks := target.scope.rowKeys
  if !rks.isEmpty && matches_.isEmpty then
    if let some (d, k) := rks.head? then
      if let some staticNode := roleLabelMatches.find? (fun n => !hasRowAncestorWithKey snap d k n) then
        throw s!"Scope.rowKey {d}:{k} is forbidden on static control {staticNode.role} \"{staticNode.label}\""
  return matches_

/-- Strictly resolve `target` to exactly one visible node (`count == 1`). -/
def Snapshot.resolve (snap : Snapshot) (target : Target) : Except String NodeView := do
  let found ← snap.findAll target
  match found with
  | [node] => return node
  | [] => throw s!"target not found: {target.describe}"
  | many => throw s!"ambiguous target ({many.length} matches): {target.describe}"

end LeanNative.Journey
