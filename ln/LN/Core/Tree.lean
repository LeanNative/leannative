module
prelude

public import LN.Core.Schema
meta import Init

/-!
One tree for every UI language. `Tree σ F` is every tree of the schema `σ` with an `F payload` in each handler's
place: a `View` has functions there, a `Wire` (what a host is given) has Booleans that say which are there.

A node is found again in a later tree by `Path`: at each level the child's id, or its place when it has none.
`Event` is what a host sends; it stays raw until it reaches its node (`Tree.fire`), whose properties say how to read
it.
-/

public section

namespace LN

/-- Match on a node with its kind first: `.node .button (props := ⟨label, _⟩) (on := h) ..`. A constructor function
of a language (`Html.button`) is no pattern, because the handlers' type depends on the kind. -/
inductive Tree (σ : Schema) (F : Type → Type) where
  | node (kind : σ.Kind) (id : Option String) (decor : σ.Decor) (props : σ.Props kind)
      (on : (s : σ.Slot kind) → F (σ.Payload kind props s)) (kids : List (Tree σ F))

/-- A handler, which may be absent: a disabled button has none. -/
abbrev Handler (msg α : Type) := Option (α → msg)

/-- The tree an app writes. -/
abbrev View (σ : Schema) (msg : Type) := Tree σ (Handler msg)

/-- The tree a host is given: which handlers are there. -/
abbrev Wire (σ : Schema) := Tree σ fun _ => Bool

/-- One level of a path: the child with this id, or the child at this place, which has no id. -/
inductive Step where
  | id (s : String)
  | at (i : Nat)
  deriving DecidableEq

abbrev Path := List Step

/-- An event as a host sends it: the frame that was on the glass when the finger went down, the way to the node on
that frame, the node's kind, the slot's place among its kind's, and the value's bytes. -/
structure Event where
  frame : Nat
  path : Path
  kind : Nat
  slot : Nat
  body : ByteArray
  deriving DecidableEq

namespace Tree

