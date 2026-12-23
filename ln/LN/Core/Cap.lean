module
prelude

public import Init.Data.Char.Package
public import Init.Data.String.Csimp
public import Init.Data.String.Legacy
public import Init.Data.String.Length
public import Init.Data.String.TakeDrop
public import LN.Core.Cmd
meta import Init

/-!
One declaration per capability (`Cap Req Resp`) generating its wire codec, typed `Cmd`/`Sub`
builders, default deterministic fake, golden bytes, and append-only `caps.lock` entry.

Changing the name, layout descriptor, or golden bytes of an existing `CapId` is refused by
`Cap.checkAppendOnly`: a layout change must allocate a new `CapId` and append a new row.
-/

public section

namespace LN

/-! ## Hex encoding and decoding (shared with line-protocol host and lock files) -/

def hexDigit (n : Nat) : Char :=
  if n < 10 then Char.ofNat ('0'.toNat + n)
  else Char.ofNat ('a'.toNat + (n - 10))

def parseHexDigit (c : Char) : Option Nat :=
  if '0' ≤ c && c ≤ '9' then some (c.toNat - '0'.toNat)
  else if 'a' ≤ c && c ≤ 'f' then some (c.toNat - 'a'.toNat + 10)
  else if 'A' ≤ c && c ≤ 'F' then some (c.toNat - 'A'.toNat + 10)
  else none

/-- Lowercase hex representation of raw bytes. -/
@[expose] def hexEncode (b : ByteArray) : String :=
  String.ofList (b.toList.flatMap fun x => [hexDigit (x.toNat / 16), hexDigit (x.toNat % 16)])

/-- Decode an even-length hex string into bytes; returns `none` on odd length or invalid chars. -/
@[expose] def hexDecode (s : String) : Option ByteArray :=
  let rec go : List Char → Array UInt8 → Option ByteArray
    | [], acc => some ⟨acc⟩
    | [_], _ => none
    | a :: b :: rest, acc =>
      match parseHexDigit a, parseHexDigit b with
      | some hi, some lo => go rest (acc.push (hi * 16 + lo).toUInt8)
      | _, _ => none
  go s.toList #[]

def hexPad (width n : Nat) : String :=
  let rec go (w v : Nat) (acc : List Char) : List Char :=
    match w with
    | 0 => acc
    | w' + 1 => go w' (v / 16) (hexDigit (v % 16) :: acc)
  String.ofList (go width n [])

/-- Zero-padded 8-hex-digit formatting for a `CapId`. -/
@[expose] def CapId.hex (id : CapId) : String := hexPad 8 id.val.toNat

/-- Parse a hex `CapId` (1 to 8 hex digits). -/
@[expose] def CapId.parseHex (s : String) : Option CapId :=
  if s.isEmpty || s.length > 8 then none
  else
    let rec go : List Char → Nat → Option CapId
      | [], acc => some ⟨acc.toUInt32⟩
      | c :: rest, acc =>
        match parseHexDigit c with
        | some d => go rest (acc * 16 + d)
        | none => none
    go s.toList 0

/-- 64-bit FNV-1a hash over UTF-8 bytes of a string, formatted as 16 lowercase hex digits. -/
@[expose] def fnv64Hex (s : String) : String :=
  let b := s.toUTF8
  let h := Tree.fnvFrom b b.size 0 0xcbf29ce484222325
  hexPad 16 h.toNat

/-! ## Standard capability error codes -/

namespace CapError

/-- Reply or request bytes did not match the capability's canonical codec. -/
@[expose] def decode : CapError := ⟨0xE001⟩

/-- No fake or host handler is registered for the requested `CapId`. -/
@[expose] def missing : CapError := ⟨0xE002⟩

/-- A file, stream, or handle referenced by a worker does not exist. -/
@[expose] def notFound : CapError := ⟨0xE003⟩

/-- A worker exceeded its execution fuel. -/
@[expose] def exhausted : CapError := ⟨0xE004⟩

end CapError

/-! ## Capability declaration, derived helpers, and lock entries -/

/-- A type-erased fake capability handler installed on `MemHost` or `WorkerEnv`. -/
abbrev CapFake := CapId × (ByteArray → Result)

namespace Cap

/-- Canonical lock-file record for one capability layout. -/
structure LockEntry where
  id : CapId
  name : String
  layout : String
  layoutHash : String
  reqHex : String
  respHex : String
  deriving @[expose] DecidableEq

/-- Golden wire bytes and fingerprint derived from a single `Cap` declaration. -/
structure Golden where
  id : CapId
  name : String
  layout : String
  reqBytes : ByteArray
  respBytes : ByteArray
  layoutHash : String
  deriving @[expose] DecidableEq

