module
prelude

public import LN.Core.Codec
meta import LN.Meta.UiSchema
meta import Init

/-! What a node's properties are made of. -/

public section

namespace LN

inductive TextStyle where
  /-- a heading (Title 2, bold) -/
  | title
  | body
  /-- small secondary text (Caption 1) -/
  | caption
  /-- the largest (Large Title, bold): a headline number -/
  | largeTitle
  | title3
  | headline
  | subheadline
  | callout
  /-- explanations under a control or in a section footer -/
  | footnote
  /-- the smallest secondary text (Caption 2) -/
  | caption2
  deriving @[expose] DecidableEq, Inhabited, Codec

/-- A colour by meaning (`Decor.tone`); `standard` keeps the node's own. -/
inductive Tone where
  | standard
  | secondary
  /-- the app's tint -/
  | tint
  /-- green: money in, success -/
  | positive
  /-- red: money out, failure -/
  | negative
  /-- orange: a caution -/
  | warning
  deriving @[expose] DecidableEq, Inhabited, Codec

/-- A button that is a list row's swipe action (`Decor.swipe`): the edge it is swiped in from.
`none` is an ordinary button. -/
inductive Swipe where
  | none
  /-- swiped in from the row's leading edge -/
  | leading
  /-- swiped in from the row's trailing edge -/
  | trailing
  deriving @[expose] DecidableEq, Inhabited, Codec

/-- Where a `toolbar`'s buttons go: the navigation bar's `trailing` or `leading` end, `cancel`
(leading; a `cancel`-role button there is the system Close button), `confirm` (trailing, prominent), or the
`bottom` toolbar. -/
inductive Placement where
  | trailing
  | leading
  | cancel
  | confirm
  | bottom
  deriving @[expose] DecidableEq, Inhabited, Codec

/-- How tall a sheet opens: `large` (the full sheet), or `medium` (half the screen, with a
grabber to pull it up to large). -/
inductive SheetSize where
  | large
  | medium
  deriving @[expose] DecidableEq, Inhabited, Codec

/-- How an `alert` is presented: a centred alert, or an action sheet (a confirmation dialog,
anchored to the control that asked). -/
inductive AlertStyle where
  | alert
  | actionSheet
  deriving @[expose] DecidableEq, Inhabited, Codec