variable {σ : Schema} {F G : Type → Type} {msg msg' : Type}

@[expose] def kind : Tree σ F → σ.Kind | node k _ _ _ _ _ => k
@[expose] def id : Tree σ F → Option String | node _ i _ _ _ _ => i
@[expose] def decor : Tree σ F → σ.Decor | node _ _ d _ _ _ => d
@[expose] def props : (t : Tree σ F) → σ.Props t.kind | node _ _ _ p _ _ => p
@[expose] def on : (t : Tree σ F) → (s : σ.Slot t.kind) → F (σ.Payload t.kind t.props s) | node _ _ _ _ h _ => h
@[expose] def kids : Tree σ F → List (Tree σ F) | node _ _ _ _ _ cs => cs

/-! ## `map`: the same tree with other handlers -/

-- recursion on the tree and on its list of children: structural, so a view computes by `rfl`
mutual
@[expose] def map (f : (α : Type) → F α → G α) : Tree σ F → Tree σ G
  | node k id d p h cs => node k id d p (fun s => f _ (h s)) (mapAll f cs)
@[expose] def mapAll (f : (α : Type) → F α → G α) : List (Tree σ F) → List (Tree σ G)
  | [] => []
  | c :: cs => map f c :: mapAll f cs
end

@[simp] theorem mapAll_eq (f : (α : Type) → F α → G α) : ∀ cs : List (Tree σ F), mapAll f cs = cs.map (map f)
  | [] => rfl
  | c :: cs => by rw [mapAll, mapAll_eq f cs]; rfl

theorem map_node (f : (α : Type) → F α → G α) {k id d p h cs} :
    (node (σ := σ) k id d p h cs).map f = node k id d p (fun s => f _ (h s)) (cs.map (map f)) := by
  rw [map, mapAll_eq]

/-- `map` with a stack that does not grow with the number of siblings. -/
def mapWide (f : (α : Type) → F α → G α) : Tree σ F → Tree σ G
  | node k id d p h cs => node k id d p (fun s => f _ (h s)) (cs.map (mapWide f))

private theorem map_wide (f : (α : Type) → F α → G α) : ∀ t : Tree σ F, map f t = mapWide f t
  | node k id d p h cs => by
    rw [map_node, mapWide]; congr 1
    exact List.map_congr_left fun c _ => map_wide f c

@[csimp] theorem map_eq_wide : @map = @mapWide := by funext σ F G f t; exact map_wide f t

@[simp] theorem kind_map (f : (α : Type) → F α → G α) (t : Tree σ F) : (t.map f).kind = t.kind := by cases t; rfl
@[simp] theorem id_map (f : (α : Type) → F α → G α) (t : Tree σ F) : (t.map f).id = t.id := by cases t; rfl
@[simp] theorem decor_map (f : (α : Type) → F α → G α) (t : Tree σ F) : (t.map f).decor = t.decor := by cases t; rfl
@[simp] theorem kids_map (f : (α : Type) → F α → G α) (t : Tree σ F) : (t.map f).kids = t.kids.map (map f) := by
  cases t; simp only [map_node, kids]

theorem map_map {H : Type → Type} (f : (α : Type) → F α → G α) (g : (α : Type) → G α → H α) :
    ∀ t : Tree σ F, (t.map f).map g = t.map fun α x => g α (f α x)
  | node k id d p h cs => by
    simp only [map_node, List.map_map]; congr 1
    exact List.map_congr_left fun c _ => map_map f g c

/-- What a host is given. The compiled function computes each Boolean at once (`toWireNow`), with the functions the
schema's own data has for it (`Schema.Data.freeze`), so a `Wire` keeps none of the view's functions alive, nor what they
hold. -/
@[expose] def toWire [Schema.Data σ] (t : View σ msg) : Wire σ := t.map fun _ f => f.isSome

@[specialize σ] def toWireNow [Schema.Data σ] : View σ msg → Wire σ
  | node k id d p h cs => node k id d p (Schema.Data.freeze k fun s => (h s).isSome).1 (cs.map toWireNow)

private theorem toWire_now [Schema.Data σ] : ∀ t : View σ msg, toWire t = toWireNow t
  | node k id d p h cs => by
    rw [toWire, map_node, toWireNow, (Schema.Data.freeze k _).2]; congr 1
    exact List.map_congr_left fun c _ => toWire_now c

@[csimp] theorem toWire_eq_now : @toWire = @toWireNow := by funext σ msg _ t; exact toWire_now t

/-- The same view with its messages renamed. -/
@[expose] def mapMsg (f : msg → msg') (t : View σ msg) : View σ msg' := t.map fun _ h => h.map (f ∘ ·)

theorem mapMsg_node {f : msg → msg'} {k id d p h cs} : mapMsg f (node (σ := σ) k id d p h cs) =
    node (F := Handler msg') k id d p (fun s => (h s).map (f ∘ ·)) (cs.map (mapMsg f)) := map_node _

@[simp] theorem toWire_mapMsg [Schema.Data σ] (f : msg → msg') (t : View σ msg) : (t.mapMsg f).toWire = t.toWire := by
  simp only [toWire, mapMsg, map_map, Option.isSome_map]

/-! ## Finding a node -/

/-- The node at a path of places. -/
@[expose] def at? : Tree σ F → List Nat → Option (Tree σ F)
  | t, [] => some t
  | t, i :: p => t.kids[i]? >>= (at? · p)

/-- The child a step names. One without an id is found by its place, and only if it still has none. -/
@[expose] def child? (cs : List (Tree σ F)) : Step → Option (Tree σ F)
  | .id s => cs.find? (·.id == some s)
  | .at i => match cs[i]? with
    | some c => if c.id.isNone then some c else none
    | none => none

/-- The node at a path of ids. -/
@[expose] def find? : Tree σ F → Path → Option (Tree σ F)
  | t, [] => some t
  | t, s :: q => child? t.kids s >>= (find? · q)

/-- A path of places as a path of ids: what a host does with the wire it shows when a node of it is touched. -/
@[expose] def path? : Tree σ F → List Nat → Option Path
  | _, [] => some []
  | t, i :: p => t.kids[i]? >>= fun c => (path? c p).map (((c.id.map Step.id).getD (.at i)) :: ·)

/-- The event of a touch on the shown wire: the node by its places, the slot by its number. -/
@[expose] def touch? (w : Tree σ F) (frame : Nat) (places : List Nat) (slot : Nat) (body : ByteArray := .empty) :
    Option Event := do
  let n ← w.at? places
  return { frame, path := ← w.path? places, kind := σ.kindNo n.kind, slot, body }

theorem child?_id {cs : List (Tree σ F)} {s : String} {c : Tree σ F} (h : child? cs (.id s) = some c) :
    c ∈ cs ∧ c.id = some s := ⟨List.mem_of_find?_eq_some h, by simpa using List.find?_some h⟩

theorem mem_of_child? {cs : List (Tree σ F)} {s : Step} {c : Tree σ F} (h : child? cs s = some c) : c ∈ cs := by
  cases s with
  | id s => exact (child?_id h).1
  | «at» i =>
    simp only [child?] at h
    split at h
    · next hc => split at h <;> cases h; exact List.mem_of_getElem? hc
    · cases h

/-- Whatever a path of ids finds is somewhere in the tree. -/
theorem at?_of_find? {q : Path} : ∀ {t n : Tree σ F}, t.find? q = some n → ∃ p, t.at? p = some n := by
  induction q with
  | nil => intro t n h; exact ⟨[], h⟩
  | cons s q ih =>
    intro t n h
    simp only [find?, Option.bind_eq_bind, Option.bind_eq_some_iff] at h
    obtain ⟨c, hc, h⟩ := h
    obtain ⟨p, hp⟩ := ih h
    obtain ⟨i, hi⟩ := List.getElem?_of_mem (mem_of_child? hc)
    exact ⟨i :: p, by simp [at?, hi, hp]⟩

theorem at?_map (f : (α : Type) → F α → G α) (p : List Nat) :
    ∀ t : Tree σ F, (t.map f).at? p = (t.at? p).map (map f) := by
  induction p with
  | nil => intro t; rfl
  | cons i p ih => intro t; simp only [at?, kids_map, List.getElem?_map]; cases t.kids[i]? <;> simp [ih]

theorem child?_map (f : (α : Type) → F α → G α) (cs : List (Tree σ F)) (s : Step) :
    child? (cs.map (map f)) s = (child? cs s).map (map f) := by
  cases s with
  | id s =>
    simp only [child?, List.find?_map]
    congr 2; funext c; simp
  | «at» i =>
    simp only [child?, List.getElem?_map]
    cases cs[i]? with
    | none => rfl
    | some c => simp only [Option.map_some, id_map]; split <;> rfl

theorem find?_map (f : (α : Type) → F α → G α) (q : Path) :
    ∀ t : Tree σ F, (t.map f).find? q = (t.find? q).map (map f) := by
  induction q with
  | nil => intro t; rfl
  | cons s q ih => intro t; simp only [find?, kids_map, child?_map]; cases child? t.kids s <;> simp [ih]

/-! ## Events

What a runtime needs to take one: `target?` finds the node in a view by the ids on the event's path, `slotClass?` says
whether the slot is an act or an edit, and `dispatch` reads the value there and gives the message. `wire.touch?` is the
host's side, and `target?_touch` (`LN.Core.Check`) says that on the touched frame the two meet at the touched node.

`dispatch` alone answers "what would this event mean now", and that is not enough for an act: a row's id says it is the
same row, not that its button still does what it did when the finger went down. For that the runtime compares the
message with the touched frame's. Nothing here or there knows a second tap from a first: when the first one's view is
already on the glass, the second is an event of that view like any other, and only the app's own state (`sending :=
true`, and no handler while it is) can refuse it. -/

/-- The node an event is for: found by ids, and still of the kind that was touched. -/
@[expose] def target? (t : Tree σ F) (e : Event) : Option (Tree σ F) :=
  (t.find? e.path).filter fun n => σ.kindNo n.kind == e.kind

/-- How the runtime takes an event of this slot of the node. -/
@[expose] def slotClass? (t : Tree σ F) (slot : Nat) : Option SlotClass :=
  (σ.slots t.kind)[slot]?.map (σ.slotClass t.kind)

theorem target?_map (f : (α : Type) → F α → G α) (t : Tree σ F) (e : Event) :
    (t.map f).target? e = (t.target? e).map (map f) := by
  simp only [target?, find?_map]
  cases t.find? e.path with
  | none => rfl
  | some n => simp only [Option.map_some, Option.filter_some, kind_map]; split <;> rfl

section
variable [Schema.Data σ]

/-- The message a raw event makes at its node. -/
@[expose] def fire : View σ msg → (slot : Nat) → (body : ByteArray) → Option msg
  | node k _ _ p h _, slot, body => match Schema.read k p slot body with
    | some ⟨s, v⟩ => (h s).map (· v)
    | none => none

/-- Whether the wire's node takes the event. -/
@[expose] def takes : Wire σ → (slot : Nat) → (body : ByteArray) → Bool
  | node k _ _ p h _, slot, body => match Schema.read k p slot body with
    | some ⟨s, _⟩ => h s
    | none => false

/-- The message an event makes in this view: none when its node is gone, is another kind of node now, has no handler
in that slot, or cannot read the value. Whether the message is still what was meant is the runtime's to say. -/
@[expose] def dispatch (t : View σ msg) (e : Event) : Option msg := t.target? e >>= (·.fire e.slot e.body)

/-- Whether a host that shows this wire may send the event. -/
@[expose] def advertises (w : Wire σ) (e : Event) : Bool := match w.target? e with
  | some n => n.takes e.slot e.body
  | none => false

/-- At a node with a handler in the slot, a value written for it makes that handler's message. -/
theorem fire_write {k id d p h cs} {i : Nat} {s : σ.Slot k} (hs : (σ.slots k)[i]? = some s) (v : σ.Payload k p s)
    (hf : (Schema.Data.payloadCodec k p s).fits v) :
    fire (node (F := Handler msg) k id d p h cs) i (Schema.write k p s v) = (h s).map (· v) := by
  simp only [fire, Schema.read_write hs v hf]

theorem takes_toWire (n : View σ msg) (i : Nat) (b : ByteArray) : n.toWire.takes i b = (n.fire i b).isSome := by
  cases n with | node k id d p h cs =>
  simp only [toWire, map_node, takes, fire]
  split <;> simp_all

/-- The host is told of an event exactly when dispatching it yields a message. -/
theorem advertises_iff (t : View σ msg) (e : Event) : t.toWire.advertises e = true ↔ (t.dispatch e).isSome := by
  rw [toWire, advertises, target?_map, dispatch]
  cases t.target? e with
  | none => simp
  | some n => rw [Option.map_some]; exact Bool.eq_iff_iff.1 (takes_toWire n _ _)
end

end Tree

end LN
