module
prelude

public import LN.Core.Sat
public import LN.Core.Wire
public import LN.UI.Types
meta import LN.Meta.UiSchema
meta import Init

/-!
LeanNative's UI language: the kinds of node, what an app calls to make them, and decorations.

A view is an `Html Msg`: `def view (m : Model) : Html Msg := .screen "Simple" none [ … ]`.

**Ids.** `.identified "name" (.text …)` gives a node an id: what it is known by from one view to the next, and what a
test finds it by. Every child of a `list` or a `section` needs one, and so does every `screen`, `sheet` and `alert`,
every control with a value (`field`, `input`, `toggle`, `picker`, `stepper`, `disclosure`), and—below the root—every
ancestor of any such node. Empty ids (`""`) are refused, and siblings have different ids. `Tree.fault?` says where a
view breaks this. A row's id should name the thing the row shows (`s!"mail-{m.id}"`) and not its place: an event finds
its node by id, so a place would be another mail's row as soon as one arrives above it.

Because every ancestor below the root of a control that needs an id has an id too, the path of an edit event in a valid
view has only `id` steps (`Tree.path_of_edit`): inserting or moving a container above an editable control never drops or
misroutes what is being typed. For an `act` control without an id (such as a plain `button`), give it and any moving
container above it an id if a tap should survive siblings appearing above it.

**Taking a view apart.** Match on the node, with the kind first and the parts you want by name:

```
def label? : Html Msg → Option String
  | .node .button (props := ⟨label, _⟩) .. => some label
  | .node .text (props := p) .. => some p.s
  | _ => none
```

`on` is the handlers, by slot (`h .onClick`), and `kids` the children, for every kind. The functions below
(`Html.button`) are not patterns.
-/

public section

namespace LN

