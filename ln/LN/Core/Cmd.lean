module
prelude

public import LN.Core.Wire
meta import Init

/-!
Commands, subscriptions, host requests, and the single monotonic `Book` that numbers every call,
`withSecret`, timer, and subscription without reusing a number.

`Cmd Msg` is a flat list of `Act Msg`. `Sub.dup?` checks a subscription list for duplicate
`(cap, req)` keys and decides `SubsValid`.
-/

public section

namespace LN

structure CapId where
  val : UInt32
  deriving @[expose] DecidableEq, Repr

/-- Groups calls and timers so one `cancel` stops them. -/
structure ScopeId where
  val : UInt32
  deriving @[expose] DecidableEq, Repr

/-- A handle to bytes only the host holds; core never inspects them. -/
structure SecretRef where
  handle : UInt32
  deriving @[expose] DecidableEq, Repr

structure SecretOpId where
  val : UInt32
  deriving @[expose] DecidableEq, Repr

structure CapError where
  code : UInt32
  deriving @[expose] DecidableEq, Repr

abbrev Result := Except CapError ByteArray

instance : DecidableEq Result := fun a b =>
  match a, b with
  | .ok x, .ok y => if h : x = y then isTrue (h ▸ rfl) else isFalse (fun e => h (Except.ok.inj e))
  | .error x, .error y => if h : x = y then isTrue (h ▸ rfl) else isFalse (fun e => h (Except.error.inj e))
  | .ok _, .error _ => isFalse nofun
  | .error _, .ok _ => isFalse nofun

@[expose] def ScopeId.app : ScopeId := ⟨0⟩

/-- One effect an app asks the host to perform. -/
inductive Act (Msg : Type) where
  | call (cap : CapId) (req : ByteArray) (k : Result → Msg) (scope : ScopeId := .app)
  | send (cap : CapId) (req : ByteArray)
  | withSecret (ref : SecretRef) (op : SecretOpId) (args : ByteArray) (k : Result → Msg) (scope : ScopeId := .app)
  | after (ms : UInt32) (m : Msg) (scope : ScopeId := .app)
  | cancel (scope : ScopeId)

/-- Commands are a flat list of actions. -/
abbrev Cmd (Msg : Type) := List (Act Msg)
@[expose] def Cmd.none {Msg : Type} : Cmd Msg := []
@[expose] def Cmd.batch {Msg : Type} (cs : List (Cmd Msg)) : Cmd Msg := cs.flatten

/-- A standing request, identified by capability and request bytes. -/
structure Sub (Msg : Type) where
  cap : CapId
  req : ByteArray
  k : ByteArray → Msg

abbrev SubKey := CapId × ByteArray

@[expose] def Sub.key {Msg : Type} (s : Sub Msg) : SubKey := (s.cap, s.req)

/-- No two subscriptions share the same `(cap, req)` key. -/
@[expose] def SubsValid {Msg : Type} (subs : List (Sub Msg)) : Prop :=
  (subs.map Sub.key).Nodup

/-- Membership test for `SubKey` using `DecidableEq` directly (keeps `LN.Core.Cmd` in pure `Init`). -/
@[expose] def memSubKey (k : SubKey) : List SubKey → Bool
  | [] => false
  | x :: xs => decide (k = x) || memSubKey k xs

private theorem memSubKey_iff {k : SubKey} : ∀ {ks : List SubKey}, memSubKey k ks = true ↔ k ∈ ks
  | [] => by simp [memSubKey]
  | x :: xs => by
    rw [memSubKey, Bool.or_eq_true, decide_eq_true_eq, memSubKey_iff, List.mem_cons]

/-- First duplicate key in a list of keys, if any. -/
@[expose] def firstDupKey : List SubKey → Option SubKey
  | [] => none
  | k :: ks => if memSubKey k ks then some k else firstDupKey ks

/-- Refuses duplicate subscriptions by returning the first duplicate `(cap, req)` key. -/
@[expose] def Sub.dup? {Msg : Type} (subs : List (Sub Msg)) : Option SubKey :=
  firstDupKey (subs.map Sub.key)

theorem firstDupKey_none : ∀ {ks : List SubKey}, firstDupKey ks = none ↔ ks.Nodup
  | [] => by simp [firstDupKey]
  | k :: ks => by
    rw [firstDupKey, List.nodup_cons]
    split
    · next h => exact iff_of_false nofun fun hn => hn.1 (memSubKey_iff.1 h)
    · next h =>
      have hnot : k ∉ ks := fun hm => h (memSubKey_iff.2 hm)
      rw [firstDupKey_none]
      exact ⟨fun hn => ⟨hnot, hn⟩, (·.2)⟩

theorem Sub.dup?_none {Msg : Type} {subs : List (Sub Msg)} : Sub.dup? subs = none ↔ SubsValid subs :=
  firstDupKey_none

