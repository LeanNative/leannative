module

public import LN.Test
import LN.Root
import LN.UI
import Tests.Simple
import Tests.UILanguage

/-! The UI language at run time: what a host sends and is sent, finding a node again, the rules a view keeps, and what
the compiled code does with long lists, memory and initializers. -/

namespace Tests

open LN LN.Test

abbrev Page := Html String

instance {σ : Schema} [Schema.Data σ] : Repr (Wire σ) := ⟨fun w _ => repr w.encode.toList⟩
instance : Repr Event := ⟨fun e _ => repr e.encode.toList⟩
instance : Repr Problem := ⟨fun p _ => p.message⟩

/-! ## Every kind once, and drawn at random -/

/-- One node of each kind, each with an id. -/
def everyKind : List Page :=
  let b := (Html.button "OK" .plain (some "ok") : Page)
  [ .text "a" .title, .col [.divider], .row [.spacer], b, .field "p" "v" id (some "go"), .toggle "t" true toString
  , .divider, .spacer, .input .email "l" "p" "v" id none, .list [.identified "r" (.text "row" .body)]
  , .section "h" "f" [.identified "r" (.text "row" .body)], .labeled "l" "v"
  , .screen "s" (some "back") [.divider] (depth := 1), .toolbar [b] (placement := .confirm)
  , .tabs ["a", "b"] ["x", "y"] 1 toString [.divider], .split 1 [.identified "s" (.screen "s" none [])]
  , .sheet "s" none [.divider] (size := .medium), .alert "t" "m" [b] (style := .actionSheet)
  , .picker "p" ["a", "b"] 1 toString, .progress "p", .icon "star", .qr "text", .share "s" "path" (file := true)
  , .link "l" "https://example.com", .page "index.html", .document "d" true id, .empty "t" "i" "m" [b]
  , .disclosure "d" false toString [.divider], .stepper "s" 2 1 3 toString (detail := "2 of 3") ]
    |>.map fun h => h.identified s!"id-{(UI.kindName h.kind)}"

def genDecor : Gen Decor := do
  return { tone := ← Gen.oneOf .standard [.tint, .warning], mono := ← Gen.bool, symbol := ← Gen.string "ab" 0 3
           keys := ← Gen.list 0 2 (Gen.string "xé日" 0 3), swipe := ← Gen.oneOf .none [.leading, .trailing] }

/-- A non-root subtree that keeps the rules, less than `depth` levels deep. -/
def genSub : (depth : Nat) → Gen Page
  | 0 => return .divider
  | depth + 1 => do
    let kids ← Gen.list 0 4 (genSub depth)
    let kids := kids.mapIdx fun i h => h.identified s!"{i}"
    let word := Gen.string "a\n𝄞é" 0 6
    let tap ← if ← Gen.bool then some <$> word else pure none
    let leaf ← Gen.oneOf Html.divider (everyKind.filter (·.kids.isEmpty))
    let h ← Gen.oneOf (.col kids) [.row kids, .list kids, .section (← word) "" kids, .screen (← word) tap kids,
      .sheet "" tap kids, .empty "" (← word) "" kids, .disclosure "" true toString kids,
      .text (← word) .body, .button (← word) .primary tap, .field "" (← word) id tap, leaf,
      .stepper "" (← Gen.nat 0 70000) 0 (2 ^ 63 - 1) toString, .alert "" "" [.button "" .plain tap]]
    let h := h.identified "sub"
    if ← Gen.bool then return h.decor (← genDecor) else return h

/-- A tree that keeps the rules, less than `depth` levels deep (may have `tabs` or `split` at the root). -/
def genPage : (depth : Nat) → Gen Page
  | 0 => return .divider
  | depth + 1 => do
    let kids ← Gen.list 0 4 (genSub depth)
    let kids := kids.mapIdx fun i h => h.identified s!"{i}"
    let word := Gen.string "a\n𝄞é" 0 6
    let tap ← if ← Gen.bool then some <$> word else pure none
    let sub ← genSub (depth + 1)
    let h ← Gen.oneOf sub [
      .tabs [← word] [] 300 toString kids,
      .split 0 (kids.mapIdx fun i c => .identified s!"s{i}" (.screen "" tap [c]))]
    let h := h.identified "root"
    if ← Gen.bool then return h.decor (← genDecor) else return h