/-- Type-erased registry entry combining lock metadata and the default fake handler. -/
structure Entry where
  golden : Golden
  defaultFake : CapFake

@[expose] def Golden.lockEntry (g : Golden) : LockEntry :=
  { id := g.id
    name := g.name
    layout := g.layout
    layoutHash := g.layoutHash
    reqHex := hexEncode g.reqBytes
    respHex := hexEncode g.respBytes }

@[expose] def LockEntry.key (e : LockEntry) : String := s!"cap.{e.id.hex}"

@[expose] def LockEntry.value (e : LockEntry) : String :=
  s!"{e.name}|{e.layout}|{e.layoutHash}|{e.reqHex}|{e.respHex}"

@[expose] def LockEntry.line (e : LockEntry) : String := s!"{e.key} = {e.value}"

/-- Render an append-only `caps.lock` file using the repo's `key = value` lock syntax. -/
@[expose] def renderLock (entries : List LockEntry) : String :=
  "# Append-only capability layout lock.\n" ++
  "# Changing a capability's name, layout, or golden bytes requires a new CapId.\n" ++
  String.join (entries.map fun e => e.line ++ "\n")

def isLockKeyChar (c : Char) : Bool := c.isAlphanum || c == '.' || c == '-' || c == '_'
def isLockValChar (c : Char) : Bool := '!' ≤ c && c ≤ '~'

def parseLockLine (lineNo : Nat) (raw : String) : Except String LockEntry :=
  match raw.splitOn " = " with
  | [k, v] =>
    if k.isEmpty || !k.all isLockKeyChar then
      .error s!"line {lineNo}: invalid key {repr k}"
    else if !k.startsWith "cap." then
      .error s!"line {lineNo}: key {repr k} must start with `cap.`"
    else if v.isEmpty || !v.all isLockValChar then
      .error s!"line {lineNo}: invalid value {repr v}"
    else
      match CapId.parseHex (k.drop 4).toString with
      | none => .error s!"line {lineNo}: invalid CapId in key {repr k}"
      | some id =>
        match v.splitOn "|" with
        | [name, layout, layoutHash, reqHex, respHex] =>
          if name.isEmpty || layout.isEmpty || layoutHash.isEmpty then
            .error s!"line {lineNo}: empty field in {repr v}"
          else if (hexDecode reqHex).isNone || (hexDecode respHex).isNone then
            .error s!"line {lineNo}: invalid hex bytes in {repr v}"
          else
            .ok { id, name, layout, layoutHash, reqHex, respHex }
        | _ => .error s!"line {lineNo}: expected `name|layout|hash|reqHex|respHex`, got {repr v}"
  | _ => .error s!"line {lineNo}: expected `key = value`, got {repr raw}"

/-- Parse a `caps.lock` file, refusing malformed lines and duplicate keys. -/
@[expose] def parseLock (text : String) : Except String (List LockEntry) := do
  let mut entries : Array LockEntry := #[]
  let mut lineNo := 0
  for raw in text.splitOn "\n" do
    lineNo := lineNo + 1
    if raw.isEmpty || raw.startsWith "#" then continue
    let e ← parseLockLine lineNo raw
    if let some first := entries.find? (·.id == e.id) then
      throw s!"line {lineNo}: CapId {e.id.hex} already declared (as {first.name})"
    entries := entries.push e
  return entries.toList

/-- Check that `ids` has no duplicates, returning the first duplicate if any. -/
@[expose] def dupId? : List CapId → Option CapId
  | [] => none
  | x :: xs => if x ∈ xs then some x else dupId? xs

/-- Check that `names` has no duplicates, returning the first duplicate if any. -/
@[expose] def dupName? : List String → Option String
  | [] => none
  | x :: xs => if x ∈ xs then some x else dupName? xs

/-- Verify `old` is an exact prefix of `cur`. -/
@[expose] def checkPrefix : List LockEntry → List LockEntry → Except String Unit
  | [], _ => .ok ()
  | e :: _, [] => .error s!"removed locked capability {e.id.hex} ({e.name})"
  | o :: os, c :: cs =>
    if o = c then checkPrefix os cs
    else if o.id = c.id then
      .error s!"capability {o.id.hex} ({o.name}) layout changed; allocate a new CapId instead"
    else
      .error s!"capability {o.id.hex} ({o.name}) was removed or reordered (found {c.id.hex} {c.name})"

