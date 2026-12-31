import LeanNative.Native.Client.Auth
import LeanNative.Native.Client.Keychain
import LeanNative.Native.Client.Http
import LeanNative.Native.Client.HttpRequest
import LeanNative.Native.Client.CloudKit
import LeanNative.Native.Client.Bluetooth
import LeanNative.Native.Client.WebAuth
import LeanNative.Native.Client.Push
import LeanNative.Native.Client.Pick
import LeanNative.Native.Client.Calendar
import LeanNative.Native.Client.Key
import LeanNative.Native.Client.Enclave
import LeanNative.Native.Client.Random
import LeanNativeShell.Capabilities

/-! # The typed clients against wire fixtures and a fake shell

`fixtures/clients.json` is written from the capability table, apart from the decoders: each case names
a request built here, the arguments it must send, an answer, and the expected result. Every capability
a fixture names must be one the shell offers (`LeanNativeShell.capabilities`). Then a fake `Effects` answers
scripted replies, for the clients run end to end: the request reaches `ask`, unknown capabilities, and
an app's cleanup after a failure. Run from framework/lean (the fixture path is relative). -/

open Lean LeanNative.Native LeanNative.Native.Client

initialize failures : IO.Ref Nat ← IO.mkRef 0

def check (name : String) (ok : Bool) (why : String := "") : IO Unit := do
  if ok then IO.println s!"ok   {name}"
  else IO.println s!"FAIL {name}{if why.isEmpty then "" else s!": {why}"}"; failures.modify (· + 1)

/-- JSON equality with numbers compared by value (`3` = `3.0`). -/
partial def same : Json → Json → Bool
  | .num a, .num b => a.toFloat == b.toFloat
  | .obj a, .obj b =>
    a.toList.length == b.toList.length && a.toList.all fun (k, v) => match b.get? k with
      | some w => same v w
      | none => false
  | .arr a, .arr b => a.size == b.size && (a.zip b).all fun (x, y) => same x y
  | a, b => a == b

def optJson (o : Option Json) : Json := o.getD .null

def recordJson (r : CloudKit.Record) : Json :=
  Json.mkObj [("name", r.name), ("type", r.type), ("modified", optJson (r.modified.map toJson)), ("tag", optJson (r.tag.map Json.str)),
              ("fields", Json.mkObj (r.fields.map fun (k, v) => (k, v.toJson)))]

/-- A request this test builds, and how its result renders for comparison with a fixture. -/
structure Case where
  capability : String
  args : Json
  read : Json → Except Error Json

def Case.of (r : Client.Request α) (render : α → Json) : Case :=
  { capability := r.capability, args := r.args, read := fun j => (r.read j).map render }

def unit : Unit → Json := fun _ => Json.mkObj []

def item : Keychain.Item := { key := "wallet", service := some "org.example.app" }

/-- An item behind the person's presence, and a kept authentication's id as the shell gives one. -/
def seed : Keychain.Item := { key := "seed", service := some "org.example.app", access := .userPresence }
def kept : String := "5C2B4E0E-6C0B-4F27-9B43-0B2B1C3A7D11"

def addedJson : Keychain.Added → Json
  | .added => Json.str "added"
  | .alreadyExists => Json.str "alreadyExists"

