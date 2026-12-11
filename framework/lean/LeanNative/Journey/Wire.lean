import Std.Sync.Mutex
import LeanNative.Native
import LeanNative.Journey
import LeanNative.Journey.Regex

/-! # The headless journey driver: the app's own view tree, no simulator

A LeanNative app is a `Wire` tree and a proven dispatcher: what a journey taps is a node with a path, and what
it reads is a string in that tree. So the same journey programs that drive the app in a simulator through
XCTest (`LNDriver.m`) can drive the app itself, compiled into the journeys executable, with nothing rendered:
`Mode.wire`.

The journeys executable (`Journey.main … (wire := some (Wire.app myApp))`) runs the app as a child process of
itself (`<exe> --wire-app <port>`, the environment of `launch` in its environment). The child runs
`Native.runtime` with a fake shell (`Shell`) answering the capabilities the real shell would
(`LeanNativeShell/Capabilities.lean`'s protocol: a Keychain in a file, authentication that says yes and keeps a context
when asked to, an item behind the person's presence refused without one, paths under
`LEANNATIVE_WIRE_DIR`, a clipboard, no network, no Bluetooth, no iCloud account), connects to the host, and answers the driver's commands (`LNDriver.m` lists them) from the current view:

* an element is found as a person would see it: the selected tab's content, covered by the innermost sheet,
  covered by the alert on it. `id` is `Html.identified`; `tab`, `alert`, `button`, `nav`, `back` and `text` as
  the other drivers, `text` matched by `Journey.Regex`;