/-- Append-only check for `caps.lock`: no duplicate ids or names, and every prior entry stays
unchanged in its original prefix position. Changing a layout requires a new `CapId`. -/
@[expose] def checkAppendOnly (old cur : List LockEntry) : Except String Unit :=
  match dupId? (cur.map (·.id)) with
  | some d => .error s!"duplicate CapId {d.hex}"
  | none =>
    match dupName? (cur.map (·.name)) with
    | some n => .error s!"duplicate capability name {repr n}"
    | none => checkPrefix old cur

/-- Check a capability registry against an existing `caps.lock` snapshot. -/
@[expose] def checkRegistry (old : List LockEntry) (reg : List Entry) : Except String Unit :=
  checkAppendOnly old (reg.map (·.golden.lockEntry))

/-! ### Theorems about `checkAppendOnly` -/

private theorem dupId?_none : ∀ {xs : List CapId}, dupId? xs = none ↔ xs.Nodup
  | [] => by simp [dupId?]
  | x :: xs => by
    rw [dupId?, List.nodup_cons]
    split
    · next h => exact iff_of_false nofun fun hn => hn.1 h
    · next h => rw [dupId?_none]; exact ⟨fun hn => ⟨h, hn⟩, (·.2)⟩

private theorem dupName?_none : ∀ {xs : List String}, dupName? xs = none ↔ xs.Nodup
  | [] => by simp [dupName?]
  | x :: xs => by
    rw [dupName?, List.nodup_cons]
    split
    · next h => exact iff_of_false nofun fun hn => hn.1 h
    · next h => rw [dupName?_none]; exact ⟨fun hn => ⟨h, hn⟩, (·.2)⟩

theorem checkPrefix_refl : ∀ (es : List LockEntry), checkPrefix es es = .ok ()
  | [] => rfl
  | _ :: es => by simp [checkPrefix, checkPrefix_refl es]

theorem checkPrefix_append : ∀ (old extra : List LockEntry), checkPrefix old (old ++ extra) = .ok ()
  | [], _ => rfl
  | _ :: os, extra => by simp [checkPrefix, checkPrefix_append os extra]

theorem checkPrefix_take : ∀ {old cur : List LockEntry},
    checkPrefix old cur = .ok () → old = cur.take old.length
  | [], _, _ => rfl
  | _ :: _, [], h => by cases h
  | o :: os, c :: cs, h => by
    simp only [checkPrefix] at h
    split at h
    · next heq =>
      subst heq
      simp only [List.length_cons, List.take_succ_cons, List.cons.injEq, true_and]
      exact checkPrefix_take h
    · split at h <;> cases h

theorem checkAppendOnly_prefix {old cur : List LockEntry} (h : checkAppendOnly old cur = .ok ()) :
    old = cur.take old.length := by
  unfold checkAppendOnly at h
  split at h
  · cases h
  · split at h
    · cases h
    · exact checkPrefix_take h

theorem checkAppendOnly_nodup_ids {old cur : List LockEntry} (h : checkAppendOnly old cur = .ok ()) :
    (cur.map (·.id)).Nodup := by
  unfold checkAppendOnly at h
  split at h
  · cases h
  · next hd => exact dupId?_none.1 hd

theorem checkAppendOnly_nodup_names {old cur : List LockEntry} (h : checkAppendOnly old cur = .ok ()) :
    (cur.map (·.name)).Nodup := by
  unfold checkAppendOnly at h
  split at h
  · cases h
  · split at h
    · cases h
    · next hn => exact dupName?_none.1 hn

theorem checkAppendOnly_append_ok {old extra : List LockEntry}
    (hIds : ((old ++ extra).map (·.id)).Nodup)
    (hNames : ((old ++ extra).map (·.name)).Nodup) :
    checkAppendOnly old (old ++ extra) = .ok () := by
  unfold checkAppendOnly
  rw [dupId?_none.2 hIds, dupName?_none.2 hNames]
  exact checkPrefix_append old extra

end Cap

/-- Single declaration of a typed host capability. Produces its codec, typed commands/subscriptions,
default fake handler, and golden bytes + lock entry. -/
structure Cap (Req Resp : Type) where
  id : CapId
  name : String
  /-- Short canonical descriptor without spaces or `|`, e.g. `"string->bool"`. -/
  layout : String
  reqCodec : Codec Req
  respCodec : Codec Resp
  sampleReq : Req
  sampleResp : Resp
  fake : Req → Except CapError Resp

namespace Cap

variable {Req Resp Msg : Type}

@[expose] def encodeReq (c : Cap Req Resp) (r : Req) : ByteArray :=
  Codec.alone (c := c.reqCodec) r

@[expose] def decodeReq (c : Cap Req Resp) (b : ByteArray) : Option Req :=
  Codec.whole? (c := c.reqCodec) b