def samplePub65 : ByteArray :=
  ByteArray.mk (#[0x04] ++ Array.replicate 64 (0x11 : UInt8))

def samplePeer65 : ByteArray :=
  ByteArray.mk (#[0x04] ++ Array.replicate 64 (0x22 : UInt8))

def sampleDigest32 : ByteArray :=
  ByteArray.mk (Array.replicate 32 (0x33 : UInt8))

def samplePub32 : ByteArray :=
  ByteArray.mk (Array.replicate 32 (0x44 : UInt8))

def keyInfoJson (i : Key.Info) : Json :=
  Json.mkObj [("alg", Json.str i.alg.name),
              ("publicKey", Json.str (hexOf i.publicKey)),
              ("backed", Json.str i.backed.name),
              ("access", Json.str i.access.name)]

def cases : List (String × Case) := [
  ("auth", .of (Auth.authenticate "Unlock the vault") fun s => Json.mkObj [("note", optJson (s.note.map Json.str))]),
  ("auth.keep", .of (Auth.authenticate "Send 0.1 BTC" (keep := some 30)) fun s =>
    Json.mkObj [("note", optJson (s.note.map Json.str)), ("context", optJson (s.context.map Json.str))]),
  ("auth.end", .of (Auth.end kept) unit),
  ("webauth", .of (WebAuth.start { url := "https://id.example.com/authorize?client_id=c&state=s", callback := .https "app.example.com" "/oauth/callback" }) Json.str),
  ("webauth.scheme", .of (WebAuth.start { url := "https://id.example.com/authorize", callback := .scheme "exampleapp", ephemeral := true }) Json.str),
  ("keychain.get", .of (Keychain.get item) fun b => Json.mkObj [("bytes", optJson (b.map (Json.str ∘ hexOf)))]),
  ("keychain.getText", .of (Keychain.getText item) fun t => Json.mkObj [("text", optJson (t.map Json.str))]),
  ("keychain.set", .of (Keychain.set { item with synchronizable := true } (ByteArray.mk #[0, 255])) unit),
  ("keychain.add", .of (Keychain.add item (ByteArray.mk #[1])) fun
    | .added => Json.str "added"
    | .alreadyExists => Json.str "alreadyExists"),
  ("keychain.delete", .of (Keychain.delete item) unit),
  ("keychain.clear", .of (Keychain.clear "org.example.test") unit),
  ("keychain.get.context", .of (Keychain.get seed (context := some kept)) fun b => Json.mkObj [("bytes", optJson (b.map (Json.str ∘ hexOf)))]),
  ("keychain.get.presence", .of (Keychain.get seed) fun b => Json.mkObj [("bytes", optJson (b.map (Json.str ∘ hexOf)))]),
  ("keychain.getText.context", .of (Keychain.getText seed (context := some kept)) fun t => Json.mkObj [("text", optJson (t.map Json.str))]),
  ("keychain.add.presence", .of (Keychain.add seed (ByteArray.mk #[1])) addedJson),
  ("keychain.add.presence.sync", .of (Keychain.add { seed with synchronizable := true } (ByteArray.mk #[1])) addedJson),
  ("keychain.addApplied", .of (Keychain.addApplied seed (ByteArray.mk #[1])) fun (a, access) =>
    Json.mkObj [("added", addedJson a), ("access", Json.str access.name)]),
  ("keychain.set.presence", .of (Keychain.set seed (ByteArray.mk #[0, 255])) unit),
  -- `protect` asks for the person's presence whatever the item says
  ("keychain.protect", .of (Keychain.protect item) fun changed => Json.mkObj [("changed", Json.bool changed)]),
  ("keychain.attributes", .of (Keychain.attributes item) fun a => optJson (a.map fun a =>
    Json.mkObj [("accessible", optJson (a.accessible.map Json.str)), ("userPresence", Json.bool a.userPresence),
                ("synchronizable", Json.bool a.synchronizable)])),
  ("http.get", .of (Http.get { url := "https://example.com/a", maxBytes := 100, timeout := some 5, accept := some "application/json",
                               socks := some ("127.0.0.1", 9050) })
    fun r => Json.mkObj [("status", toJson r.status), ("body", Json.str (hexOf r.body))]),
  ("http.get.plain", .of (Http.get { url := "https://example.com/" })
    fun r => Json.mkObj [("status", toJson r.status), ("body", Json.str (hexOf r.body))]),
  ("http.request", .of (Http.send ({ url := "https://example.com/api/login", httpMethod := "POST", headers := [("Content-Type", "application/json")], body := some "{}".toUTF8 } : Http.SendRequest))
    fun r => Json.mkObj [("status", toJson r.status), ("body", Json.str (hexOf r.body))]),
  ("pick.files", .of (Pick.files 3) fun c => Json.mkObj [("files", toJson (c.files.map fun f => (f.name, f.type, f.bytes))), ("failed", toJson c.failed)]),
  ("pick.photos", .of (Pick.photos (largest := some 2048)) fun c => Json.mkObj [("files", toJson (c.files.map fun f => (f.name, f.type, f.bytes))), ("failed", toJson c.failed)]),
  ("calendar.add", .of (Calendar.add { title := "Walk", start := 1797336000, finish := 1797339600, zone := some "Europe/Berlin", rule := some "FREQ=WEEKLY" }) fun a =>
    Json.mkObj [("saved", Json.bool a.saved), ("ruleLeftOut", Json.bool a.ruleLeftOut)]),
  ("cloudkit.account", .of (CloudKit.account (some "iCloud.org.example.app")) fun a =>
    let status := match a.status with
      | .available => "available" | .noAccount => "noAccount" | .restricted => "restricted"
      | .couldNotDetermine => "couldNotDetermine" | .temporarilyUnavailable => "temporarilyUnavailable"
    Json.mkObj [("status", Json.str status), ("user", optJson (a.user.map Json.str))]),
  ("cloudkit.query", .of (CloudKit.query { type := "Note", equals := [("network", .str "signet")], sortBy := some "savedAt",
                                           ascending := false, keys := some ["network", "savedAt"], limit := some 500 })
    fun q => Json.mkObj [("records", Json.arr (q.records.map recordJson)), ("more", Json.bool q.more)]),
  ("cloudkit.save", .of (CloudKit.save { type := "Note", name := "n1", fields := [("network", .str "signet"), ("savedAt", .date 1.5)],
                                         asset := some (ByteArray.mk #[1, 2]), assetField := some "payload" }) recordJson),
  ("cloudkit.load", .of (CloudKit.load "n1" (maxBytes := some 1024) (assetField := some "payload"))
    fun (r, a) => Json.mkObj [("record", recordJson r), ("asset", optJson (a.map (Json.str ∘ hexOf)))]),
  ("cloudkit.loadMany", .of (CloudKit.loadMany #["n1", "n2", "n3"] (files := true) (maxBytes := some 1024)) fun m =>
    Json.mkObj [("directory", optJson (m.directory.map Json.str)),
      ("records", Json.arr (m.records.map fun (name, l) => match l with
        | .record r asset file => Json.mkObj [("name", name), ("record", recordJson r), ("asset", optJson (asset.map (Json.str ∘ hexOf))), ("file", optJson (file.map Json.str))]
        | .failed e => Json.mkObj [("name", name), ("error", e.name), ("kind", e.kind.name), ("retryAfter", optJson (CloudKit.Error.retryAfter? e |>.map toJson))]))]),
  ("cloudkit.loadMany.hex", .of (CloudKit.loadMany #["n1"]) fun m =>
    Json.arr (m.records.map fun (name, l) => match l with
      | .record _ asset _ => Json.mkObj [("name", name), ("asset", optJson (asset.map (Json.str ∘ hexOf)))]
      | .failed e => Json.mkObj [("name", name), ("error", e.name)])),
  ("cloudkit.delete", .of (CloudKit.delete "n1") unit),
  ("ble.state", .of Bluetooth.state fun s => Json.str (match s with
    | .poweredOn => "poweredOn" | .poweredOff => "poweredOff" | .unauthorized => "unauthorized"
    | .unsupported => "unsupported" | .resetting => "resetting" | .unknown => "unknown")),
  ("ble.scan", .of (Bluetooth.scan ["13D63400-2C97-0004-0000-4C6564676572"] (some 4))
    fun ds => Json.arr (ds.map fun d => Json.mkObj ([("id", Json.str d.id)] ++ (d.name.map fun n => [("name", Json.str n)]).getD [] ++
      (d.rssi.map fun r => [("rssi", toJson r)]).getD []))),
  ("ble.connect", .of (Bluetooth.connect ["13D63400-2C97-0004-0000-4C6564676572"] (some 45))
    fun c => Json.mkObj ([("id", Json.str c.id)] ++ (c.name.map fun n => [("name", Json.str n)]).getD [] ++
      [("service", Json.str c.service), ("characteristics", Json.arr (c.characteristics.map Json.str))])),
  ("ble.subscribe", .of (Bluetooth.subscribe "p1" "c1" (some 90)) unit),
  ("ble.write", .of (Bluetooth.write "p1" "c2" (ByteArray.mk #[8, 0]) (timeout := some 15)) unit),
  ("ble.read", .of (Bluetooth.read "p1" "c1" (some 30)) (Json.str ∘ hexOf)),
  ("ble.close", .of (Bluetooth.close "p1") unit),
  ("push.register", .of Push.register fun t => Json.mkObj [("hex", Json.str t.hex), ("environment", Json.str t.environment.name)]),
  ("push.unregister", .of Push.unregister unit),
  ("push.permission", .of Push.permission fun p => Json.mkObj [("status", Json.str p.name), ("shows", Json.bool p.shows)]),
  ("push.ask", .of (Push.ask (badge := false)) Json.bool),
  ("push.complete", .of (Push.complete 7 .newData) Json.bool),
  ("key.create", .of (Key.create "device-id" (service := some "org.example.app") (access := .userPresence) (hardware := .preferred)) keyInfoJson),
  ("key.create.ed25519", .of (Key.create "sign-ed" (service := some "org.example.app") (alg := .ed25519)) keyInfoJson),
  ("key.publicKey", .of (Key.publicKey "device-id" (service := some "org.example.app")) (Json.str ∘ hexOf)),
  ("key.agree", .of (Key.agree "device-id" samplePeer65 (service := some "org.example.app") (context := some kept)) (Json.str ∘ hexOf)),
  ("key.agree.x25519", .of (Key.agree "kex-x" samplePub32 (service := some "org.example.app") (alg := .x25519)) (Json.str ∘ hexOf)),
  ("key.sign.message", .of (Key.sign "device-id" (.message "hello".toUTF8) (service := some "org.example.app")) (Json.str ∘ hexOf)),
  ("key.sign.digest32", .of (Key.sign "device-id" (.digest32 sampleDigest32) (service := some "org.example.app") (context := some kept)) (Json.str ∘ hexOf)),
  ("key.delete", .of (Key.delete "device-id" (service := some "org.example.app")) unit),
  ("key.info", .of (Key.info "device-id" (service := some "org.example.app")) fun i? =>
    Json.mkObj [("exists", i?.isSome), ("info", optJson (i?.map keyInfoJson))]),
  ("enclave.seal", .of (Enclave.seal "vault-wrap" (ByteArray.mk #[0xde, 0xad, 0xbe, 0xef]) (service := some "org.example.app") (aad := some (ByteArray.mk #[0x01, 0x02])) (access := .userPresence) (context := some kept)) fun s =>
    Json.mkObj [("blob", Json.str (hexOf s.blob)), ("backed", Json.str s.backed.name)]),
  ("enclave.unseal", .of (Enclave.unseal "vault-wrap" (ByteArray.mk #[0xca, 0xfe]) (service := some "org.example.app") (aad := some (ByteArray.mk #[0x01, 0x02])) (context := some kept)) fun u =>
    Json.mkObj [("plaintext", Json.str (hexOf u.plaintext)), ("backed", Json.str u.backed.name)]),
  ("random.bytes", .of (Random.bytes 4) (Json.str ∘ hexOf)) ]

def errorMatches (want : Json) (e : Error) : Bool :=
  let field (k : String) (have_ : Json) : Bool := match want.getObjVal? k with
    | .ok v => same v have_
    | .error _ => true
  field "kind" (Json.str e.kind.name) && field "name" (Json.str e.name) &&
    field "code" (optJson (e.code.map toJson)) && field "domain" (optJson (e.domain.map Json.str))

def fixtures (path : String) : IO Unit := do
  let doc ← match Json.parse (← IO.FS.readFile path) with
    | .ok j => pure j
    | .error e => throw (IO.userError s!"{path}: {e}")
  let some (.arr all) := (doc.getObjVal? "cases").toOption | throw (IO.userError s!"{path}: no cases")
  let offered := LeanNativeShell.capabilities.map (·.name)
  let mut used : List String := []
  for c in all do
    let name := (c.getObjValAs? String "name").toOption.getD "?"
    let reqName := (c.getObjValAs? String "request").toOption.getD ""
    let some r := cases.lookup reqName | check name false s!"no request {reqName}"; continue
    used := reqName :: used
    if let .ok cap := c.getObjValAs? String "capability" then
      check s!"{name}: capability" (cap == r.capability && offered.contains cap) s!"{r.capability}, offered {offered.contains cap}"
    if let .ok args := c.getObjVal? "args" then
      check s!"{name}: arguments" (same args r.args) r.args.compress
    let reply := (c.getObjVal? "reply").toOption.getD .null
    let expect := (c.getObjVal? "expect").toOption.getD .null
    match r.read reply, expect.getObjVal? "ok", expect.getObjVal? "error" with
    | .ok got, .ok want, _ => check name (same got want) s!"got {got.compress}"
    | .error e, _, .ok want =>
      let retry := match expect.getObjVal? "retryAfter" with
        | .ok v => same v (optJson (CloudKit.Error.retryAfter? e |>.map toJson))
        | .error _ => true
      check name (errorMatches want e && e.capability == r.capability && e.reply == reply && retry) (toString e)
    | .ok got, _, _ => check name false s!"expected an error, got {got.compress}"
    | .error e, _, _ => check name false s!"expected a result, got {e}"
  -- every request built here has a fixture, and every one the shell offers is named by a capability of the shell
  check "every request has a fixture" (cases.all fun (n, _) => used.contains n)
  check "every request is a capability the shell offers" (cases.all fun (_, r) => offered.contains r.capability)

/-- A fake shell: answers each `ask` with `respond name args`, and records what was asked. -/
def fakeShell (respond : String → Json → Json) : IO (Effects Unit × IO.Ref (Array (String × Json))) := do
  let asked ← IO.mkRef #[]
  let fx : Effects Unit :=
    { post := fun _ => pure ()
      cap := fun name args k => do asked.modify (·.push (name, args)); discard <| pure (k (respond name args))
      ask := fun name args => do asked.modify (·.push (name, args)); pure (.pure (respond name args)) }
  return (fx, asked)

def endToEnd : IO Unit := do
  -- a call reaches the shell with its capability and arguments, and its answer is read
  let (fx, asked) ← fakeShell fun
    | "keychain.add", _ => Json.mkObj [("ok", false), ("status", (-25299 : Int)), ("exists", true)]
    | name, _ => Json.mkObj [("error", Json.str s!"unknown capability {name}")]
  let r ← (Keychain.add item (ByteArray.mk #[7])).call fx
  check "call: asked once, as built" ((← asked.get) == #[("keychain.add", (Keychain.add item (ByteArray.mk #[7])).args)])
  check "call: an existing item is reported, not replaced" (r matches .ok .alreadyExists)
  -- a capability the shell does not have
  match ← (Bluetooth.state).call fx with
  | .error e => check "call: an unknown capability is unsupported" (e.kind == .unsupported && e.capability == "ble.state")
  | .ok _ => check "call: an unknown capability is unsupported" false
  -- an app's cleanup after a failure: connect succeeds, subscribe is refused, the connection is closed
  let (fx, asked) ← fakeShell fun
    | "ble.connect", _ => Json.mkObj [("ok", true), ("id", "p1"), ("service", "s"), ("characteristics", Json.arr #["n", "w"])]
    | "ble.subscribe", _ => Json.mkObj [("ok", false), ("error", "unauthorized")]
    | "ble.close", _ => Json.mkObj [("ok", true)]
    | _, _ => Json.mkObj [("error", "?")]
  let opened : IO (Result Bluetooth.Connection) := do
    match ← (Bluetooth.connect ["s"]).call fx with
    | .error e => pure (.error e)
    | .ok c =>
      match ← (Bluetooth.subscribe c.id "n").call fx with
      | .ok () => pure (.ok c)
      | .error e => discard <| (Bluetooth.close c.id).call fx; pure (.error e)
  let r ← opened
  check "cleanup: a refused subscribe is denied, and the connection closed"
    ((match r with | .error e => e.kind == .denied && e.name == "unauthorized" | .ok _ => false) &&
     (← asked.get).map (·.1) == #["ble.connect", "ble.subscribe", "ble.close"])
  -- an asynchronous request: the answer comes through the task, a cancellation stays a cancellation
  let (fx, _) ← fakeShell fun _ _ => Json.mkObj [("ok", false), ("error", "Canceled."), ("name", "userCancel"), ("code", (-2 : Int))]
  let t ← (Auth.authenticate "x").run fx
  match ← IO.wait t with
  | .error e => check "request: a cancelled authentication is not a denial" (e.kind == .cancelled && e.code == some (-2))
  | .ok _ => check "request: a cancelled authentication is not a denial" false

/-- The push events an app reads from `App.system`, as the shell posts them (`LeanNativeShell.Push`), and the
shell's bookkeeping of notices received. -/
def pushEvents : IO Unit := do
  let payload := Json.mkObj [("aps", Json.mkObj [("content-available", (1 : Nat))]), ("id", "m1")]
  check "push: a notice received, as the shell posts it" (match Push.event? (LeanNativeShell.PendingNotices.event 3 "background" payload) with
    | some (.received 3 "background" p) => p == payload
    | _ => false)
  check "push: the shell about to answer for the app" (match Push.event? (Json.mkObj [("pushExpired", Json.mkObj [("tag", (3 : Nat))])]) with
    | some (.expired 3) => true
    | _ => false)
  check "push: a notice arriving in front" (match Push.event? (Json.mkObj [("pushPresented", Json.mkObj [("payload", payload)])]) with
    | some (.presented p) => p == payload
    | _ => false)
  check "push: a notice tapped" (match Push.event? (Json.mkObj [("pushOpened", Json.mkObj [("payload", payload)])]) with
    | some (.opened p) => p == payload
    | _ => false)
  check "push: a notice without a tag is no event, and another system event is none" (
    (Push.event? (Json.mkObj [("push", Json.mkObj [("state", "active")])])).isNone &&
    (Push.event? (Json.mkObj [("scene", "active")])).isNone)
  -- each notice has its own tag, and iOS is answered once for each: by the app, or by the shell when the
  -- time is up, never both
  let (s1, t1) := ({} : LeanNativeShell.PendingNotices).received
  let (s2, t2) := s1.received
  check "push: each notice its own tag" (t1 == 1 && t2 == 2)
  let (s3, first) := s2.finish t1
  check "push: answered once, and the other notice still waits" (first && !(s3.finish t1).2 && (s3.finish t2).2)
  check "push: a tag never given is not pending" (!(s2.finish 9).2)

def edgeCases : IO Unit := do
  -- optInt accepts integral floats and rejects fractional ones
  check "optInt: accepts 1.0" (match optInt (Json.mkObj [("n", Json.num ⟨10, 1⟩)]) "n" with | .ok (some 1) => true | _ => false)
  check "optInt: accepts -2.0" (match optInt (Json.mkObj [("n", Json.num ⟨-20, 1⟩)]) "n" with | .ok (some (-2)) => true | _ => false)
  check "optInt: rejects 1.5" (match optInt (Json.mkObj [("n", Json.num ⟨15, 1⟩)]) "n" with | .error e => e.kind == .malformed | _ => false)
  -- Push.unregister & Push.complete preserve error when ok: false
  check "push.unregister: ok:false with error is failure"
    (match Push.unregister.read (Json.mkObj [("ok", false), ("error", "failed"), ("code", (1 : Int))]) with
     | .error e => e.kind == .failed && e.name == "failed" | _ => false)
  check "push.complete: notPending answers false"
    (match (Push.complete 1).read (Json.mkObj [("ok", false), ("error", "notPending")]) with | .ok false => true | _ => false)
  check "push.complete: ok:false with other error fails"
    (match (Push.complete 1).read (Json.mkObj [("ok", false), ("error", "missingEntitlement")]) with
     | .error e => e.kind == .unsupported && e.name == "missingEntitlement" | _ => false)
  -- Keychain.getText distinguishes missing value key from value: null
  check "keychain.getText: missing value is malformed"
    (match (Keychain.getText item).read (Json.mkObj [("status", (0 : Int))]) with
     | .error e => e.kind == .malformed | _ => false)
  check "keychain.getText: null value is notText"
    (match (Keychain.getText item).read (Json.mkObj [("value", Json.null), ("status", (0 : Int))]) with
     | .error e => e.kind == .failed && e.name == "notText" | _ => false)
  -- duplicate headers are merged cleanly in http.request
  let dupReq := ({ url := "https://example.com", headers := [("X-Test", "a"), ("x-test", "b")] } : Http.SendRequest)
  check "http.request: duplicate headers merged"
    ((dupReq.args.getObjVal? "headers").toOption.bind (·.getObjValAs? String "X-Test" |>.toOption) == some "a, b")
  -- Key.Alg and Key.Backed round-trips
  check "key.alg: round-trip for all algorithms"
    ([Key.Alg.p256, .ed25519, .x25519, .mlKem768, .mlDsa65].all fun a => Key.Alg.ofName? a.name == some a)
  check "key.backed: round-trip and isHardware"
    ([Key.Backed.secureEnclave, .strongbox, .keymint, .el2Vault, .software].all (fun b => Key.Backed.ofName? b.name == some b)
     && Key.Backed.secureEnclave.isHardware && Key.Backed.strongbox.isHardware
     && Key.Backed.keymint.isHardware && Key.Backed.el2Vault.isHardware && !Key.Backed.software.isHardware)
  -- Key.Alg public key encoding checks (including future PQC key sizes)
  check "key.alg: publicKey size checks"
    (Key.Alg.p256.isValidPublicKey samplePub65
     && !Key.Alg.p256.isValidPublicKey (ByteArray.mk (Array.replicate 65 0x02))
     && Key.Alg.ed25519.isValidPublicKey samplePub32
     && Key.Alg.x25519.isValidPublicKey samplePub32
     && Key.Alg.mlKem768.isValidPublicKey (ByteArray.mk (Array.replicate 1184 0x05))
     && Key.Alg.mlDsa65.isValidPublicKey (ByteArray.mk (Array.replicate 1952 0x06)))
  -- Key.agree rejects signing-only alg; Key.sign rejects agreement-only alg
  check "key.agree: rejects ed25519"
    (match (Key.agree "k" samplePub32 (alg := .ed25519)).read
        (Json.mkObj [("ok", true), ("alg", "ed25519"), ("sharedSecret", hexOf sampleDigest32)]) with
     | .error e => e.kind == .malformed | _ => false)
  check "key.sign: rejects x25519"
    (match (Key.sign "k" (.message "hi".toUTF8) (alg := .x25519)).read
        (Json.mkObj [("ok", true), ("alg", "x25519"), ("signature", hexOf (sampleDigest32 ++ sampleDigest32))]) with
     | .error e => e.kind == .malformed | _ => false)
  -- key.publicKey rejects alg mismatch and wrong SEC1 prefix
  check "key.publicKey: rejects alg mismatch"
    (match (Key.publicKey "k" (alg := .p256)).read
        (Json.mkObj [("ok", true), ("alg", "ed25519"), ("publicKey", hexOf samplePub32)]) with
     | .error e => e.kind == .malformed | _ => false)
  -- enclave.seal rejects empty blob and unknown backed
  check "enclave.seal: rejects empty blob"
    (match (Enclave.seal "k" (ByteArray.mk #[1])).read
        (Json.mkObj [("ok", true), ("blob", ""), ("backed", "secureEnclave")]) with
     | .error e => e.kind == .malformed | _ => false)
  check "enclave.unseal: rejects unknown backed"
    (match (Enclave.unseal "k" (ByteArray.mk #[1])).read
        (Json.mkObj [("ok", true), ("plaintext", "01"), ("backed", "tpm2")]) with
     | .error e => e.kind == .malformed | _ => false)
  -- random.bytes fails closed on unsupported
  check "random.bytes: unsupported fails closed"
    (match (Random.bytes 32).read
        (Json.mkObj [("ok", false), ("error", "unsupported"), ("kind", "unsupported")]) with
     | .error e => e.kind == .unsupported && e.name == "unsupported" | _ => false)

def main (args : List String) : IO UInt32 := do
  fixtures (args.headD "LeanNativeTest/fixtures/clients.json")
  endToEnd
  pushEvents
  edgeCases
  let n ← failures.get
  IO.println (if n == 0 then "clients: all passed" else s!"clients: {n} failed")
  return if n == 0 then 0 else 1