instance {Msg : Type} (subs : List (Sub Msg)) : Decidable (SubsValid subs) :=
  match h : Sub.dup? subs with
  | none => isTrue (Sub.dup?_none.1 h)
  | some _ => isFalse fun hv => by rw [Sub.dup?_none.2 hv] at h; cases h

/-- What an outstanding call or timer is waiting to hear. -/
inductive Signal where
  | reply (r : Result)
  | tick
  deriving @[expose] DecidableEq

inductive Want (Msg : Type) where
  | reply (k : Result → Msg)
  | tick (m : Msg)

@[expose] def Want.on {Msg : Type} : Want Msg → Signal → Option Msg
  | .reply k, .reply r => some (k r)
  | .tick m, .tick => some m
  | _, _ => Option.none

structure Wait (Msg : Type) where
  id : Nat
  scope : ScopeId
  want : Want Msg

/-- The wait an act opens under number `id`, if it opens one. -/
@[expose] def Act.wait {Msg : Type} (id : Nat) : Act Msg → Option (Wait Msg)
  | .call _ _ k sc | .withSecret _ _ _ k sc => some ⟨id, sc, .reply k⟩
  | .after _ m sc => some ⟨id, sc, .tick m⟩
  | _ => Option.none

/-- Why a user event was refused. -/
inductive Reject where
  | stale
  | gone
  | changed
  | badEvent
  deriving @[expose] DecidableEq, Repr

/-- What core asks a host to do, apart from drawing. -/
inductive Ask where
  | call (id : Nat) (cap : CapId) (req : ByteArray)
  | send (cap : CapId) (req : ByteArray)
  | withSecret (id : Nat) (ref : SecretRef) (op : SecretOpId) (args : ByteArray)
  | timer (id : Nat) (ms : UInt32)
  | listen (id : Nat) (cap : CapId) (req : ByteArray)
  | stop (id : Nat)
  deriving @[expose] DecidableEq

/-- The host request an act emits when assigned counter `id` (for acts that open a wait). -/
@[expose] def Act.askWith {Msg : Type} (id : Nat) : Act Msg → Option Ask
  | .call cap req _ _ => some (.call id cap req)
  | .withSecret ref op args _ _ => some (.withSecret id ref op args)
  | .after ms _ _ => some (.timer id ms)
  | _ => Option.none

/-- What a step emits to the host. Refusals carry the current frame and wire so the host can redraw. -/
inductive Out (σ : Schema) where
  | ask (a : Ask)
  | present (frame : Nat) (wire : Wire σ)
  | reject (why : Reject) (frame : Nat) (wire : Wire σ)

/-- Everything outstanding. One counter numbers calls, `withSecret`, timers, and subscriptions. -/
structure Book (Msg : Type) where
  next : Nat := 0
  waits : List (Wait Msg) := []
  live : List (SubKey × Nat) := []

namespace Book
variable {Msg : Type}

/-- Allocate the next number for a call or timer. -/
@[expose] def await (b : Book Msg) (sc : ScopeId) (w : Want Msg) : Book Msg :=
  { b with next := b.next + 1, waits := ⟨b.next, sc, w⟩ :: b.waits }

@[expose] def act (b : Book Msg) (a : Act Msg) : Book Msg × List Ask :=
  match a with
  | .call cap req k sc => (b.await sc (.reply k), [.call b.next cap req])
  | .withSecret r op x k sc => (b.await sc (.reply k), [.withSecret b.next r op x])
  | .after ms m sc => (b.await sc (.tick m), [.timer b.next ms])
  | .send cap req => (b, [.send cap req])
  | .cancel sc =>
    ({ b with waits := b.waits.filter (·.scope ≠ sc) },
     (b.waits.filter (·.scope = sc)).map (.stop ·.id))

@[expose] def acts : Book Msg → Cmd Msg → Book Msg × List Ask
  | b, [] => (b, [])
  | b, a :: as => let r := b.act a; let r' := r.1.acts as; (r'.1, r.2 ++ r'.2)

/-- Keep subscriptions still wanted under their old numbers, open new ones, stop removed ones. -/
@[expose] def sync (b : Book Msg) (want : List SubKey) : Book Msg × List Ask :=
  let new := (want.filter fun k => !b.live.any (·.1 == k)).eraseDups
  ({ b with next := b.next + new.length, live := b.live.filter (want.contains ·.1) ++ new.zipIdx b.next },
   (b.live.filter (!want.contains ·.1)).map (.stop ·.2) ++ (new.zipIdx b.next).map fun e => .listen e.2 e.1.1 e.1.2)

/-- The message an outstanding call or timer makes of a signal; none if not outstanding. -/
@[expose] def hear (b : Book Msg) (id : Nat) (x : Signal) : Option Msg :=
  b.waits.find? (·.id == id) >>= (·.want.on x)

@[expose] def drop (b : Book Msg) (id : Nat) : Book Msg :=
  { b with waits := b.waits.filter (·.id ≠ id) }

end Book

end LN