@[expose] def encodeResp (c : Cap Req Resp) (r : Resp) : ByteArray :=
  Codec.alone (c := c.respCodec) r

@[expose] def decodeResp (c : Cap Req Resp) (b : ByteArray) : Option Resp :=
  Codec.whole? (c := c.respCodec) b

theorem decodeReq_encodeReq (c : Cap Req Resp) (r : Req) (hf : c.reqCodec.fits r) :
    c.decodeReq (c.encodeReq r) = some r :=
  Codec.whole?_alone (c := c.reqCodec) r hf

theorem decodeResp_encodeResp (c : Cap Req Resp) (r : Resp) (hf : c.respCodec.fits r) :
    c.decodeResp (c.encodeResp r) = some r :=
  Codec.whole?_alone (c := c.respCodec) r hf

/-- Typed one-shot capability call command. -/
@[expose] def call (c : Cap Req Resp) (req : Req) (k : Except CapError Resp → Msg)
    (scope : ScopeId := .app) : Cmd Msg :=
  [.call c.id (c.encodeReq req) (fun
    | .error e => k (.error e)
    | .ok b =>
      match c.decodeResp b with
      | some r => k (.ok r)
      | none => k (.error CapError.decode)) scope]

/-- Typed fire-and-forget capability command. -/
@[expose] def send (c : Cap Req Resp) (req : Req) : Cmd Msg :=
  [.send c.id (c.encodeReq req)]

/-- Typed standing subscription over a capability; malformed frames drop silently via `k` or fallback. -/
@[expose] def sub (c : Cap Req Resp) (req : Req) (k : Except CapError Resp → Msg) : Sub Msg :=
  { cap := c.id
    req := c.encodeReq req
    k := fun b =>
      match c.decodeResp b with
      | some r => k (.ok r)
      | none => k (.error CapError.decode) }

/-- Type-erased fake handler built from `f`, using this capability's canonical codecs. -/
@[expose] def fakeWith (c : Cap Req Resp) (f : Req → Except CapError Resp) : CapFake :=
  (c.id, fun reqBytes =>
    match c.decodeReq reqBytes with
    | none => .error CapError.decode
    | some req => (f req).map c.encodeResp)

/-- Default deterministic fake handler derived from the declaration. -/
@[expose] def defaultFake (c : Cap Req Resp) : CapFake :=
  c.fakeWith c.fake

theorem defaultFake_encodeReq_ok (c : Cap Req Resp) {req : Req} {resp : Resp}
    (hf : c.reqCodec.fits req) (h : c.fake req = .ok resp) :
    c.defaultFake.2 (c.encodeReq req) = .ok (c.encodeResp resp) := by
  simp [defaultFake, fakeWith, decodeReq_encodeReq c req hf, h, Except.map]

theorem defaultFake_encodeReq_err (c : Cap Req Resp) {req : Req} {e : CapError}
    (hf : c.reqCodec.fits req) (h : c.fake req = .error e) :
    c.defaultFake.2 (c.encodeReq req) = .error e := by
  simp [defaultFake, fakeWith, decodeReq_encodeReq c req hf, h, Except.map]

/-- Golden wire bytes and FNV-1a layout fingerprint derived from the declaration's sample values. -/
@[expose] def golden (c : Cap Req Resp) : Golden :=
  let reqBytes := c.encodeReq c.sampleReq
  let respBytes := c.encodeResp c.sampleResp
  let desc := s!"{c.id.hex}|{c.name}|{c.layout}|{hexEncode reqBytes}|{hexEncode respBytes}"
  { id := c.id
    name := c.name
    layout := c.layout
    reqBytes
    respBytes
    layoutHash := fnv64Hex desc }

@[expose] def toEntry (c : Cap Req Resp) : Entry :=
  { golden := c.golden
    defaultFake := c.defaultFake }

end Cap

/-! ## Built-in capability declarations locked in `ln/caps.lock` -/

namespace Caps

/-- Open a URL outside the app. The one capability `Examples.Simple` uses. -/
@[expose] def openUrl : Cap String Bool where
  id := ⟨0x0101⟩
  name := "open"
  layout := "string->bool"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := "https://leannative.com"
  sampleResp := true
  fake url := .ok (url.startsWith "https://" || url.startsWith "http://")

/-- Read a UTF-8 value from the app's key-value store. -/
@[expose] def kvGet : Cap String (Option String) where
  id := ⟨0x0201⟩
  name := "kv.get"
  layout := "string->opt-string"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := "theme"
  sampleResp := some "dark"
  fake _ := .ok none