/-- Every slot of every node: the places on the way to it, and its number. -/
partial def slotsOf (t : Page) (places : List Nat := []) : List (List Nat × Nat) :=
  ((UI.slots t.kind).mapIdx fun i _ => (places.reverse, i)) ++
    ((t.kids.mapIdx fun i c => slotsOf c (i :: places)).flatten)

/-- A value for a slot, by its kind: empty, a string, one byte. -/
def bodies : List ByteArray := [.empty, Codec.alone "héllo", ⟨#[0]⟩, ⟨#[1]⟩, ⟨#[0x80, 0x00]⟩, ⟨#[0x80]⟩, ⟨#[7, 7]⟩]

def hex (b : ByteArray) : String :=
  String.join (b.toList.map fun x => String.ofList ((Nat.toDigits 16 (x.toNat + 256)).drop 1))

/-! ## The list of an app: a row leaves while a finger is on its button -/

def rows (names : List String) : Page :=
  .list (names.map fun n => .identified s!"mail-{n}" (.row [.text n .body, .button "Delete" .destructive (some n)]))

def draft (value : String) (above : Bool) : Page :=
  .col ((if above then [.text "Saved" .caption] else []) ++ [.identified "to" (.field "To" value id none)])

/-! ## Long lists on a small stack, in a process of its own -/

def wide (n : Nat) : Page := rows ((List.range n).map toString)
def deep : Nat → Page
  | 0 => .divider
  | n + 1 => .col [deep n]

/-- What `lntest wide-sample` runs, with 20,000 rows and as deep as a tree may be: each step over the whole tree. -/
public def wideSample : IO UInt32 := do
  let n := 20000
  for t in [wide n, deep (maxDepth - 1)] do
    let w := t.toWire
    let b := w.encode
    let some w' := Tree.decode (σ := UI) b | IO.eprintln "not decoded"; return 1
    unless w = w' && w.hash == w'.hash && decide t.Valid && (t.mapMsg (· ++ "!")).toWire == w do
      IO.eprintln "not the same"; return 1
    IO.println s!"{b.size}"
  let t := wide n
  unless t.allIds.length == n do IO.eprintln "ids"; return 1
  let some e := t.toWire.touch? 0 [n - 1, 1] 0 | IO.eprintln "touch"; return 1
  unless t.dispatch e == some (toString (n - 1)) do IO.eprintln "dispatch"; return 1
  return 0

/-- A copy whose recursion is as deep as the list is long. -/
def copyDeep : List Page → List Page
  | [] => []
  | c :: cs => c.decor {} :: copyDeep cs

/-- What `lntest deep-sample` runs. On the small stack it must not return, or `wide-sample` proves nothing. -/
public def deepSample : IO UInt32 := do
  IO.println s!"{(copyDeep (wide 20000).kids).length}"
  return 0

/-- `sample` in a process whose main thread has 512 KB of stack, half of what iOS gives an app's main thread. -/
def onSmallStack (sample : String) : IO IO.Process.Output := do
  -- the size of the thread that Lean runs `main` on
  IO.Process.output { cmd := (← IO.appPath).toString, args := #[sample], env := #[("LEAN_STACK_SIZE_KB", some "512")] }

/-! ## What a wire keeps alive -/

@[noinline] def bigView (big : Array Nat) : Page :=
  .col [.button "a" .plain (some s!"{big.size}") , .field "" "" (fun s => s!"{s}{big.size}") (big[0]?.map toString),
    .tabs [] [] 0 (fun i => s!"{big[i]?}") []]
/-- The same tree by the plain `map`, which computes a slot only when it is asked for. -/
@[noinline] def lazyWire (t : Page) : Wire UI := t.map fun _ f => f.isSome

/-- Whether nothing holds `big` once `bigView big` is gone and its wire is still there. -/
@[noinline] unsafe def releasedImpl (toWire : Page → Wire UI) (n : Nat) : IO Bool := do
  let big := Array.range (n + 1000)
  let wire ← IO.mkRef (toWire (bigView big))
  let alone := isExclusiveUnsafe big
  return alone && (← wire.get).kids.length == 3
@[implemented_by releasedImpl] opaque released (toWire : Page → Wire UI) (n : Nat) : IO Bool

/-! ## The cases -/

def eventOf (t : Page) (places : List Nat) (slot : Nat) (body : ByteArray := .empty) (frame : Nat := 0) :
    Except String Event := match t.toWire.touch? frame places slot body with
  | some e => .ok e
  | none => .error s!"there is no node at {places}"

def faultOf (t : Page) : String := (t.fault?.map Problem.message).getD "none"

/-- The body of a C function, by the end of its signature. -/
def bodyOf (source function : String) : Option String := do
  let after ← (source.splitOn s!"{function}(uint8_t builtin) \{")[1]?
  (after.splitOn "\n}")[0]?

public def ui : List Case := [
  -- the bytes and the hash of each kind: what a host in another language is checked with
  golden "ui.wire-format" do
    let line (h : Page) : String :=
      s!"{UI.kindName h.kind} {UI.kindNo h.kind} {hex h.toWire.encode} {h.toWire.hash}"
    return String.join (everyKind.map (line · ++ "\n")),

  test "ui.every-kind" do
    checkEq "kinds" (everyKind.map (UI.kindNo ·.kind)) (List.range 29)
    for h in everyKind do
      checkEq (UI.kindName h.kind) (faultOf h) "none"
      check (Tree.decode (σ := UI) h.toWire.encode == some h.toWire) s!"{UI.kindName h.kind} does not come back",

  prop "ui.wire-round-trip" (Tree.toWire <$> genPage 4) (count := 300) fun w => do
    checkEq "rules" (w.fault?.map Problem.message) none
    check (Tree.decode w.encode == some w) "another tree came back",

  -- a changed message is refused, or it is another tree's own encoding
  prop "ui.wire-has-one-form"
    (do return (Tree.toWire (← genPage 3), ← Gen.nat 0 (2 ^ 40), ← Gen.nat 0 255, ← Gen.nat 0 2))
    (count := 2000) fun (w, at_, x, how) => do
      let b := w.encode
      let i := at_ % b.size
      let b' := match how with
        | 0 => b.set! i x.toUInt8
        | 1 => b.extract 0 i ++ ⟨#[x.toUInt8]⟩ ++ b.extract i b.size
        | _ => b.extract 0 i ++ b.extract (i + 1) b.size
      match Tree.decode (σ := UI) b' with
      | none => .ok ()
      | some w' => do
        check (w'.encode == b') "decoded from bytes it does not encode to"
        check (decide w'.Valid) "decoded a tree that breaks a rule"
        check (b' == b || w' != w) "two encodings of one tree",

  prop "ui.event-round-trip"
    (do
      let step ← Gen.list 0 4 do
        if ← Gen.bool then return Step.id (← Gen.string "a日\n" 0 3) else return Step.at (← Gen.nat 0 300)
      return ({ frame := ← Gen.nat 0 (2 ^ 40), path := step, kind := ← Gen.nat 0 200, slot := ← Gen.nat 0 3
                body := ⟨(← Gen.list 0 5 (Nat.toUInt8 <$> Gen.nat 0 255)).toArray⟩ } : Event))
    fun e => do
      let b := e.encode
      check (Event.decode b == some e) "another event came back"
      check (Event.decode (b.push 0) == none) "a byte too many was taken"
      for i in [0:b.size] do check (Event.decode (b.extract 0 i) == none) s!"cut to {i} bytes, it was taken",

  test "ui.decode-refuses" do
    let refused (what : String) (b : List UInt8) :=
      check ((Tree.decode (σ := UI) ⟨b.toArray⟩).isNone) s!"{what} was taken"
    let divider : List UInt8 := [1, 6, 0, 0, 0]
    check ((Tree.decode (σ := UI) ⟨divider.toArray⟩).isSome) "a divider was refused"
    refused "nothing" []
    refused "another version" [2, 6, 0, 0, 0]
    refused "a kind there is not" [1, 29, 0, 0, 0]
    refused "a kind's number with a padded varint" [1, 0x86, 0, 0, 0, 0]
    refused "a count with a padded varint" [1, 6, 0, 0, 0x80, 0]
    refused "a byte too many" (divider ++ [0])
    refused "a child that is not there" [1, 1, 0, 0, 1]
    refused "2^56 children" [1, 1, 0, 0, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 1]
    refused "a child of a divider" [1, 6, 0, 0, 1, 6, 0, 0, 0]
    refused "a list's row without an id" [1, 9, 0, 0, 1, 6, 0, 0, 0]
    refused "an empty id on the root" [1, 6, 1, 0, 0, 0]
    refused "a split below a col" [1, 1, 0, 0, 1, 15, 0, 0, 0, 0]
    let over20 : ByteArray := ⟨Array.replicate 20 0x80⟩
    check ((Codec.nat.get over20 0).isNone) "a 20-byte all-0x80 varint was accepted by Codec.nat.get"
    check ((Codec.nat.get ⟨Array.replicate 20 0x81⟩ 0).isNone) "a 20-byte all-0x81 varint was accepted by Codec.nat.get"
    check ((Codec.nat.get (Codec.putNat (2 ^ 63) .empty) 0).isNone) "2^63 varint exceeded 9-byte cap"
    check (Codec.nat.get (Codec.putNat (2 ^ 63 - 1) .empty) 0 == some (2 ^ 63 - 1, 9)) "2^63 - 1 did not decode in 9 bytes"
    refused "a 20-byte all-0x80 kind varint" (1 :: over20.toList ++ [0, 0, 0])
    refused "a 20-byte all-0x80 child-count varint" ([1, 1, 0, 0] ++ over20.toList)
    check ((Event.decode ⟨#[1] ++ over20.data ++ #[0, 0, 0, 0]⟩).isNone) "an event with a 20-byte all-0x80 frame was taken"
    check ((Event.decode ⟨#[1, 0x80, 0, 0, 0, 0, 0]⟩).isNone) "an event with a padded frame was taken"
    check ((Event.decode ⟨#[1, 0, 0, 0, 0, 0]⟩).isSome) "an event was refused",

  test "ui.bytespan-readers-and-fnv" do
    let maxOk := (2 : Nat) ^ 63 - 1
    let buf := (Codec.byte.put 0x5a .empty) |> Codec.putNat 0 |> Codec.putNat 127 |> Codec.putNat 128
      |> Codec.putNat maxOk |> Codec.str.put "" |> Codec.str.put "héllo α"
    let sp0 := ByteSpan.whole buf
    let some (b0, sp1) := Codec.readByteSpan? buf sp0 | throw (IO.userError "readByteSpan? failed")
    checkEq "first byte" b0 0x5a
    let some (v0, sp2) := Codec.readVarintSpan? buf sp1 | throw (IO.userError "varint 0 failed")
    checkEq "varint 0" v0 0
    let some (v127, sp3) := Codec.readVarintSpan? buf sp2 | throw (IO.userError "varint 127 failed")
    checkEq "varint 127" v127 127
    let some (v128, sp4) := Codec.readVarintSpan? buf sp3 | throw (IO.userError "varint 128 failed")
    checkEq "varint 128" v128 128
    let some (vmax, sp5) := Codec.readVarintSpan? buf sp4 | throw (IO.userError "varint 2^63-1 failed")
    checkEq "varint 2^63-1" vmax.toNat maxOk
    let some (sEmpty, sp6) := Codec.readStringSpan? buf sp5 | throw (IO.userError "empty string span failed")
    checkEq "empty string" sEmpty ""
    let some (sUtf8, sp7) := Codec.readStringSpan? buf sp6 | throw (IO.userError "utf8 string span failed")
    checkEq "utf8 string" sUtf8 "héllo α"
    check (sp7.isEmpty) "expected exhausted ByteSpan"
    let padded : ByteArray := ⟨#[0x80, 0x00]⟩
    check ((Codec.readVarintSpan? padded (ByteSpan.whole padded)).isNone) "padded varint accepted by readVarintSpan?"
    let over63 := Codec.putNat (2 ^ 63) .empty
    check ((Codec.readVarintSpan? over63 (ByteSpan.whole over63)).isNone) "2^63 varint accepted by readVarintSpan?"
    let badUtf8 : ByteArray := ⟨#[1, 0xff]⟩
    check ((Codec.readStringSpan? badUtf8 (ByteSpan.whole badUtf8)).isNone) "invalid UTF-8 accepted by readStringSpan?"
    let sub := ByteSpan.ofOffLen buf 2 10
    checkEq "fnvSpan matches fnvFrom on interior span"
      (Tree.fnvSpan buf sub 0xcbf29ce484222325)
      (Tree.fnvFrom buf 10 2 0xcbf29ce484222325),

  test "ui.rules" do
    let row (id : String) : Page := .identified id .divider
    checkEq "a good tree" (faultOf (.list [row "a", row "b"])) "none"
    for t in ([.list [row "a", .divider], .col [row "a", .spacer, row "a"], .screen "s" none [],
        .toggle "t" true toString,
        .identified "x" (.alert "t" "m" [.divider]), .identified "x" (.split 0 [.col []])] : List Page) do
      check (faultOf t != "none") "a broken rule was not found"
      check ((Tree.decode (σ := UI) t.toWire.encode).isNone) "a tree that breaks a rule was taken",

  test "ui.root-only-split-and-tabs" do
    let tabs : Page := .tabs ["A"] ["star"] 0 toString [.divider]
    let split : Page := .split 0 [.identified "s" (.screen "S" none [])]
    checkEq "tabs at root" (faultOf tabs) "none"
    checkEq "split at root" (faultOf split) "none"
    check (Tree.decode (σ := UI) tabs.toWire.encode == some tabs.toWire) "tabs at root did not decode"
    check (Tree.decode (σ := UI) split.toWire.encode == some split.toWire) "split at root did not decode"
    for bad in ([.col [tabs], .col [split], .identified "s" (.screen "S" none [tabs]),
        .identified "s" (.screen "S" none [split]), .list [.identified "r" tabs]] : List Page) do
      check (faultOf bad != "none") s!"nested root-only kind was accepted: {faultOf bad}"
      check ((Tree.decode (σ := UI) bad.toWire.encode).isNone) "nested root-only kind decoded",

  test "ui.empty-ids-refused" do
    for bad in ([.identified "" .divider, .col [.identified "" .divider],
        .identified "" (.field "p" "v" id none), .col [.identified "" (.field "p" "v" id none)]] : List Page) do
      check (faultOf bad != "none") s!"empty id was accepted: {faultOf bad}"
      check ((Tree.decode (σ := UI) bad.toWire.encode).isNone) "empty id decoded",

  -- below the root, every ancestor of a control that needs an id needs an id too
  test "ui.unnamed-ancestor-refused" do
    let f (tag : String) : Page := .identified "value" (.field "V" "" (fun s => s!"{tag}:{s}") none)
    let unnamed : Page := .col [.col [f "first"], .col [f "second"]]
    check (faultOf unnamed != "none") "unnamed ancestor of field was accepted"
    check ((Tree.decode (σ := UI) unnamed.toWire.encode).isNone) "unnamed ancestor of field decoded"
    -- with ids on the inner columns, inserting a third column above does not misroute a keystroke
    let before : Page := .col [.identified "c1" (.col [f "first"]), .identified "c2" (.col [f "second"])]
    let after : Page := .col [.identified "c0" (.col [f "new"]), .identified "c1" (.col [f "first"]),
      .identified "c2" (.col [f "second"])]
    checkEq "before valid" (faultOf before) "none"
    checkEq "after valid" (faultOf after) "none"
    let e ← eventOf before [0, 0] 0 (Codec.alone "hi")
    check (e.path.all fun | .id _ => true | .at _ => false) "edit event path had a positional step"
    checkEq "reaches first field" (after.dispatch e) (some "first:hi"),

  golden "ui.rules-messages" do
    let row (id : String) : Page := .identified id .divider
    let broken := [Html.list [row "a", .divider], .col [.divider, .col [row "a", .spacer, row "a"]],
      .screen "s" none [], .col [.toggle "t" true toString], .identified "x" (.alert "t" "m" [.divider]), deep 256]
    return String.join (broken.map (faultOf · ++ "\n")),

  test "ui.depth-limit" do
    let last := deep (maxDepth - 1)
    checkEq "256 levels" (faultOf last) "none"
    check (Tree.decode last.toWire.encode == some last.toWire) "256 levels were refused"
    check (faultOf (deep maxDepth) != "none") "257 levels were not found"
    check ((Tree.decode (σ := UI) (deep maxDepth).toWire.encode).isNone) "257 levels were taken",

  -- `advertises_iff` and `target?_touch` in the compiled code
  prop "ui.events-find-their-node" Gen.u64 (count := 200) fun seed => do
    let t := (genPage 3).run seed
    let w := t.toWire
    for (places, slot) in slotsOf t do
      for body in bodies do
        let some e := w.touch? 7 places slot body | .error s!"no node at {places}"
        let some e' := Event.decode e.encode | .error "the event does not come back"
        checkEq "advertised" (w.advertises e') (t.dispatch e').isSome
        checkEq "at the node" (t.dispatch e') ((t.at? places).bind (·.fire slot body)),

  -- the row is gone, or has moved: its button's event is not another row's
  test "ui.a-row-keeps-its-events" do
    let e ← eventOf (rows ["7", "8"]) [0, 1] 0
    checkEq "the row is there" ((rows ["7", "8"]).dispatch e) (some "7")
    checkEq "it moved down" ((rows ["6", "7", "8"]).dispatch e) (some "7")
    checkEq "it is gone" ((rows ["8"]).dispatch e) none
    let other : Page := .list [.identified "mail-7" (.row [.text "" .body, .divider])]
    checkEq "it is another kind" (other.dispatch e) none,

  -- two keys typed before the first is answered, and a node put above the field between them
  test "ui.keys-find-their-field" do
    let e ← eventOf (draft "" false) [0] 0 (Codec.alone "h")
    let e' ← eventOf (draft "" false) [0] 0 (Codec.alone "hi")
    checkEq "first" ((draft "" false).dispatch e) (some "h")
    checkEq "second" ((draft "h" true).dispatch e') (some "hi")
    check (((draft "h" true).target? e').bind (·.slotClass? e'.slot) == some .edit) "typing is not an edit",

  test "ui.simple" do
    let m : Simple.Model := { notes := ["milk"] }
    let v := Simple.view m
    checkEq "rules" (v.fault?.map Problem.message) none
    let send (m : Simple.Model) (places : List Nat) (slot : Nat) (body : ByteArray := .empty) : IO Simple.Model := do
      let some e := (Simple.view m).toWire.touch? 0 places slot body | throw (IO.userError s!"no node at {places}")
      return ((Simple.view m).dispatch e).elim m (Simple.update · m)
    let m ← send m [0, 0, 1, 2] 0
    checkEq "+1" m.count 1
    let m ← send m [0, 2, 1, 0] 0
    checkEq "Add, with nothing typed" m.notes ["milk"]
    let m ← send m [0, 2, 0] 0 (Codec.alone " eggs ")
    let m ← send m [0, 2, 1, 0] 0
    checkEq "Add" (m.notes, m.draft) (["milk", "eggs"], "")
    let m ← send m [0, 2, 1, 2] 0
    checkEq "Clear" m.notes []
    let m ← send m [0, 1, 0] 0 (Codec.alone "Ada")
    checkEq "greeting" (Simple.greeting m) "Hello, Ada",

  golden "ui.simple-ids" do return String.join ((Simple.view { notes := ["a", "b"] }).allIds.map (· ++ "\n")),

  prop "ui.hash-follows-equality" (do return (Tree.toWire (← genPage 3), Tree.toWire (← genPage 3))) (count := 300)
    fun (a, b) => do
      checkEq "equality and bytes" (a == b) (a.encode == b.encode)
      checkEq "equality and hash" (a == b) (a.hash == b.hash)
      check (some a.hash == (Tree.decode (σ := UI) a.encode).map (·.hash)) "decoded, it has another hash",

  test "ui.a-wire-keeps-no-view" do
    check (← released UI.toWire 1) "UI.toWire keeps what a handler holds"
    check (← released Tree.toWire 1) "Tree.toWire keeps what a handler holds"
    check (!(← released lazyWire 1)) "this case would not notice a wire that keeps it",

  test "ui.long-lists-on-a-small-stack" do
    let wide ← onSmallStack "wide-sample"
    check (wide.exitCode == 0) s!"wide-sample: {wide.exitCode}\n{wide.stdout}{wide.stderr}"
    let deep ← onSmallStack "deep-sample"
    check (deep.exitCode != 0 && (deep.stderr.splitOn "tack overflow").length > 1)
      s!"deep-sample did not run out of stack: {deep.exitCode}\n{deep.stdout}{deep.stderr}",

  -- an app is linked without `ui_schema`'s own module, and with it all of Lean's elaborator
  test "ui.no-command-in-an-app" do
    let some root ← LN.findRoot | throw (IO.userError "there is no ln.lock here or in a directory above")
    for (file, name) in [("LN/UI/Types", "LN_UI_Types"), ("LN/UI", "LN_UI"), ("Tests/Simple", "Tests_Simple")] do
      let c ← IO.FS.readFile (root / ".lake" / "build" / "ir" / s!"{file}.c")
      let some body := bodyOf c s!"runtime_initialize_ln_{name}" | throw (IO.userError s!"{file}.c has no initializer")
      check ((body.splitOn "runtime_initialize_").length > 1) s!"{file}.c: its initializer runs no import's"
      check ((body.splitOn "Meta").length == 1) s!"{file}.c: an app would run the command's module"
]

end Tests