* its text is what XCTest reads from the view the identifier lands on (`LNIdentify`: the node's control, else its
  last label: a `labeled` row's value), or, for a container, its texts joined;
* a tap is the event a touch on the node sends (`Target.tapEvent`, and `Target.enabled` for whether it takes one
  now), sent through `Session.step` exactly as the shell sends a touch: a button's `click`, a toggle's `toggle`, a
  tab's or picker option's `select`, a stepper half's `select` of the next value, the back button's `dismiss`;
  `type` is `input`. A node that sends no event for a touch is refused, as a disabled control is: a journey never
  "taps" a label here;
* `exists`, `text` and the readiness checks poll the view (the app's answers arrive through `drain`, which the
  child runs whenever the runtime has something queued);
* `shot` writes the visible tree as `<name>.wire.json` in the screenshots directory, in place of a PNG.

What this does not test: the renderer, real touches, scrolling, hit-testing, the system keyboard, the shell's
capabilities. Those are the simulator drivers' and the shell's own tests'. What it does test is everything the
journeys assert about the app against the world outside it (a node, a file), in seconds, on any Mac, in the
same job as the other headless tests. -/

namespace LeanNative.Journey.Wire
open Lean LeanNative LeanNative.Native Std.Async

/-! ## The fake shell -/

private def hexDigits : Array Char :=
  #['0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f']

def hexOf (b : ByteArray) : String := Id.run do
  let mut out := ""
  for i in [0:b.size] do
    let x := b.get! i
    out := out.push hexDigits[(x >>> 4).toNat]!
    out := out.push hexDigits[(x &&& 15).toNat]!
  return out

def bytesOfHex? (s : String) : Option ByteArray := do
  let cs := s.toList
  if cs.length % 2 != 0 then none
  let digit (c : Char) : Option Nat :=
    if c.isDigit then some (c.toNat - '0'.toNat)
    else if 'a' ≤ c && c ≤ 'f' then some (c.toNat - 'a'.toNat + 10)
    else if 'A' ≤ c && c ≤ 'F' then some (c.toNat - 'A'.toNat + 10)
    else none
  let rec go : List Char → Option (List UInt8)
    | [] => some []
    | a :: b :: rest => do pure ((16 * (← digit a) + (← digit b)).toUInt8 :: (← go rest))
    | _ => none
  return ByteArray.mk (← go cs).toArray

/-- A Keychain item: service, key, whether it syncs. -/
structure KeychainItem where
  service : String
  key : String
  synchronizable : Bool
  deriving BEq, Repr

structure KeychainEntry where
  item : KeychainItem
  hex : String
  /-- Behind the person's presence (`keychain.add` with `access`, `keychain.protect`): read only under a kept
  authentication. -/
  userPresence : Bool := false
  deriving Repr

/-- A failure a journey asked for (`Journey.failNext`): the next `times` answers to the capability `cap` (a name,
or a family ending in a dot: `cloudkit.`) whose arguments have the fields of `when` are `answer`, in place of the
shell's own. -/
structure Fault where
  cap : String
  times : Nat
  answer : Json
  /-- an object whose fields the request's arguments must have (`"*"`: any value), or null for any request -/
  «when» : Json := Json.null
  deriving Inhabited

def Fault.matches (f : Fault) (name : String) (args : Json) : Bool :=
  f.times > 0 && (f.cap == name || (f.cap.endsWith "." && name.startsWith f.cap)) &&
    match f.«when».getObj? with
    | .ok fields => fields.toArray.all fun (k, v) => match args.getObjVal? k with
        | .ok a => v == Json.str "*" || a == v
        | .error _ => false
    | .error _ => true

/-- How a capability fails when a journey does not say how: as the system answers on a locked device (the
Keychain: `errSecInteractionNotAllowed`), for a person who cancels (authentication), with the network gone (iCloud,
HTTP), and otherwise an error naming the journey. -/
def Fault.defaultAnswer (name : String) : Json :=
  let why := Json.str "a failure the journey asked for"
  if name == "keychain.get" then
    Json.mkObj [("value", Json.null), ("hex", Json.null), ("status", toJson (-25308 : Int))]
  else if name.startsWith "keychain." then
    Json.mkObj [("ok", Json.bool false), ("status", toJson (-25308 : Int))]
  else if name == "auth" then
    Json.mkObj [("ok", Json.bool false), ("error", Json.str "Canceled by user."), ("name", Json.str "userCancel"),
                ("code", toJson (-2 : Int)), ("domain", Json.str "com.apple.LocalAuthentication")]
  else if name.startsWith "cloudkit." then
    Json.mkObj [("error", Json.str "networkUnavailable"), ("code", toJson (3 : Int)), ("detail", why)]
  else if name.startsWith "http." then
    Json.mkObj [("error", Json.str "The Internet connection appears to be offline."), ("code", toJson (-1009 : Int)),
                ("domain", Json.str "NSURLErrorDomain")]
  else Json.mkObj [("error", Json.str "injected"), ("detail", why)]

private structure ShellState where
  keychain : Array KeychainEntry := #[]
  clipboard : Option String := none
  contexts : Array String × Nat := (#[], 0)
  faults : Array Fault := #[]

private instance : Nonempty ShellState := ⟨{}⟩

/-- The fake shell's state: its files under `dir`, the Keychain kept in `dir/keychain.json` so that it survives a
relaunch as a device's does, the clipboard, and the authentications kept (`auth` with `keep`), which do not
survive one. -/
structure Shell where
  dir : System.FilePath
  private state : Std.Mutex ShellState
  /-- An app's own answers, tried first: `none` for the default. -/
  override : String → Json → IO (Option Json) := fun _ _ => pure none

namespace Shell

def keychainFile (sh : Shell) : System.FilePath := sh.dir / "keychain.json"

private def saveKeychainEntries (path : System.FilePath) (entries : Array KeychainEntry) : IO Unit := do
  -- `userPresence` only when set: a file without such an item is what it always was
  let rows := entries.map fun e => Json.mkObj ([("service", Json.str e.item.service), ("key", Json.str e.item.key),
    ("synchronizable", Json.bool e.item.synchronizable), ("hex", Json.str e.hex)] ++
    (if e.userPresence then [("userPresence", Json.bool true)] else []))
  let tmp := path.toString ++ ".tmp"
  IO.FS.writeFile tmp ((Json.arr rows).pretty ++ "\n")
  IO.FS.rename tmp path

def loadKeychain (path : System.FilePath) : IO (Array KeychainEntry) := do
  unless ← path.pathExists do return #[]
  match Json.parse (← IO.FS.readFile path) with
  | .error _ => return #[]
  | .ok j =>
    let rows := (j.getArr?).toOption.getD #[]
    return rows.filterMap fun r => do
      let service ← (r.getObjValAs? String "service").toOption
      let key ← (r.getObjValAs? String "key").toOption
      let hex ← (r.getObjValAs? String "hex").toOption
      let sync := (r.getObjValAs? Bool "synchronizable").toOption.getD false
      -- absent in a file written before there were such items: not behind it
      let userPresence := (r.getObjValAs? Bool "userPresence").toOption.getD false
      pure { item := { service, key, synchronizable := sync }, hex, userPresence }

def new (dir : System.FilePath) (override : String → Json → IO (Option Json) := fun _ _ => pure none) : IO Shell := do
  IO.FS.createDirAll dir
  let init : ShellState := { keychain := ← loadKeychain (dir / "keychain.json") }
  return { dir, state := ← Std.Mutex.new init, override }

private def str (args : Json) (k : String) : Option String := (args.getObjValAs? String k).toOption
private def flag (args : Json) (k : String) : Bool := (args.getObjValAs? Bool k).toOption.getD false

def errSecItemNotFound : Int := -25300
def errSecDuplicateItem : Int := -25299
def errSecParam : Int := -50
def errSecInteractionNotAllowed : Int := -25308

/-- A keychain request's `access`: `some false` when absent or `unlocked`, `some true` for `userPresence`, `none`
for anything else, which the shell refuses. -/
private def access (args : Json) : Option Bool :=
  match args.getObjVal? "access" with
  | .error _ | .ok .null | .ok (.str "unlocked") => some false
  | .ok (.str "userPresence") => some true
  | .ok _ => none

/-- Whether the request names a kept authentication that lives. -/
def liveContext (sh : Shell) (args : Json) : IO Bool := do
  let some id := (args.getObjValAs? String "context").toOption | return false
  sh.state.atomically (return (← get).contexts.1.contains id)

/-- Every kept authentication ends: the app went to the background. -/
def endContexts (sh : Shell) : IO Unit :=
  sh.state.atomically (modify fun s => { s with contexts := (#[], s.contexts.2) })

private def item (args : Json) : KeychainItem :=
  { service := (str args "service").getD "app", key := (str args "key").getD "", synchronizable := flag args "synchronizable" }

/-- `value` (UTF-8) or `hex`: the bytes an item is set to, as hex. -/
private def bytesArg (args : Json) : Option String :=
  match str args "hex" with
  | some h => if (bytesOfHex? h).isSome then some h else none
  | none => some (hexOf ((str args "value").getD "").toUTF8)

private def status (ok : Bool) (code : Int) : List (String × Json) :=
  [("ok", Json.bool ok), ("status", toJson (if ok then 0 else code))]

/-- The default answers, by the shell's protocol. -/
def defaultAnswer (sh : Shell) (name : String) (args : Json) : IO Json := do
  match name with
  | "auth" =>
    -- the person says yes; with `keep` above 0 the authentication is kept, under an id of its own
    let keep : Bool := match args.getObjVal? "keep" with
      | .ok (.num n) => decide (n.mantissa > 0)
      | _ => false
    unless keep do return Json.mkObj [("ok", true)]
    let id ← sh.state.atomically (modifyGet fun s =>
      let (live, n) := s.contexts
      let cid := s!"wire-context-{n + 1}"
      (cid, { s with contexts := (live.push cid, n + 1) }))
    return Json.mkObj [("ok", true), ("context", Json.str id)]
  | "auth.end" =>
    if let some id := (args.getObjValAs? String "context").toOption then
      sh.state.atomically (modify fun s => { s with contexts := (s.contexts.1.filter (· != id), s.contexts.2) })
    return Json.mkObj [("ok", true)]
  | "build" => return Json.mkObj [("debug", true)]
  | "timezone" => return Json.mkObj [("id", "UTC"), ("offset", (0 : Nat))]
  | "device" => return Json.mkObj [("idiom", "phone")]
  | "conditions" => return Json.mkObj [("power", "unknown"), ("lowPower", false), ("network", "wifi"), ("expensive", false), ("constrained", false)]
  | "appearance" => return Json.mkObj [("ok", true)]
  | "paths" =>
    let documents := sh.dir / "Documents"
    let support := sh.dir / "Library" / "Application Support"
    let tmp := sh.dir / "tmp"
    for d in [documents, support, tmp] do IO.FS.createDirAll d
    return Json.mkObj [("documents", Json.str documents.toString), ("support", Json.str support.toString), ("tmp", Json.str tmp.toString)]
  | "documents" =>
    let documents := sh.dir / "Documents"
    IO.FS.createDirAll documents
    return Json.mkObj [("path", Json.str documents.toString)]
  | "exclude-from-backup" => return Json.mkObj [("ok", true)]
  | "open" => return Json.mkObj [("ok", true)]
  | "webauth" =>
    -- no browser: the sign-in is cancelled, as the shell says when the person closes the sheet
    return Json.mkObj [("ok", false), ("error", Json.str "The operation couldn’t be completed."), ("name", Json.str "canceledLogin"),
                       ("code", toJson (1 : Int)), ("domain", Json.str "com.apple.AuthenticationServices.WebAuthenticationSession")]
  | "clipboard.set" =>
    sh.state.atomically (modify fun s => { s with clipboard := str args "text" })
    return Json.mkObj [("ok", true)]
  | "clipboard.get" =>
    let text ← sh.state.atomically (return (← get).clipboard)
    return Json.mkObj [("text", match text with | some t => Json.str t | none => Json.null)]
  | "keychain.get" =>
    let i := item args
    let (entry?, authed) ← sh.state.atomically (do
      let st ← get
      let cid := (args.getObjValAs? String "context").toOption
      let authed := match cid with | some id => st.contexts.1.contains id | none => false
      return (st.keychain.find? (·.item == i), authed))
    match entry? with
    | some e =>
      -- behind the person's presence: only under a kept authentication that lives; nobody is asked here
      if e.userPresence && !authed then
        return Json.mkObj [(if flag args "hex" then "hex" else "value", Json.null), ("status", toJson errSecInteractionNotAllowed)]
      if flag args "hex" then return Json.mkObj [("hex", Json.str e.hex), ("status", toJson (0 : Int))]
      match String.fromUTF8? ((bytesOfHex? e.hex).getD .empty) with
      | some text => return Json.mkObj [("value", Json.str text), ("status", toJson (0 : Int))]
      | none => return Json.mkObj [("value", Json.null), ("status", toJson (0 : Int))]
    | none =>
      return Json.mkObj [(if flag args "hex" then "hex" else "value", Json.null), ("status", toJson errSecItemNotFound)]
  | "keychain.add" =>
    let i := item args
    let some hex := bytesArg args | return Json.mkObj (status false errSecParam ++ [("exists", Json.bool false)])
    -- an access control is one device's; a passcode is taken to be set here, so it is never the plain class instead
    let some userPresence := access args | return Json.mkObj (status false errSecParam ++ [("exists", Json.bool false)])
    if userPresence && i.synchronizable then return Json.mkObj (status false errSecParam ++ [("exists", Json.bool false)])
    sh.state.atomically do
      let st ← get
      if st.keychain.any (·.item == i) then return Json.mkObj (status false errSecDuplicateItem ++ [("exists", Json.bool true)])
      let next := st.keychain.push { item := i, hex, userPresence }
      set { st with keychain := next }
      saveKeychainEntries sh.keychainFile next
      return Json.mkObj (status true 0 ++ [("exists", Json.bool false)] ++ (if userPresence then [("access", Json.str "userPresence")] else []))
  | "keychain.set" =>
    let i := item args
    let some hex := bytesArg args | return Json.mkObj (status false errSecParam)
    -- `set` neither makes nor rewrites an item behind the person's presence
    unless access args == some false do return Json.mkObj (status false errSecParam)
    sh.state.atomically do
      let st ← get
      if st.keychain.any (fun e => e.item == i && e.userPresence) then
        return Json.mkObj (status false errSecInteractionNotAllowed)
      let next := (st.keychain.filter (·.item != i)).push { item := i, hex }
      set { st with keychain := next }
      saveKeychainEntries sh.keychainFile next
      return Json.mkObj (status true 0)
  | "keychain.delete" =>
    let i := item args
    sh.state.atomically do
      let st ← get
      let next := st.keychain.filter (·.item != i)
      set { st with keychain := next }
      saveKeychainEntries sh.keychainFile next
    return Json.mkObj (status true 0)
  | "keychain.clear" =>
    let some service := str args "service" | return Json.mkObj (status false errSecParam)
    let sync := flag args "synchronizable"
    sh.state.atomically do
      let st ← get
      let next := st.keychain.filter fun e => !(e.item.service == service && e.item.synchronizable == sync)
      set { st with keychain := next }
      saveKeychainEntries sh.keychainFile next
    return Json.mkObj (status true 0)
  | "keychain.protect" =>
    let i := item args
    let unchanged := [("changed", Json.bool false)]
    -- the person's presence is the only access there is to give, and an item that syncs cannot have it
    if ((args.getObjVal? "access").isOk && access args != some true) || i.synchronizable then
      return Json.mkObj (status false errSecParam ++ unchanged)
    sh.state.atomically do
      let st ← get
      match st.keychain.find? (·.item == i) with
      | none => return Json.mkObj (status false errSecItemNotFound ++ unchanged)
      | some e =>
        if e.userPresence then return Json.mkObj (status true 0 ++ unchanged ++ [("access", Json.str "userPresence")])
        -- in place: the entry keeps its place and its value
        let next := st.keychain.map fun e => if e.item == i then { e with userPresence := true } else e
        set { st with keychain := next }
        saveKeychainEntries sh.keychainFile next
        return Json.mkObj (status true 0 ++ [("changed", Json.bool true), ("access", Json.str "userPresence")])
  | "keychain.attributes" =>
    -- never the value, so nobody is asked
    let entry? ← sh.state.atomically (return (← get).keychain.find? (·.item == item args))
    match entry? with
    | none =>
      return Json.mkObj [("status", toJson errSecItemNotFound), ("accessible", Json.null), ("userPresence", false), ("synchronizable", false)]
    | some e =>
      return Json.mkObj [("status", toJson (0 : Int)), ("accessible", Json.str (if e.item.synchronizable then "whenUnlocked" else "whenUnlockedThisDeviceOnly")),
                         ("userPresence", Json.bool e.userPresence), ("synchronizable", Json.bool e.item.synchronizable)]
  | "http.get" | "http.request" =>
    -- no network: the system's offline error, as the shell would relay it
    return Json.mkObj [("error", Json.str "The Internet connection appears to be offline."), ("code", toJson (-1009 : Int)),
                       ("domain", Json.str "NSURLErrorDomain")]
  | "ble.state" => return Json.mkObj [("state", Json.str "unsupported")]
  | "ble.scan" | "ble.connect" | "ble.subscribe" | "ble.write" | "ble.close" =>
    return Json.mkObj [("ok", false), ("error", Json.str "unsupported")]
  | "ble.read" => return Json.mkObj [("error", Json.str "disconnected")]
  | "bgtask.schedule" | "bgtask.complete" => return Json.mkObj [("ok", true)]
  | "bgtask.refreshStatus" => return Json.mkObj [("status", Json.str "available")]
  | "cloudkit.account" => return Json.mkObj [("status", Json.str "noAccount"), ("user", Json.null)]
  -- no Apple to give a token, and nobody to ask whether notices may be shown
  | "push.permission" => return Json.mkObj [("status", Json.str "notDetermined")]
  | "push.ask" => return Json.mkObj [("granted", false)]
  | "push.unregister" => return Json.mkObj [("ok", true)]
  | "push.complete" => return Json.mkObj [("ok", false), ("error", Json.str "notPending")]
  | "push.register" =>
    return Json.mkObj [("error", Json.str "missingEntitlement"), ("detail", Json.str "the headless driver has no push entitlement")]
  | n =>
    if n.startsWith "cloudkit." then
      return Json.mkObj [("error", Json.str "notAuthenticated"), ("code", toJson (9 : Int)), ("detail", Json.str "the headless driver has no iCloud account")]
    return Json.mkObj [("error", Json.str "unsupported")]

def answer (sh : Shell) (name : String) (args : Json) : IO Json := do
  let injected ← sh.state.atomically (modifyGet fun s =>
    match s.faults.findIdx? (·.matches name args) with
    | some i => (some s.faults[i]!.answer, { s with faults := s.faults.modify i fun f => { f with times := f.times - 1 } })
    | none => (none, s))
  if let some j := injected then return j
  match ← sh.override name args with
  | some j => return j
  | none => sh.defaultAnswer name args

def addFault (sh : Shell) (f : Fault) : IO Unit :=
  sh.state.atomically (modify fun s => { s with faults := s.faults.push f })

end Shell

/-! ## Elements in the tree -/

/-- A node as the journey can name it: its identifier, the node without its `identified`/`decorated` wrappers,
and its path in the tree (the wrappers share it: `Wire.at?`). -/
structure Elem where
  id : Option String
  node : Wire
  path : List Nat
  deriving Inhabited

partial def unwrap : Wire → Option String × Wire
  | .identified i w => let (_, inner) := unwrap w; (some i, inner)
  | .decorated _ w => unwrap w
  | w => (none, w)

def Elem.at (w : Wire) (path : List Nat) : Elem :=
  let (id, node) := unwrap w
  { id, node, path }

def isOverlay : Wire → Bool
  | .sheet .. | .alert .. => true
  | _ => false

/-- Every node under `e` (not `e`), outermost first, not looking into a sheet or alert (an overlay is found by
`overlays`, and what it covers is not seen). -/
partial def Elem.descendants (e : Elem) : List Elem :=
  go e.node e.path
where
  go (w : Wire) (p : List Nat) : List Elem :=
    w.children.zipIdx.flatMap fun (c, i) =>
      let child := Elem.at c (p ++ [i])
      child :: (if isOverlay child.node then [] else go child.node (p ++ [i]))

/-- The sheets and alerts presented from `e`: its first-level overlays (an overlay inside an overlay belongs to that one). -/
def Elem.overlays (e : Elem) : List Elem := e.descendants.filter (isOverlay ·.node)

inductive TopKind where
  | base
  | sheet
  | alert
  deriving BEq, Repr, Inhabited

/-- What a person sees: the tab bar when nothing covers it, and the topmost presentation. -/
structure Scene where
  tabs : Option Elem
  top : Elem
  kind : TopKind
  deriving Inhabited

partial def scene (root : Wire) : Scene :=
  let (tabs, base) := selected (Elem.at root []) none
  descend base (if tabs.isSome then tabs else none) .base
where
  /-- Through the tab bar to the selected tab's content. -/
  selected (e : Elem) (tabs : Option Elem) : Option Elem × Elem :=
    match e.node with
    | .tabs _ _ sel cs =>
      match cs[sel]? with
      | some c => selected (Elem.at c (e.path ++ [sel])) (some e)
      | none => (some e, e)
    -- a split as a narrow window has it: the column it shows (a wide one shows them side by side)
    | .split shown cs =>
      match cs[shown]? with
      | some c => selected (Elem.at c (e.path ++ [shown])) tabs
      | none => (tabs, e)
    | _ => (tabs, e)
  /-- Into the innermost presentation: an alert covers what presents it; a sheet presents the next. -/
  descend (e : Elem) (tabs : Option Elem) (kind : TopKind) : Scene :=
    let os := e.overlays
    match os.find? (fun o => match o.node with | .alert .. => true | _ => false) with
    | some a => { tabs := none, top := a, kind := .alert }
    | none =>
      match os.getLast? with
      | some s => descend s none .sheet
      | none => { tabs, top := e, kind }

/-- The elements on screen: the top presentation and everything in it. -/
def Scene.elements (sc : Scene) : List Elem := sc.top :: sc.top.descendants

/-- The strings a node shows of its own (a `labeled` row's label then its value; an input's value, else its
placeholder; a picker's chosen option). -/
def own : Wire → List String
  | .text s _ => [s]
  | .button l _ _ => [l]
  | .labeled l v => [l, v]
  | .toggle l _ => [l]
  | .stepper l _ _ _ d => [l] ++ (if d.isEmpty then [] else [d])
  | .section h f _ => [h, f].filter (· != "")
  | .progress l => [l]
  | .empty t _ m _ => [t, m]
  | .disclosure t _ _ => [t]
  | .input _ l p v _ => [l, if v.isEmpty then p else v].filter (· != "")
  | .field p v _ => [if v.isEmpty then p else v]
  | .picker l os sel => [os[sel]?.getD l]
  | .share l _ _ => [l]
  | .link l _ => [l]
  | .alert t m _ _ => [t, m]
  | _ => []

def isControl : Wire → Bool
  | .button .. | .input .. | .field .. | .toggle .. | .picker .. | .stepper .. | .share .. | .link .. | .disclosure .. => true
  | _ => false

/-- The control the identifier lands on (`LNIdentify`: a node's control, else its label): the element itself when
it is one, else the first control in it (a row of a button and a checkmark is tapped by its button). -/
def Elem.control? (e : Elem) : Option Elem :=
  if isControl e.node then some e else e.descendants.find? (isControl ·.node)

/-- The text XCTest reads for the element: the control's text (an input's value else placeholder; any other control's label),
else its last label (a `labeled` row's value), else, for a container of other nodes, their texts joined. -/
def Elem.text (e : Elem) : String :=
  match e.control? with
  | some c => match c.node with
    | .input _ _ p v _ | .field p v _ => if v.isEmpty then p else v
    | w => (own w).head?.getD ""
  | none =>
    match (own e.node).getLast? with
    | some s => s
    | none =>
      let inner := e.descendants.filter (fun d => !(isControl d.node)) |>.flatMap (own ·.node)
      " ".intercalate inner

/-! ## Finding -/

/-- A `find` as the host sends it (`Journey.Find.toJson`). -/
def Find.ofJson? (j : Json) : Option Find := do
  let s (k : String) : Option String := (j.getObjValAs? String k).toOption
  let inner : Option Find :=
    if let some i := s "id" then some (.id i)
    else if let some t := s "tab" then some (.tab t)
    else if let some b := s "alert" then some (.alert b)
    else if let some l := s "button" then some (.button l)
    else if let some l := s "field" then some (.field l)
    else if let some l := s "toggle" then some (.toggle l)
    else if let some l := s "picker" then some (.picker l)
    else if let some l := s "labeled" then some (.labeled l)
    else if let some t := s "nav" then some (.nav t)
    else if (j.getObjValAs? Bool "back").toOption == some true then some .back
    else if let some p := s "text" then some (.text p)
    else none
  let f ← inner
  match s "in" with
  | some parent => some (.inside parent f)
  | none => some f

/-- What a step acts on. -/
inductive Target where
  | elem (e : Elem)
  | tab (bar : Elem) (index : Nat)
  | stepperHalf (e : Elem) (up : Bool)
  | pickerOption (picker : Elem) (index : Nat)
  /-- the screen's back button -/
  | back (screen : Elem)

def Target.elem? : Target → Elem
  | .elem e => e
  | .tab b _ => b
  | .stepperHalf e _ => e
  | .pickerOption p _ => p
  | .back s => s

private def buttonLabelled (l : String) (e : Elem) : Bool :=
  match e.node with
  | .button label _ _ => label == l
  | _ => false

private def isInputWire : Wire → Bool
  | .input .. | .field .. => true
  | _ => false

/-- The element `f` names in `elems` (drawn from `sc`), if it is there now. `openPicker`: the picker whose menu
the last tap opened, whose options are `button`s until the next tap. -/
partial def findInElems (elems : List Elem) (sc : Scene) (openPicker : Option (List Nat)) (topLevel : Bool)
    (f : Find) : Except String (Option Target) := do
  match f with
  | .id i =>
    if let some e := elems.find? (·.id == some i) then return some (.elem e)
    for (suffix, up) in [("-Increment", true), ("-Decrement", false)] do
      if i.endsWith suffix then
        let base := i.dropEnd suffix.length
        if let some e := elems.find? (fun e => e.id == some base && match e.node with | .stepper .. => true | _ => false) then
          return some (.stepperHalf e up)
    return none
  | .tab t =>
    unless topLevel do throw s!"a tab ({t}) cannot be looked for inside another element"
    let some bar := sc.tabs | return none
    match bar.node with
    | .tabs labels _ _ _ =>
      match labels.idxOf? t with
      | some i => return some (.tab bar i)
      | none => return none
    | _ => return none
  | .alert b =>
    unless topLevel do throw s!"an alert button ({b}) cannot be looked for inside another element"
    unless sc.kind == .alert do return none
    return (elems.find? (buttonLabelled b)).map .elem
  | .button l =>
    if topLevel then
      if let some p := openPicker then
        if let some picker := elems.find? (·.path == p) then
          if let .picker _ options _ := picker.node then
            if let some i := options.idxOf? l then return some (.pickerOption picker i)
    return (elems.find? (buttonLabelled l)).map .elem
  | .field label =>
    if let some e := elems.find? (fun e => match e.node with | .input _ l _ _ _ => l == label | _ => false) then
      return some (.elem e)
    if let some e := elems.find? (fun e => match e.node with
      | .input _ _ p _ _ => p == label
      | .field p _ _ => p == label
      | _ => false) then
      return some (.elem e)
    return (elems.find? fun e => e.id == some label && (isInputWire e.node || e.descendants.any (isInputWire ·.node))).map .elem
  | .toggle label =>
    if let some e := elems.find? (fun e => match e.node with | .toggle l _ => l == label | _ => false) then
      return some (.elem e)
    return (elems.find? fun e => e.id == some label && match (e.control?.getD e).node with | .toggle .. => true | _ => false).map .elem
  | .picker label =>
    if let some e := elems.find? (fun e => match e.node with | .picker l _ _ => l == label | _ => false) then
      return some (.elem e)
    return (elems.find? fun e => e.id == some label && match (e.control?.getD e).node with | .picker .. => true | _ => false).map .elem
  | .labeled label =>
    if let some e := elems.find? (fun e => match e.node with | .labeled l _ => l == label | _ => false) then
      return some (.elem e)
    return (elems.find? (·.id == some label)).map .elem
  | .nav t =>
    unless topLevel do throw s!"a navigation bar ({t}) cannot be looked for inside another element"
    return (elems.find? fun e => match e.node with
      | .screen title .. => title == t
      | .sheet title .. => title == t
      | _ => false).map .elem
  | .back =>
    unless topLevel do throw "the back button cannot be looked for inside another element"
    -- the screen's own back, else the first button of a leading or cancel toolbar (a sheet's Close)
    if let some s := elems.find? (fun e => match e.node with | .screen _ true .. => true | _ => false) then
      return some (.back s)
    for e in elems do
      if let .toolbar _ p := e.node then
        if p == .cancel || p == .leading then
          if let some b := e.descendants.find? (fun d => match d.node with | .button .. => true | _ => false) then
            return some (.elem b)
    return none
  | .text pattern =>
    let re ← Regex.parse pattern |>.mapError (s!"the pattern {pattern}: {·}")
    return (elems.find? fun e => (own e.node).any (Regex.search re ·)).map .elem
  | .inside parent child =>
    let some p := elems.find? (·.id == some parent) | return none
    if let .button l := child then
      if (l == "Increment" || l == "Decrement") && (match p.node with | .stepper .. => true | _ => false) then
        return some (.stepperHalf p (l == "Increment"))
    findInElems p.descendants sc none false child

/-- The element `f` names in the scene, if it is there now. `openPicker`: the picker whose menu the last tap
opened, whose options are `button`s until the next tap. -/
def find (sc : Scene) (openPicker : Option (List Nat)) (f : Find) : Except String (Option Target) :=
  findInElems sc.elements sc openPicker true f

/-- Whether the target would take a touch now. -/
def Target.enabled : Target → Bool
  | .elem e => match (e.control?.getD e).node with
    | .button _ _ en => en
    | _ => true
  | .stepperHalf e up => match e.node with
    | .stepper _ v lo hi _ => if up then v < hi else v > lo
    | _ => false
  | _ => true

/-- The event a tap on the target sends, at which path; none when the node advertises nothing for a touch. -/
def Target.tapEvent : Target → Option (List Nat × Event)
  | .elem e =>
    let c := e.control?.getD e
    match c.node with
    | .button _ _ en => if en then some (c.path, .click) else none
    | .toggle _ on => some (c.path, .toggle !on)
    | .disclosure _ expanded _ => some (c.path, .toggle !expanded)
    | _ => none
  | .tab bar i => some (bar.path, .select i)
  | .pickerOption p i => some (p.path, .select i)
  | .stepperHalf e up => match e.node with
    | .stepper _ v lo hi _ => some (e.path, .select (if up then min hi (v + 1) else max lo (v - 1)))
    | _ => none
  | .back s => some (s.path, .dismiss)

/-- The input a `type` writes into: the element, or the first input in it. -/
def Target.inputPath : Target → Option (List Nat)
  | .elem e =>
    let isInput (w : Wire) := match w with | .input .. | .field .. => true | _ => false
    if isInput e.node then some e.path else (e.descendants.find? (isInput ·.node)).map (·.path)
  | _ => none

def eventJson : Event → Json
  | .click => Json.mkObj [("k", Json.str "click")]
  | .input s => Json.mkObj [("k", Json.str "input"), ("value", Json.str s)]
  | .submit => Json.mkObj [("k", Json.str "submit")]
  | .toggle b => Json.mkObj [("k", Json.str "toggle"), ("value", Json.bool b)]
  | .select n => Json.mkObj [("k", Json.str "select"), ("value", toJson n)]
  | .dismiss => Json.mkObj [("k", Json.str "dismiss")]

/-! ## The running app -/

structure State where
  runtime : Runtime
  /-- Every call into the runtime holds it: the shell's "main thread". -/
  lock : Std.Mutex Unit
  shell : Shell
  openPicker : IO.Ref (Option (List Nat))
  /-- How long a step waits for its element to appear, then to become enabled, in seconds. -/
  appearTimeout : Float
  enabledTimeout : Float
  /-- A setting `serve` could not read: every step is refused with it. -/
  misconfigured : Option String := none

/-- The test kit's defaults (`LNAppearTimeout`, `LNEnabledTimeout`), in seconds. -/
def appearTimeout : Float := 20
def enabledTimeout : Float := 15

/-- Seconds as an environment variable gives them: a JSON number ("0.5", "2"). -/
def seconds? (text : String) : Option Float :=
  match Json.parse text with
  | .ok (.num n) => some n.toFloat
  | _ => none

/-- The timeout an environment variable asks for: `text` is its value, `fallback` the default (unset, or empty).
0 is a step whose element must be there already. An error is the reason the value cannot be used (not a number,
negative, not finite), and every step of the journey is refused with it: a mistyped value never runs as the default. -/
def timeoutOf (text : Option String) (fallback : Float) : Except String Float :=
  match text with
  | none | some "" => .ok fallback
  | some t =>
    match seconds? t with
    | some s => if s.isFinite && s ≥ 0 then .ok s else .error s!"seconds from 0 up, not {t}"
    | none => .error s!"a number of seconds, not {t}"

namespace State

/-- The capability requests a reply carries, answered by the fake shell. -/
def answerCaps (st : State) (reply : String) : IO Unit := do
  let .ok j := Json.parse reply | return
  let caps := ((j.getObjVal? "caps").toOption.bind (·.getArr?.toOption)).getD #[]
  for c in caps do
    let id := (c.getObjValAs? Nat "id").toOption.getD 0
    let name := (c.getObjValAs? String "name").toOption.getD ""
    let args := (c.getObjVal? "args").toOption.getD Json.null
    let result ← try st.shell.answer name args catch e => pure (Json.mkObj [("error", Json.str (toString e))])
    st.runtime.capResult (Json.mkObj [("id", toJson id), ("result", result)]).compress

def view (st : State) : IO Wire := do
  let (_, w) ← st.lock.atomically fun _ => st.runtime.current
  return w

def scene (st : State) : IO Scene := do return _root_.LeanNative.Journey.Wire.scene (← st.view)

/-- Applies the host answers queued so far (the shell's `drain`) and answers the capabilities asked. -/
def drain (st : State) : IO Unit := do
  let reply ← st.lock.atomically fun _ => st.runtime.drain
  st.answerCaps reply

/-- Runs while the app does: whenever the runtime has an answer or a request queued, drains it. -/
partial def pump (st : State) : IO Unit := do
  repeat
    st.runtime.wait
    st.drain

def system (st : State) (event : Json) : IO Unit := do
  let reply ← st.lock.atomically fun _ => st.runtime.system event.compress
  st.answerCaps reply

def scenePhase (st : State) (phase : String) : IO Unit := do
  -- a kept authentication does not outlive the app's going to the background
  if phase == "background" then st.shell.endContexts
  st.system (Json.mkObj [("scene", Json.str phase)])

/-- One event at a path, as the shell sends a touch; the dispatcher's refusal (stale, no handler) is the reason. -/
def send (st : State) (path : List Nat) (event : Event) : IO (Option String) := do
  let reply ← st.lock.atomically fun _ => do
    let (seq, _) ← st.runtime.current
    st.runtime.event (Json.mkObj [("seq", toJson seq), ("path", toJson path), ("event", eventJson event)]).compress
  st.answerCaps reply
  match Json.parse reply with
  | .ok j => return (j.getObjValAs? String "error").toOption.map fun e => s!"the app refused the event: {e}"
  | .error e => return some s!"the app's reply is not JSON: {e}"

/-- Polls `check` every 50 ms until it answers, or `timeout` seconds pass. -/
def poll (timeout : Float) (check : IO (Option α)) : IO (Option α) := do
  let deadline := (← IO.monoMsNow) + (timeout * 1000).toUInt64.toNat
  repeat
    if let some a ← check then return some a
    if (← IO.monoMsNow) ≥ deadline then return ← check
    IO.sleep 50
  return none

/-- The target `f` names, once it appears, with the scene it was found in. -/
def locate (st : State) (f : Find) (timeout : Float) : IO (Except String (Option (Target × Scene))) := do
  let found : Option (Except String (Target × Scene)) ← poll timeout do
    let sc ← st.scene
    match find sc (← st.openPicker.get) f with
    | .error e => return some (Except.error e)
    | .ok (some t) => return some (Except.ok (t, sc))
    | .ok none => return none
  return match found with
    | some (.error e) => .error e
    | some (.ok r) => .ok (some r)
    | none => .ok none

/-- The target, appeared and enabled, or why not (the drivers' wording). -/
def ready (st : State) (f : Find) : IO (Except String Target) := do
  match ← st.locate f st.appearTimeout with
  | .error e => return .error e
  | .ok none => return .error s!"{f.describe} does not appear within {st.appearTimeout} s"
  | .ok (some _) =>
    let enabled ← poll st.enabledTimeout do
      let sc ← st.scene
      match find sc (← st.openPicker.get) f with
      | .ok (some t) => return if t.enabled then some t else none
      | _ => return none
    match enabled with
    | some t => return .ok t
    | none => return .error s!"{f.describe} stays disabled for {st.enabledTimeout} s"

def ok (more : List (String × Json) := []) : Json := Json.mkObj (("ok", Json.bool true) :: more)
def refuse (why : String) : Json := Json.mkObj [("ok", Json.bool false), ("error", Json.str why)]

/-- A tap's effect on the target: the event it advertises, or a picker's menu opened. -/
def activate (st : State) (t : Target) (name : String) : IO (Option String) := do
  st.openPicker.set none
  match t with
  | .elem e =>
    let c := e.control?.getD e
    if let .picker .. := c.node then
      st.openPicker.set (some c.path)
      return none
  | _ => pure ()
  match t.tapEvent with
  | some (path, event) => st.send path event
  | none => return some s!"{name} takes no touch: it advertises no event (a label, a row without an action)"

/-- The answer to one of the driver's commands; `ended` for `end`. -/
def answer (st : State) (command : Json) : IO (Json × Bool) := do
  let op := (command.getObjValAs? String "op").toOption.getD ""
  let timeout := (command.getObjValAs? Float "timeout").toOption.getD st.appearTimeout
  let fieldStr (k : String) : Option String := (command.getObjValAs? String k).toOption
  if let some why := st.misconfigured then
    if op != "end" then return (refuse why, false)
  match op with
  | "end" => return (ok, true)
  -- the host prints the journey's log and failures itself
  | "log" | "fail" => return (ok, false)
  -- `Journey.failNext`: the next answers to a capability fail, as asked or as the system would
  | "fault" =>
    let some cap := fieldStr "cap" | return (refuse "fault: no capability named (cap)", false)
    let times := (command.getObjValAs? Nat "times").toOption.getD 1
    let answer := (command.getObjVal? "answer").toOption.getD (Fault.defaultAnswer cap)
    let «when» := (command.getObjVal? "when").toOption.getD Json.null
    st.shell.addFault { cap, times, answer, «when» }
    return (ok, false)
  | "home" =>
    st.scenePhase "inactive"
    st.scenePhase "background"
    return (ok, false)
  | "activate" =>
    st.scenePhase "inactive"
    st.scenePhase "active"
    return (ok, false)
  | "shot" =>
    let name := (fieldStr "name").getD "shot"
    if let some dir := fieldStr "directory" then
      let sc ← st.scene
      IO.FS.createDirAll dir
      IO.FS.writeFile (System.FilePath.mk dir / s!"{name}.wire.json") ((sc.top.node.toJson).pretty ++ "\n")
    return (ok, false)
  | _ => pure ()
  let some f := (command.getObjVal? "find").toOption.bind Find.ofJson? | return (refuse s!"{op}: no find", false)
  match op with
  | "exists" =>
    match ← st.locate f (max timeout 0) with
    | .error e => return (refuse e, false)
    | .ok r => return (ok [("exists", Json.bool r.isSome)], false)
  | "gone" =>
    let gone : Option (Except String Bool) ← poll (max timeout 0) do
      let sc ← st.scene
      match find sc (← st.openPicker.get) f with
      | .error e => return some (Except.error e)
      | .ok none => return some (Except.ok true)
      | .ok (some _) => return none
    match gone with
    | some (.error e) => return (refuse e, false)
    | some (.ok b) => return (ok [("gone", Json.bool b)], false)
    | none => return (ok [("gone", Json.bool false)], false)
  | "text" =>
    match ← st.locate f (max timeout 0) with
    | .error e => return (refuse e, false)
    | .ok none => return (refuse s!"{f.describe} does not appear within {timeout} s", false)
    | .ok (some (t, _)) =>
      let text := match t with
        | .tab bar i => match bar.node with | .tabs labels .. => labels[i]?.getD "" | _ => ""
        | .pickerOption p i => match p.node with | .picker _ os _ => os[i]?.getD "" | _ => ""
        | other => other.elem?.text
      return (ok [("text", Json.str text)], false)
  | "state" =>
    let sc ← st.scene
    match find sc (← st.openPicker.get) f with
    | .error e => return (refuse e, false)
    | .ok none => return (ok [("exists", false), ("enabled", false), ("hittable", false)], false)
    | .ok (some t) => return (ok [("exists", true), ("enabled", Json.bool t.enabled), ("hittable", true)], false)
  | "scroll" =>
    match ← st.locate f 2 with
    | .error e => return (refuse e, false)
    | .ok r => return (ok [("hittable", Json.bool r.isSome)], false)
  | "describe" =>
    let sc ← st.scene
    match find sc (← st.openPicker.get) f with
    | .error e => return (refuse e, false)
    | .ok none => return (ok [("exists", false)], false)
    | .ok (some t) =>
      let e := t.elem?
      return (ok [("exists", true), ("path", toJson e.path), ("text", Json.str e.text), ("node", e.node.toJson)], false)
  | "tap" | "press" | "type" =>
    match ← st.ready f with
    | .error why => return (refuse why, false)
    | .ok t =>
      let name := f.describe
      if op == "type" then
        let some path := t.inputPath | return (refuse s!"{name} is not a text input", false)
        match ← st.send path (.input ((fieldStr "text").getD "")) with
        | some why => return (refuse why, false)
        | none => return (ok, false)
      let times := (command.getObjValAs? Nat "times").toOption.getD 1 |> max 1
      let seconds := (command.getObjValAs? Float "seconds").toOption.getD 1.0
      -- held down, a stepper's half repeats proportionately to `seconds` (up to its end)
      let pressTimes := if seconds ≤ 0.0 then 1 else max 1 (min 100000 ((seconds * 1000.0).toUInt64.toNat))
      let times := if op == "press" then (match t with | .stepperHalf .. => pressTimes | _ => 1) else times
      let mut done := 0
      let mut current := t
      while done < times do
        if done > 0 then
          -- found again: a new tree after each event
          let sc ← st.scene
          match find sc (← st.openPicker.get) f with
          | .ok (some again) => current := again
          | _ => break
        unless current.enabled do break
        if let some why ← st.activate current name then
          if done == 0 then return (refuse why, false) else break
        done := done + 1
      return (ok, false)
  | other => return (refuse s!"unknown command {other}", false)

end State

/-! ## The child process -/

private def newline? (b : ByteArray) : Option Nat := Id.run do
  for i in [0:b.size] do
    if b.get! i == 10 then return some i
  return none

private partial def readLine (socket : TCP.Socket.Client) (pending : IO.Ref ByteArray) : IO (Option String) := do
  let buf ← pending.get
  match newline? buf with
  | some i =>
    pending.set (buf.extract (i + 1) buf.size)
    return String.fromUTF8? (buf.extract 0 i)
  | none =>
    match ← awaitSocket (socket.native.recv? 65536) with
    | some more => pending.set (buf ++ more); readLine socket pending
    | none => return none

private partial def connect (port : UInt16) (attempts : Nat) : IO TCP.Socket.Client := do
  let socket ← TCP.Socket.Client.mk
  try
    awaitSocket (socket.native.connect (.v4 { addr := Std.Net.IPv4Addr.ofParts 127 0 0 1, port }))
    return socket
  catch e =>
    if attempts == 0 then throw e
    IO.sleep 100
    connect port (attempts - 1)

/-- Runs the app headless as the journey driver, connected to the host on `port`, until the journey ends it. The
app's files go under `LEANNATIVE_WIRE_DIR` (the current directory's `wire/` otherwise). A step waits
`LEANNATIVE_WIRE_APPEAR_TIMEOUT` seconds for its element to appear and `LEANNATIVE_WIRE_ENABLED_TIMEOUT` for it to
become enabled (20 and 15 otherwise, the test kit's): set for a run, or for one journey by its `launch`'s
environment, where the journey waits out a refusal on purpose. -/
def serve [ToJson Cmd] (app : Native.App Model Msg Cmd Host) (port : UInt16)
    (override : String → Json → IO (Option Json) := fun _ _ => pure none) : IO Unit := do
  let dir ← match ← IO.getEnv "LEANNATIVE_WIRE_DIR" with
    | some d => pure (System.FilePath.mk d)
    | none => do let cwd ← IO.currentDir; pure (cwd / "wire")
  let shell ← Shell.new dir override
  let fromEnv (name : String) (fallback : Float) : IO (Except String Float) := do
    return (timeoutOf (← IO.getEnv name) fallback).mapError (s!"{name}: " ++ ·)
  let appear ← fromEnv "LEANNATIVE_WIRE_APPEAR_TIMEOUT" appearTimeout
  let enabled ← fromEnv "LEANNATIVE_WIRE_ENABLED_TIMEOUT" enabledTimeout
  -- an unusable setting is the first step's refusal, at once: a child that exited instead would be the host's
  -- minute of waiting for it to connect
  let misconfigured : Option String := match appear, enabled with
    | .error why, _ => some why
    | _, .error why => some why
    | _, _ => none
  let st : State := { runtime := ← Native.runtime app, lock := ← Std.Mutex.new (), shell, openPicker := ← IO.mkRef none,
                      appearTimeout := appear.toOption.getD appearTimeout,
                      enabledTimeout := enabled.toOption.getD enabledTimeout, misconfigured }
  -- as the shell starts the app: the first view, then the scene phases a launch goes through
  let first ← st.lock.atomically fun _ => st.runtime.start
  st.answerCaps first
  st.scenePhase "inactive"
  st.scenePhase "active"
  let _ ← IO.asTask (prio := .dedicated) st.pump
  let socket ← connect port 50
  let pending ← IO.mkRef ByteArray.empty
  let mut ended := false
  while !ended do
    let some line ← readLine socket pending | break
    let answer : Json × Bool ← match Json.parse line with
      | .error e => pure (State.refuse s!"not JSON: {e}", false)
      | .ok command =>
        try st.answer command catch e => pure (State.refuse s!"the driver failed: {e}", false)
    ended := answer.2
    awaitSocket (socket.native.send #[(answer.1.compress ++ "\n").toUTF8])
  -- the app's own tasks (sync loops, timers) must not hold the process open
  IO.Process.exit 0

/-- The app, for `Journey.main`'s `wire`: `Journey.main journeys args (wire := some (Wire.app myApp))`. -/
def app [ToJson Cmd] (a : Native.App Model Msg Cmd Host)
    (override : String → Json → IO (Option Json) := fun _ _ => pure none) : WireApp :=
  { serve := fun port => serve a port override }

end LeanNative.Journey.Wire