/-- Write a UTF-8 value to the app's key-value / keychain store. -/
@[expose] def kvSet : Cap (String × String) Bool where
  id := ⟨0x0202⟩
  name := "kv.set"
  layout := "string*string->bool"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := ("lastSensor", "LeanNative HR")
  sampleResp := true
  fake _ := .ok true

/-- Delete a key from the app's key-value / keychain store. -/
@[expose] def kvDelete : Cap String Bool where
  id := ⟨0x0203⟩
  name := "kv.delete"
  layout := "string->bool"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := "lastSensor"
  sampleResp := true
  fake _ := .ok true

/-- Authenticate the user (Face ID / Touch ID / passcode) with a reason string.
Returns `(ok, detail)`. -/
@[expose] def auth : Cap String (Bool × String) where
  id := ⟨0x0401⟩
  name := "auth"
  layout := "string->bool*string"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := "Unlock your heart-rate monitor"
  sampleResp := (true, "")
  fake _ := .ok (true, "")

/-- Query the host Bluetooth central state (`poweredOn`, `poweredOff`, etc.). -/
@[expose] def bleState : Cap Unit String where
  id := ⟨0x0501⟩
  name := "ble.state"
  layout := "unit->string"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := ()
  sampleResp := "poweredOn"
  fake _ := .ok "poweredOn"

/-- Scan for and connect to the first peripheral advertising the given BLE service UUID.
Returns `(ok, idOrError, peripheralName)`. -/
@[expose] def bleConnect : Cap String (Bool × (String × String)) where
  id := ⟨0x0502⟩
  name := "ble.connect"
  layout := "string->bool*string*string"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := "180D"
  sampleResp := (true, ("fake-heart-rate-sensor", "LeanNative HR"))
  fake svc :=
    if svc == "180D" || svc == "180d" then .ok (true, ("fake-heart-rate-sensor", "LeanNative HR"))
    else .ok (false, ("timeout", ""))

/-- Disconnect a connected BLE peripheral by its id. -/
@[expose] def bleClose : Cap String Bool where
  id := ⟨0x0503⟩
  name := "ble.close"
  layout := "string->bool"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := "fake-heart-rate-sensor"
  sampleResp := true
  fake _ := .ok true

/-- Write raw bytes to a BLE characteristic on a connected peripheral: `(sensorId, charUuid, payload)`. -/
@[expose] def bleWrite : Cap (String × (String × ByteArray)) Bool where
  id := ⟨0x0504⟩
  name := "ble.write"
  layout := "string*string*bytes->bool"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := ("fake-heart-rate-sensor", ("2A39", ByteArray.mk #[1]))
  sampleResp := true
  fake req := .ok ((req.2.1 == "2A39" || req.2.1 == "2a39") && req.2.2 == ByteArray.mk #[1])

/-- Standing subscription for BLE Heart Rate Measurement notifications on `sensorId`.
Payloads carry `(isBeat, bpm, disconnectReason)`. -/
@[expose] def bleMeasurements : Cap String (Bool × (Nat × String)) where
  id := ⟨0x0505⟩
  name := "ble.measurements"
  layout := "string->bool*nat*string"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := "fake-heart-rate-sensor"
  sampleResp := (true, (72, ""))
  fake _ := .ok (true, (72, ""))

/-- Read the current UTF-8 text from the host clipboard. -/
@[expose] def clipboardGet : Cap Unit String where
  id := ⟨0x0601⟩
  name := "clipboard.get"
  layout := "unit->string"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := ()
  sampleResp := "Select these words."
  fake _ := .ok "Select these words."

/-- Invoke a named host probe (used by `Examples.NativeDemo` Probes & TCP echo). -/
@[expose] def probeRun : Cap String String where
  id := ⟨0x0602⟩
  name := "probe.run"
  layout := "string->string"
  reqCodec := inferInstance
  respCodec := inferInstance
  sampleReq := "bgtask.refreshStatus"
  sampleResp := "{\"status\":\"available\"}"
  fake name := .ok s!"ok:{name}"

/-- The declared capability registry locked by `ln/caps.lock`. -/
@[expose] def registry : List Cap.Entry :=
  [ openUrl.toEntry
  , kvGet.toEntry
  , kvSet.toEntry
  , kvDelete.toEntry
  , auth.toEntry
  , bleState.toEntry
  , bleConnect.toEntry
  , bleClose.toEntry
  , bleWrite.toEntry
  , bleMeasurements.toEntry
  , clipboardGet.toEntry
  , probeRun.toEntry ]

/-- Default fakes for all declared capabilities. -/
@[expose] def defaultFakes : List CapFake :=
  registry.map (·.defaultFake)

end Caps

end LN