/-- How a node looks beyond its kind (`Html.decor`). Every default changes nothing. -/
structure Decor where
  tone : Tone := .standard
  /-- monospaced text, wrapped at any character (addresses, txids, descriptors) -/
  mono : Bool := false
  /-- a text as a small capsule badge, in its tone -/
  badge : Bool := false
  /-- centred text (under a QR code, say) -/
  centered : Bool := false
  /-- an SF Symbols name drawn before a button's or a labeled row's label, or a text -/
  symbol : String := ""
  /-- the button opens something (a screen, a sheet): drawn as a link, and in a list its whole row is the
  button, with a disclosure chevron -/
  chevron : Bool := false
  /-- a button inside a list's row is not drawn in the row: it is the row's swipe action on that edge, with
  its label, its `symbol`, its tone's or its role's colour and its click (a mail row's Done, Snooze). In the
  tree's order, the first is nearest the edge and is what a full swipe does; a disabled button is no action.
  Outside a list's row it is the button it was. -/
  swipe : Swipe := .none
  /-- a list's row is the one chosen (the mailbox whose mail is listed, the message being read): drawn as the
  platform's selection, and read as selected. On the row's own node. A row newly chosen (told apart by its id,
  else by its place) is scrolled into view by as little as it takes, not at all when it is in view; one that stays
  chosen is left where the person scrolled it, and several chosen at once move nothing. -/
  selected : Bool := false
  /-- a button inside a list's row is an item of the row's context menu: a right click on a Mac, a long press on a
  phone. The item has the button's label, its `symbol` and its click, red when the button is `destructive` and
  greyed when it is disabled, in the tree's order. A button that is only a menu item is not drawn in its row, as
  a swipe action is not; one button may be both. Outside a list's row it is the button it was. -/
  menu : Bool := false
  /-- a key equivalent, for a keyboard: `"cmd+r"`, `"cmd+shift+n"`, `"ctrl+cmd+a"`, `"escape"`. The modifiers
  `cmd`, `shift`, `alt` and `ctrl`, joined with `+`, then one key: a character, or `return`, `escape`, `tab`,
  `space`, `delete`, `up`, `down`, `left`, `right`. A capital letter is its small one with shift: `"G"` is Shift-G
  (`"shift+g"`), and `"g"` is G alone, another key; `"cmd+K"` is cmd-shift-K. A character typed with shift is
  itself: `"#"` is what types `#` (Shift-3 on a US keyboard, another key on another layout), as `"?"` is, and
  `"shift+3"` is the 3 key with shift, whatever it types.
  Pressed, it is the node's `click`: an enabled button's, or a
  screen's pull to refresh. On an `input` or a `field`, which has no click, it puts the cursor in it. A key
  reaches what is on top: with a sheet up only the sheet's nodes, with an alert up none. A Mac lists the keys in
  its menu bar, each under its node's label. A key with neither `cmd` nor `ctrl` is text while a field is being
  typed in, and does nothing then (but see `overField`). The host has two keys of its own, which an app's same
  key replaces: `cmd+[` goes back from a screen and `escape` closes a sheet. -/
  key : String := ""
  /-- more key equivalents for the same node, each written as `key` is and each doing what `key` does: a
  letter beside a command key (`["e", "cmd+e"]` for Done), or two keys for one move (`["j", "down"]`). Each is
  a key of its own: its own command, listed in a Mac's menu bar and in the keyboard's list of shortcuts under
  the node's label, and taken while a field is being typed in only when it has `cmd` or `ctrl`, as `key` is.
  `key`, when set, comes first, then these in order; a key the node already has is not repeated. A key that
  is another node's earlier in the tree is that node's. -/
  keys : List String := []
  /-- the node's `key` reaches it even while a one-line field is being typed in: a command bar, whose field keeps
  the keyboard while `up` and `down` move the choice in the list below it and `return` runs it. Only those three
  keys, with no modifier, are taken over a field; any other key, and these three on a node that does not ask,
  stay the field's as before, so what is typed still goes into it. A multi-line input keeps its own `up`, `down`
  and `return` (lines, and a new line), and while a word is being composed (an input method's marked text) the
  keys are the composition's. Pressed over a field, `return` is the node's and not the field's `onSubmit`; the
  on-screen keyboard's return, which is no key, is still the field's. The claim is its key's: an outer
  `Html.key` replaces both, and the node's other keys (`keys`) claim nothing. -/
  overField : Bool := false
  /-- a button inside a list's row is what a click on the row does with a modifier key held: `"cmd"` (the
  command key, or control) or `"shift"`. The click is the button's own, so `update` hears the message it
  already has for it; a disabled one does nothing, and the row's plain click is not done then. Such a button
  is not drawn in its row, as a swipe action is not. What a list does with it is the app's: picking a row
  beside the others, picking a run of rows. Outside a list's row it is the
  button it was; with a finger there is no modifier, and the row's click is the plain one. -/
  pointer : String := ""
  /-- a `text` whose words can be selected: by a drag or a double click, and then the platform's own menu on
  it (a right click on a Mac, a long press on a phone): Copy, Look Up, Translate, Share. It is drawn as the
  text it was, in the same font and colour, and wraps at words (a word too long for a line breaks where it
  must). Nothing is told to the app: selecting is the person's and the system's. Inside a list's row it is
  the plain text it was (a row's click and menu are the row's), as it is on any other node. -/
  selectable : Bool := false
  /-- an `input` or a `field` takes the keyboard when it appears, as if the person had tapped it: a command
  bar's field as its sheet opens, a search field as its screen is pushed. Once for each appearance: a new tree
  that keeps the field at its place and marked leaves the keyboard where it is, so the person can move to
  another field, or put the keyboard away, and the next tree does not take it back. The field appears again
  when it comes back after its node was gone (its sheet closed and opened again), when its place in the tree
  changes (a node put before it in its column), and when a field that was not marked is marked. Mark one field
  of what is on screen; of two that appear at once, which has the keyboard is not said. On any other node it
  changes nothing. -/
  autofocus : Bool := false
  deriving @[expose] DecidableEq, Inhabited, Codec

/-- Every key equivalent of the node in the order a host takes them: `key` (when set), then `keys`, none
written twice. (A host also counts two spellings of one key as one: `cmd+shift+n` and `shift+cmd+n`, `G`
and `shift+g`.) -/
@[expose] def Decor.allKeys (d : Decor) : List String :=
  ((if d.key.isEmpty then [] else [d.key]) ++ d.keys.filter (!·.isEmpty)).eraseDups

/-- `outer`'s fields where they are set, else `inner`'s; the keys of both (`keys`), inner's first. A claim over a
field goes with its key: an outer key replaces an inner one's claim with its own. -/
@[expose] def Decor.merge (inner outer : Decor) : Decor :=
  { tone := if outer.tone == .standard then inner.tone else outer.tone
    mono := inner.mono || outer.mono
    badge := inner.badge || outer.badge
    centered := inner.centered || outer.centered
    symbol := if outer.symbol.isEmpty then inner.symbol else outer.symbol
    chevron := inner.chevron || outer.chevron
    swipe := if outer.swipe == .none then inner.swipe else outer.swipe
    selected := inner.selected || outer.selected
    menu := inner.menu || outer.menu
    key := if outer.key.isEmpty then inner.key else outer.key
    keys := (inner.keys ++ outer.keys).eraseDups
    overField := if outer.key.isEmpty then inner.overField || outer.overField else outer.overField
    pointer := if outer.pointer.isEmpty then inner.pointer else outer.pointer
    selectable := inner.selectable || outer.selectable
    autofocus := inner.autofocus || outer.autofocus }

inductive ButtonRole where
  | plain
  | primary
  | destructive
  /-- a side action beside a primary one (tinted; Liquid Glass on iOS 26) -/
  | secondary
  /-- dismisses without doing anything: an alert's Cancel, a sheet's close control in its toolbar -/
  | cancel
  deriving @[expose] DecidableEq, Inhabited, Codec

/-- What a text input is for: the renderer picks the control and keyboard. -/
inductive InputKind where
  | plain
  | secure
  | multiline
  | number
  /-- digits and a decimal separator (a fee rate) -/
  | decimal
  /-- an e-mail address, or a line of them: the keyboard has @ and a dot -/
  | email
  /-- a whole text of the person's: as tall as what is in it, scrolling with its screen, and spelled as they set it -/
  | letter
  deriving @[expose] DecidableEq, Inhabited, Codec

end LN