/-- LeanNative's UI language. -/
ui_schema UI as Html with Decor where
  | text (s : String) (style : TextStyle)
  | col (children : kids)
  | row (children : kids)
  /-- `onClick = none` renders as a disabled button. -/
  | button (label : String) (role : ButtonRole) (onClick : act?)
  /-- `onSubmit = none` means the return key does nothing. -/
  | field (placeholder value : String) (onInput : edit String) (onSubmit : act?)
  /-- The value is the toggle's new state, not a flip. -/
  | toggle (label : String) (on : Bool) (onToggle : edit Bool)
  | divider
  | spacer
  /-- A labelled text input; `onSubmit = none` means the return key does nothing. -/
  | input (kind : InputKind) (label placeholder value : String) (onInput : edit String) (onSubmit : act?)
  /-- A grouped list (a SwiftUI `Form`). Its children, sections or rows, each need an id. -/
  | list (children : rows)
  /-- A section of a grouped list, with optional header and footer text. Its children are rows: each needs an id. -/
  | section (header footer : String) (children : rows)
  /-- A label and a value on one line. -/
  | labeled (label value : String)
  /-- A navigation screen: a title, a back control when `onBack` is some, the content, and pull-to-refresh when
  `onRefresh` is some. A `toolbar` among the children goes to the navigation bar. `largeTitle`: a large title that
  collapses as the page scrolls. `depth`: the screen's place in its navigation stack (0 the root; a screen with
  `onBack` is at least 1): a deeper screen than the one shown is pushed, a shallower one pops back to it, and the
  system back button or an edge swipe pops it and sends `onBack`. -/
  | named screen (title : String) (onBack : act?) (children : kids) (onRefresh : act? := none)
      (largeTitle : Bool := true) (depth : Nat := 0)
  /-- Buttons for the navigation bar of the enclosing screen. -/
  | toolbar (children : kids) (placement : Placement := .trailing)
  /-- A tab bar: one label and icon per tab, the selected index, and the selected tab's content. Only at the root.
  `selected` and `onSelect`'s index are raw `Nat`s and are not checked against `labels`; the app must handle an index
  out of range. -/
  | root tabs (labels icons : List String) (selected : Nat) (onSelect : act Nat) (children : kids)
  /-- Columns side by side where the window is wide enough: a sidebar, then a list, then what the list's choice
  shows (two children: a sidebar and its content). Each child is a `screen`, with its own title and `toolbar`.
  Where the window is too narrow for them (a phone, a narrow Mac or iPad window) one column shows at a time,
  `shown` naming which (the child's index; not checked against `children`), and going back from it sends that screen's
  `onBack`. Only at the root, as `tabs` is. -/
  | root split (shown : Nat) (children : kids [screen])
  /-- A sheet presented over the screen; `onDismiss = none` cannot be swiped away. -/
  | named sheet (title : String) (onDismiss : act?) (children : kids) (largeTitle : Bool := false)
      (size : SheetSize := .large)
  /-- An alert; its children are its buttons (a `cancel`-role one is its Cancel, a `primary` one its preferred
  action). -/
  | named alert (title message : String) (children : kids [button]) (style : AlertStyle := .alert)
  /-- A choice among labelled options, by place. `selected` and `onSelect`'s index are raw `Nat`s and are not checked
  against `options`; the app must handle an index out of range. -/
  | picker (label : String) (options : List String) (selected : Nat) (onSelect : edit Nat)
  /-- A spinner with a caption. -/
  | progress (label : String)
  /-- A symbol (an SF Symbols name). -/
  | icon (name : String)
  /-- A QR code of the text. -/
  | qr (text : String)
  /-- A share button for the text, or for the file at path `text` when `file` (the share sheet offers Save to
  Files with the file's name). -/
  | share (label text : String) (file : Bool := false)
  /-- A link that opens the URL outside the app. -/
  | link (label url : String)
  /-- A bundled HTML page (path inside the app bundle), shown with scripts and networking off. -/
  | page (path : String)
  /-- HTML that came from someone else (a letter), as it is formatted: the document that the capability `document.put`
  gave the host under the name `doc`. Scripts are off. Nothing is loaded from anywhere but the parts given with it
  (`cid:`), and images from the web only when `remote`. It is as tall as what it holds. A tapped link opens nothing:
  its address comes as `onLink`, for the app to show and to ask about. -/
  | document (doc : String) (remote : Bool) (onLink : act String)
  /-- An empty state: title, symbol, message, and its actions as children. -/
  | empty (title icon message : String) (children : kids)
  /-- A disclosure group. -/
  | disclosure (title : String) (expanded : Bool) (onToggle : edit Bool) (children : kids)
  /-- A stepper over `lo…hi`; `detail`, when set, is shown in place of the value (e.g. "2 of 3"). `value`, `lo`, `hi`
  and `onChange`'s value are raw `Nat`s and are not checked against `lo…hi`; the app must handle a value out of
  range. -/
  | stepper (label : String) (value lo hi : Nat) (onChange : edit Nat) (detail : String := "")

namespace Html

variable {msg : Type}

/-! ## Ids -/

/-- `h` with an id (see the module's documentation). An id it has already is replaced. -/
@[expose] def identified (id : String) : Html msg → Html msg
  | .node k _ d p h cs => .node k (some id) d p h cs

@[simp] theorem sat_identified {P : msg → Prop} {i} {h : Html msg} : Tree.Sat P (h.identified i) ↔ Tree.Sat P h := by
  cases h; simp only [identified, Tree.sat_node]
@[simp] theorem map_identified {msg' : Type} {f : msg → msg'} {i} {h : Html msg} :
    Tree.mapMsg f (h.identified i) = identified i (h.mapMsg f) := by
  cases h; simp only [identified, Tree.mapMsg_node]

mutual
@[expose] def addIds : Html msg → Array String → Array String
  | .node _ (some i) _ _ _ cs, ids => addIdsOf cs (ids.push i)
  | .node _ none _ _ _ cs, ids => addIdsOf cs ids
@[expose] def addIdsOf : List (Html msg) → Array String → Array String
  | [], ids => ids
  | c :: cs, ids => addIdsOf cs (addIds c ids)
end

/-- Every id anywhere in the view, the parent's before its children's. -/
@[expose] def allIds (h : Html msg) : List String := (addIds h #[]).toList

/-! ## Decorations -/

/-- `h` drawn with `d` as well as what it has, so decorations compose: `(body s).tone .positive |>.mono`. -/
@[expose] def decor (d : Decor) : Html msg → Html msg
  | .node k i d' p h cs => .node k i (d'.merge d) p h cs

/-- `decor`, under the name it has as a node's wrapper. -/
abbrev decorated (d : Decor) (h : Html msg) : Html msg := decor d h

@[simp] theorem sat_decor {P : msg → Prop} {d} {h : Html msg} : Tree.Sat P (h.decor d) ↔ Tree.Sat P h := by
  cases h; simp only [decor, Tree.sat_node]
@[simp] theorem map_decor {msg' : Type} {f : msg → msg'} {d} {h : Html msg} :
    Tree.mapMsg f (h.decor d) = decor d (h.mapMsg f) := by
  cases h; simp only [decor, Tree.mapMsg_node]

@[simp, expose] def tone (t : Tone) (h : Html msg) : Html msg := decor { tone := t } h
@[simp, expose] def mono (h : Html msg) : Html msg := decor { mono := true } h
@[simp, expose] def badge (h : Html msg) : Html msg := decor { badge := true } h
@[simp, expose] def centered (h : Html msg) : Html msg := decor { centered := true } h
@[simp, expose] def symbol (name : String) (h : Html msg) : Html msg := decor { symbol := name } h
@[simp, expose] def navigates (h : Html msg) : Html msg := decor { chevron := true } h
/-- A button as its list row's swipe action on `edge` (`Decor.swipe`). -/
@[simp, expose] def swipe (edge : Swipe) (h : Html msg) : Html msg := decor { swipe := edge } h
/-- A list's row as the chosen one when `on` (`Decor.selected`): the list scrolls to a row newly chosen. -/
@[simp, expose] def chosen (on : Bool) (h : Html msg) : Html msg := if on then decor { selected := true } h else h
/-- A button as an item of its list row's context menu (`Decor.menu`). -/
@[simp, expose] def inMenu (h : Html msg) : Html msg := decor { menu := true } h
/-- A node with a key equivalent (`Decor.key`): `(button …).key "cmd+r"`. -/
@[simp, expose] def key (k : String) (h : Html msg) : Html msg := decor { key := k } h
/-- A node with several key equivalents, each its node's click as `key`'s is (`Decor.keys`):
`(button "Done" …).keys ["e", "cmd+e"]`. Added to the keys the node has already, `Html.key`'s among them. -/
@[simp, expose] def keys (ks : List String) (h : Html msg) : Html msg := decor { keys := ks } h
/-- A node whose key reaches it even while a one-line field is being typed in (`Decor.overField`): `"up"`, `"down"`
or `"return"` only, as a command bar's `(button "Next" .plain (some .next)).keyOverField "down"`. -/
@[simp, expose] def keyOverField (k : String) (h : Html msg) : Html msg := decor { key := k, overField := true } h
/-- A button in a list's row as the row's click with a modifier key held (`Decor.pointer`): `"cmd"` or
`"shift"`. -/
@[simp, expose] def onClickWith (modifier : String) (h : Html msg) : Html msg := decor { pointer := modifier } h
/-- A text whose words can be selected and copied (`Decor.selectable`). -/
@[simp, expose] def selectable (h : Html msg) : Html msg := decor { selectable := true } h
/-- An input or a field that takes the keyboard when it appears (`Decor.autofocus`):
`(input .plain "" "Type a command" m.query Msg.query none).autofocus`. -/
@[simp, expose] def autofocus (h : Html msg) : Html msg := decor { autofocus := true } h

end Html

end LN
