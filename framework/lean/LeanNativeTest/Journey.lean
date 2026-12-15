import LeanNative.Journey

/-! # Journey v2 Test Suite

Exercises all 10+1 wire ops via JSON round-trips and an injectable stand-in `DriverBackend`,
`ValueSlot` and `StringKey`, `parseKey`, `Rect.parse`, `configureWith` host-simctl hook,
`Scope.rowKey` auditing in `trace.md`, and all 5 planted-defect negative tests:
1. hollow phase rejected by `RunTrace.validate`
2. occluded control rejected by `auditVisual`
3. `fg == bg` low contrast rejected by `auditVisual`
4. duplicate button rejected by `act` (strict `count == 1`)
5. `Scope.rowKey` on static control rejected -/

open Lean LeanNative LeanNative.Journey

private def assertTrue (name : String) (ok : Bool) (detail : String := "") : IO Unit := do
  if !ok then
    throw (IO.userError s!"FAIL [{name}]{if detail.isEmpty then "" else s!": {detail}"}")

private def assertEq [BEq α] [Repr α] (name : String) (actual expected : α) : IO Unit := do
  if actual != expected then
    throw (IO.userError s!"FAIL [{name}]: got {repr actual}, expected {repr expected}")

private def assertContains (name haystack needle : String) : IO Unit := do
  unless haystack.contains needle do
    throw (IO.userError s!"FAIL [{name}]: expected {repr haystack} to contain {repr needle}")

private def expectThrows (name : String) (action : IO α) (expectedSubstr : String) : IO Unit := do
  let res ← action.toBaseIO
  match res with
  | .ok _ => throw (IO.userError s!"FAIL [{name}]: expected error containing {repr expectedSubstr}, but succeeded")
  | .error e =>
    let msg := toString e
    unless msg.contains expectedSubstr do
      throw (IO.userError s!"FAIL [{name}]: error {repr msg} does not contain {repr expectedSubstr}")

private structure FakeState where
  frameId : Nat := 1
  hashSeq : Nat := 1
  count : Nat := 0
  name : String := ""
  toggleOn : Bool := false
  priority : String := "Low"
  launchedEnv : Option (List (String × String)) := none
  ops : Array String := #[]
  configured : Array ConfigureOpts := #[]
  lifecycles : Array LifecycleAction := #[]
  logs : Array String := #[]
  fails : Array String := #[]
  ended : Bool := false
  blankNext : Bool := false
  duplicateButtons : Bool := false
  plantedIssues : List VisualIssue := []
  lastActFrameId : Option Nat := none
  lastActOffset : Option Point := none
  lastActKind : Option String := none

private def fakeHash (n : Nat) : String := s!"hash-{n}"

private def mkSnapshot (st : FakeState) : Snapshot :=
  let dup := if st.duplicateButtons then
    [{ handle := "btn-add-dup", parent := some "scr", role := .button, label := "Add",
       frame := { x := 20, y := 260, width := 80, height := 44 }, clipFrame := { x := 0, y := 0, width := 390, height := 844 },
       actions := [.tap] }]
    else []
  {
    frameId := st.frameId
    viewport := { x := 0, y := 0, width := 390, height := 844 }
    safeArea := { x := 0, y := 47, width := 390, height := 763 }
    frameHash := fakeHash st.hashSeq
    nodes := [
      { handle := "scr", role := .screen, label := "Home",
        frame := { x := 0, y := 0, width := 390, height := 844 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 } },
      { handle := "lbl-count", parent := some "scr", role := .labeled, label := "Count",
        value := s!"{st.count}",
        frame := { x := 20, y := 80, width := 200, height := 30 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 } },
      { handle := "lbl-sats", parent := some "scr", role := .labeled, label := "Balance",
        value := "10,000,000 sats",
        frame := { x := 20, y := 115, width := 260, height := 30 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 } },
      { handle := "txt-hello", parent := some "scr", role := .text, label := "Hello",
        frame := { x := 20, y := 150, width := 100, height := 24 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 } },
      { handle := "txt-hola", parent := some "scr", role := .text, label := "Hola",
        frame := { x := 20, y := 175, width := 100, height := 24 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 } },
      { handle := "fld-name", parent := some "scr", role := .field, label := "",
        value := st.name, placeholder := some "Name",
        state := { enabled := true, focused := true },
        frame := { x := 20, y := 205, width := 300, height := 40 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 },
        actions := [.tap, .focus, .type] },
      { handle := "btn-add", parent := some "scr", role := .button, label := "Add",
        frame := { x := 20, y := 255, width := 80, height := 44 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 },
        actions := [.tap, .press] },
      { handle := "btn-disabled", parent := some "scr", role := .button, label := "Clear",
        state := { enabled := false },
        frame := { x := 120, y := 255, width := 80, height := 44 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 },
        actions := [.tap] },
      { handle := "tgl-air", parent := some "scr", role := .toggle, label := "Airplane Mode",
        value := if st.toggleOn then "1" else "0",
        state := { enabled := true, selected := st.toggleOn },
        frame := { x := 20, y := 310, width := 350, height := 44 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 },
        actions := [.toggle] },
      { handle := "pck-fee", parent := some "scr", role := .picker, label := "Fee priority",
        value := st.priority,
        frame := { x := 20, y := 360, width := 350, height := 44 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 },
        actions := [.select] },
      { handle := "txt-zw", parent := some "scr", role := .text, label := "Ready\u200BNow",
        frame := { x := 20, y := 410, width := 200, height := 24 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 } },
      { handle := "row-1", parent := some "scr", role := .row, label := "Payment",
        rowKey := some "payment:tx123",
        frame := { x := 0, y := 450, width := 390, height := 60 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 },
        actions := [.tap, .swipeLeading, .swipeTrailing, .contextMenu] },
      { handle := "row-1-bump", parent := some "row-1", role := .button, label := "Bump fee",
        frame := { x := 280, y := 460, width := 90, height := 40 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 },
        actions := [.tap] },
      { handle := "row-2", parent := some "scr", role := .row, label := "Payment",
        rowKey := some "payment:tx456",
        frame := { x := 0, y := 510, width := 390, height := 60 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 },
        actions := [.tap] },
      { handle := "row-2-bump", parent := some "row-2", role := .button, label := "Bump fee",
        frame := { x := 280, y := 520, width := 90, height := 40 },
        clipFrame := { x := 0, y := 0, width := 390, height := 844 },
        actions := [.tap] }
    ] ++ dup
  }

private def mkFakeBackend (ref : IO.Ref FakeState) : DriverBackend where
  launch env := ref.modify fun s => { s with
    launchedEnv := some env
    frameId := 1
    hashSeq := 1
    ops := s.ops.push "launch"
  }
  snapshot _ := do
    ref.modify fun s => { s with ops := s.ops.push "snapshot" }
    return mkSnapshot (← ref.get)
  act frameId target kind _ := do
    let st ← ref.get
    if let some fid := frameId then
      unless fid == st.frameId do
        throw (IO.userError s!"stale frameId: expected {st.frameId}, got {fid}")
    let snap := mkSnapshot st
    let hit ← match target with
      | some t =>
        let node ← IO.ofExcept (snap.resolve t)
        pure { x := node.frame.x + node.frame.width / 2, y := node.frame.y + node.frame.height / 2 }
      | none => pure { x := 0, y := 0 }
    let beforeHash := snap.frameHash
    let mut next := { st with
      frameId := st.frameId + 1
      hashSeq := st.hashSeq + 1
      ops := st.ops.push "act"
      lastActFrameId := frameId
      lastActKind := some kind.name
    }
    match kind with
    | .tap times => next := { next with count := next.count + times }
    | .press _ off => next := { next with count := next.count + 1, lastActOffset := off }
    | .type txt => next := { next with name := txt }
    | .toggle on => next := { next with toggleOn := on }
    | .choose opt => next := { next with priority := opt }
    | .key _ _ => next := { next with count := next.count + 1 }
    | .drag .. | .scroll | .swipeLeading | .swipeTrailing | .contextMenu _ => pure ()
    ref.set next
    return { frameId := next.frameId, hitPoint := hit, beforeHash, afterHash := fakeHash next.hashSeq }
  waitIdle _ := do
    ref.modify fun s => { s with ops := s.ops.push "waitIdle" }
    let st ← ref.get
    return (st.frameId, fakeHash st.hashSeq)
  pixels _ saveTo prevHash := do
    ref.modify fun s => { s with ops := s.ops.push "pixels" }
    let st ← ref.get
    let h := fakeHash st.hashSeq
    let pct := if prevHash == some h then 0.0 else 12.5
    return {
      frameId := st.frameId
      width := 390
      height := 844
      sha256 := h
      blank := st.blankNext
      changedPct := pct
      pngPath := saveTo
    }
  auditVisual _ := do
    ref.modify fun s => { s with ops := s.ops.push "auditVisual" }
    let st ← ref.get
    return (st.frameId, st.plantedIssues)
  configure opts := do
    ref.modify fun s => { s with ops := s.ops.push "configure", configured := s.configured.push opts }
    return some "configured"
  lifecycle action := ref.modify fun s => { s with ops := s.ops.push "lifecycle", lifecycles := s.lifecycles.push action }
  log msg := ref.modify fun s => { s with ops := s.ops.push "log", logs := s.logs.push msg }
  fail msg := ref.modify fun s => { s with ops := s.ops.push "fail", fails := s.fails.push msg }
  endSession := ref.modify fun s => { s with ops := s.ops.push "end", ended := true }

private def isErr : Except ε α → Bool
  | .error _ => true
  | .ok _ => false

private def testRectAndKey : IO Unit := do
  let r := Rect.parse "{{12.5, -3}, {300, 1e2}}"
  assertEq "Rect.parse valid" r (some { x := 12.5, y := -3, width := 300, height := 100 })
  assertEq "Rect.parse invalid" (Rect.parse "not a rect") none
  assertEq "parseKey plain" (parseKey "k").toOption (some ("k", []))
  assertEq "parseKey named" (parseKey "Return").toOption (some ("return", []))
  assertEq "parseKey mods" (parseKey "cmd+shift+n").toOption (some ("n", ["cmd", "shift"]))
  assertEq "parseKey plus" (parseKey "cmd++").toOption (some ("+", ["cmd"]))
  assertTrue "parseKey bad mod" (isErr (parseKey "hyper+k"))
  assertTrue "parseKey bad key" (isErr (parseKey "cmd+bogus"))
  assertEq "digits" (digits "1,000,000 sats") (some 1000000)
  assertEq "digits none" (digits "no digits") none

private def testWireCodecs : IO Unit := do
  let reqs : List WireRequest := [
    .launch [("FOO", "bar")],
    .snapshot true,
    .act (some 7) (some (Target.button "Bump fee" (.rowKey "payment" "tx123"))) (.tap 2) 15000,
    .act none none (.key "k" ["cmd"]) 5000,
    .act (some 8) (some (Target.button "Add")) (.press 1.5 (some { x := 10, y := 12 })) 15000,
    .act (some 8) (some (Target.text "Swipe")) (.drag 0 400) 15000,
    .act (some 8) (some (Target.field "Name")) (.type "Ada") 15000,
    .act (some 8) (some (Target.toggle "Airplane Mode")) (.toggle true) 15000,
    .act (some 8) (some (Target.picker "Fee priority")) (.choose "High") 15000,
    .act (some 8) (some (Target.button "Forget")) .scroll 15000,
    .act (some 8) (some (Target.row "" (.rowKey "payment" "tx123"))) .swipeLeading 15000,
    .act (some 8) (some (Target.row "" (.rowKey "payment" "tx123"))) .swipeTrailing 15000,
    .act (some 8) (some (Target.row "" (.rowKey "payment" "tx123"))) (.contextMenu "Copy") 15000,
    .waitIdle 4000,
    .pixels (some { x := 0, y := 0, width := 100, height := 100 }) (some "/tmp/a.png") (some "abc"),
    .auditVisual { safeTop := 47, safeBottom := 34, minContrastX10 := 45 },
    .configure { appearance := some "dark", textScale := some 1.2, locale := some "en" },
    .lifecycle .background,
    .lifecycle .foreground,
    .lifecycle .lock,
    .lifecycle .powerBtn,
    .lifecycle .terminate,
    .log "hello",
    .fail "boom",
    .endSession
  ]
  for req in reqs do
    let encoded := (toJson req).compress
    let decoded ← IO.ofExcept (Json.parse encoded >>= fromJson? (α := WireRequest))
    assertEq s!"WireRequest roundtrip {req.opName}" decoded req
  -- Confirm AuditRules default minContrastX10 is 25 (2.5:1) when omitted.
  assertEq "AuditRules default minContrastX10" ({} : AuditRules).minContrastX10 25
  let defaultRules ← IO.ofExcept (Json.parse "{}" >>= fromJson? (α := AuditRules))
  assertEq "AuditRules JSON default minContrastX10" defaultRules.minContrastX10 25
  -- Confirm Target JSON has no general "id" field.
  let tj := toJson (Target.button "Add" (.inside (.inScreen "Home") (.nth 0 (.inRowContaining "Payment"))))
  assertTrue "Target has no id key" (isErr (tj.getObjVal? "id"))
  -- Confirm Snapshot, ActResult, PixelStats, VisualIssue roundtrips.
  let snap := mkSnapshot {}
  assertEq "Snapshot roundtrip" (← IO.ofExcept (Json.parse (toJson snap).compress >>= fromJson? (α := Snapshot))) snap
  let ar : ActResult := { frameId := 3, hitPoint := { x := 10, y := 20 }, beforeHash := "a", afterHash := "b" }
  assertEq "ActResult roundtrip" (← IO.ofExcept (Json.parse (toJson ar).compress >>= fromJson? (α := ActResult))) ar
  let ps : PixelStats := { frameId := 3, width := 390, height := 844, sha256 := "deadbeef", blank := false, changedPct := 4.5, pngPath := some "x.png" }
  assertEq "PixelStats roundtrip" (← IO.ofExcept (Json.parse (toJson ps).compress >>= fromJson? (α := PixelStats))) ps
  let vi : VisualIssue := { kind := "occluded", label := "SETTINGS >", detail := "covered by BOOT LOG", rect := { x := 1, y := 2, width := 3, height := 4 } }
  assertEq "VisualIssue roundtrip" (← IO.ofExcept (Json.parse (toJson vi).compress >>= fromJson? (α := VisualIssue))) vi

private def testAllOpsAndTrace : IO Unit := do
  let ref ← IO.mkRef {}
  let backend := mkFakeBackend ref
  let satsSlot : ValueSlot Nat := {
    label := "Balance"
    format := fun n => if n == 10000000 then "10,000,000 sats" else s!"{n} sats"
    parse? := digits
  }
  let helloKey := StringKey.ofTable "home.hello" "Hello" [("en", "Hello"), ("es", "Hola")]
  let j : LeanNative.Journey := {
    slug := "full-ops"
    run := do
      phase "boot" do
        launch [("FOO", "bar")]
        let _ ← waitIdle 1000
        expect (Target.labeled "Count") (within := 0)
        expectValue (Target.labeled "Count") "0" (within := 0)
        expectValueContains (Target.labeled "Balance") "000 sats" (within := 0)
        expectValuePrefix (Target.labeled "Balance") "10,000" (within := 0)
        expectSlot satsSlot 10000000 (within := 0)
        expectKey helloKey (within := 0)
        expect (Target.text "ReadyNow") (within := 0)
        expectAbsent (Target.button "Missing") (within := 0)
        expectEnabled (Target.button "Clear") false (within := 0)
        expectEnabled (Target.button "Add") true (within := 0)
      phase "interact" do
        tap (Target.button "Add") (times := 2)
        press (Target.button "Add") 0.5 (offset := some { x := 5, y := 6 })
        drag (Target.text "ReadyNow") 0 100
        enter (Target.field "Name") "Ada"
        setToggle (Target.toggle "Airplane Mode") true
        choose (Target.picker "Fee priority") "High"
        pressKey "cmd+k"
        scrollTo (Target.button "Add")
        swipeLeading (Target.row "" (.rowKey "payment" "tx123"))
        swipeTrailing (Target.row "" (.rowKey "payment" "tx123"))
        contextMenu (Target.row "" (.rowKey "payment" "tx123")) "Copy"
        tap (Target.button "Bump fee" (.rowKey "payment" "tx123"))
        let v ← readValue (Target.field "Name") (within := 0)
        expectEq "field value" v "Ada"
        expectBool (← focused (Target.field "Name")) "field focused"
        expectBool (← frame (Target.button "Add")).isSome "button frame"
        let got ← oracle (pure (2 + 1 + 1 + 1))
        oracleCheck "count-oracle" (← readValue (Target.labeled "Count") (within := 0)) s!"{got}"
      phase "visual-and-env" do
        configure { locale := some "es" }
        expectKey helloKey (within := 0)
        auditVisual {}
        let stats ← capture "home"
        expectBool (!stats.blank) "not blank"
        lifecycle .background
        lifecycle .foreground
        log "done"
      phase "intentional-empty" (allowEmpty := true) do
        pure ()
  }
  let (trace, taken, _) ← runJourney j backend (some "/tmp/shots")
  assertTrue "full-ops passed" trace.passed (trace.failure.getD "")
  assertEq "screenshots taken" taken #["home"]
  let st ← ref.get
  -- Verifies launch passed caller env verbatim (no LEAN_COV_* magic injected).
  assertEq "launch env verbatim" st.launchedEnv (some [("FOO", "bar")])
  assertEq "press offset passed" st.lastActOffset (some { x := 5, y := 6 })
  assertEq "lifecycles" st.lifecycles #[.background, .foreground]
  assertEq "logs" st.logs #["done"]
  -- Exercise fail + end directly against backend too.
  backend.fail "synthetic"
  backend.endSession
  let st2 ← ref.get
  assertTrue "fail recorded" (st2.fails == #["synthetic"])
  assertTrue "end recorded" st2.ended
  -- Confirm every op executed.
  for op in ["launch", "snapshot", "act", "waitIdle", "pixels", "auditVisual", "configure", "lifecycle", "log", "fail", "end"] do
    assertTrue s!"op {op} hit" (st2.ops.contains op)
  -- Confirm rowKey appears visibly in trace.md and trace.json.
  let md := renderMarkdown #[trace]
  assertContains "trace.md audited header" md "### Audited Row Keys"
  assertContains "trace.md rowKey visible" md "`payment:tx123`"
  assertContains "trace.md allowEmpty note" md "*(allowEmpty)*"
  let tj := (tracesToJson #[trace]).pretty
  assertContains "trace.json schemaVersion 2" tj "\"schemaVersion\": 2"
  assertContains "trace.json rowKeysUsed" tj "\"key\": \"tx123\""

private def testConfigureHostSimctl : IO Unit := do
  let calls ← IO.mkRef (#[] : Array (String × Array String))
  let ref ← IO.mkRef {}
  let s ← Session.mkForBackend (mkFakeBackend ref)
  let fakeRun : String → Array String → IO IO.Process.Output := fun cmd args => do
    calls.modify (·.push (cmd, args))
    return { exitCode := 0, stdout := "", stderr := "" }
  -- 1. UDID set + appearance: calls /usr/bin/xcrun simctl ui <udid> appearance dark, skips wire.
  (configureWith { appearance := some "dark" } (some "SIM-UDID-1") fakeRun).run s
  assertEq "simctl dark call" (← calls.get) #[("/usr/bin/xcrun", #["simctl", "ui", "SIM-UDID-1", "appearance", "dark"])]
  assertEq "no wire configure on appearance-only" (← ref.get).configured #[]
  -- 2. UDID set + appearance + locale: runs simctl AND forwards locale (appearance stripped) over wire.
  (configureWith { appearance := some "light", locale := some "es" } (some "SIM-UDID-1") fakeRun).run s
  assertEq "simctl light call count" (← calls.get).size 2
  assertEq "wire configure gets locale only" (← ref.get).configured #[{ appearance := none, locale := some "es" }]
  assertEq "session locale updated" (← s.locale.get) "es"
  -- 3. No UDID: sends wire configure directly.
  (configureWith { appearance := some "dark" } none fakeRun).run s
  assertEq "simctl skipped without UDID" (← calls.get).size 2
  assertEq "wire configure got appearance" (← ref.get).configured.back? (some { appearance := some "dark" })
  -- 4. Invalid appearance rejected.
  expectThrows "invalid appearance"
    ((configureWith { appearance := some "sepia" } (some "SIM-UDID-1") fakeRun).run s)
    "must be \"light\" or \"dark\""

private def testPlantedDefects : IO Unit := do
  -- Defect 1: hollow phase (empty, capture-only, and non-mutating act) rejected by RunTrace.validate.
  let emptyJourney : LeanNative.Journey := {
    slug := "hollow-empty"
    run := phase "nothing-checked" do
      pure ()
  }
  let (emptyTrace, _, _) ← runJourney emptyJourney (mkFakeBackend (← IO.mkRef {}))
  assertTrue "hollow empty phase fails" (!emptyTrace.passed)
  assertContains "hollow empty msg" (emptyTrace.failure.getD "") "hollow phase 'nothing-checked'"

  let captureOnlyJourney : LeanNative.Journey := {
    slug := "hollow-capture"
    run := phase "only-shot" do
      let _ ← capture "shot"
      pure ()
  }
  let (capTrace, _, _) ← runJourney captureOnlyJourney (mkFakeBackend (← IO.mkRef {}))
  assertTrue "capture-only phase fails" (!capTrace.passed)
  assertContains "capture-only msg" (capTrace.failure.getD "") "hollow phase 'only-shot'"

  let noChangeTrace : RunTrace := {
    slug := "hollow-noop-act"
    phases := #[{
      tag := "noop"
      events := #[.acted "noop" "tap" none { x := 0, y := 0 } "same" "same" 0]
    }]
  }
  assertTrue "noop act rejected by validate" (isErr noChangeTrace.validate)

  -- Defect 2: occluded control rejected by auditVisual.
  let occRef ← IO.mkRef {
    plantedIssues := [{
      kind := "occluded"
      label := "SETTINGS >"
      detail := "covered by BOOT LOG at center"
      rect := { x := 920, y := 294, width := 220, height := 84 }
    }]
  }
  let occJourney : LeanNative.Journey := {
    slug := "defect-occluded"
    run := phase "audit" do auditVisual {}
  }
  let (occTrace, _, _) ← runJourney occJourney (mkFakeBackend occRef)
  assertTrue "occluded fails" (!occTrace.passed)
  assertContains "occluded msg" (occTrace.failure.getD "") "occluded"

  -- Defect 3: fg == bg (1.0:1) fails under default AuditRules (minContrastX10 := 25),
  -- AND explicit strict { minContrastX10 := 45 } catches 3.0:1 while default 25 allows it.
  let mkContrastBackend (contrastX10 : Nat) : IO DriverBackend := do
    let base := mkFakeBackend (← IO.mkRef {})
    return { base with
      auditVisual := fun rules => do
        if rules.checkContrast && contrastX10 < rules.minContrastX10 then
          return (1, [{
            kind := "lowContrast"
            label := "Pay"
            detail := s!"contrast {contrastX10 / 10}.{contrastX10 % 10}:1 < {rules.minContrastX10 / 10}.{rules.minContrastX10 % 10}:1"
            rect := { x := 20, y := 100, width := 100, height := 44 }
          }])
        return (1, [])
    }
  let sameFgBgJourney : LeanNative.Journey := {
    slug := "defect-contrast-default"
    run := phase "audit" do auditVisual {}
  }
  let (sameTrace, _, _) ← runJourney sameFgBgJourney (← mkContrastBackend 10)
  assertTrue "fg==bg (1.0:1) fails default 25" (!sameTrace.passed)
  assertContains "fg==bg msg" (sameTrace.failure.getD "") "lowContrast"

  let stockUiKitJourney : LeanNative.Journey := {
    slug := "stock-uikit-contrast-30"
    run := phase "audit" do auditVisual {}
  }
  let (stockTrace, _, _) ← runJourney stockUiKitJourney (← mkContrastBackend 30)
  assertTrue "3.0:1 passes default 25" stockTrace.passed (stockTrace.failure.getD "")

  let strictWcagJourney : LeanNative.Journey := {
    slug := "defect-contrast-strict-45"
    run := phase "audit" do auditVisual { minContrastX10 := 45 }
  }
  let (strictTrace, _, _) ← runJourney strictWcagJourney (← mkContrastBackend 30)
  assertTrue "3.0:1 fails strict 45" (!strictTrace.passed)
  assertContains "strict 45 msg" (strictTrace.failure.getD "") "lowContrast"

  -- Defect 4: duplicate button rejected by act (strict count == 1).
  let dupRef ← IO.mkRef { duplicateButtons := true }
  let dupJourney : LeanNative.Journey := {
    slug := "defect-duplicate"
    run := phase "tap-dup" do tap (Target.button "Add")
  }
  let (dupTrace, _, _) ← runJourney dupJourney (mkFakeBackend dupRef)
  assertTrue "duplicate button fails" (!dupTrace.passed)
  assertContains "duplicate button msg" (dupTrace.failure.getD "") "ambiguous target (2 matches)"

  -- Defect 5: Scope.rowKey on static control rejected (both resolve/expect and act).
  let rkRef ← IO.mkRef {}
  let badStatic := Target.button "Add" (.rowKey "payment" "tx123")
  assertTrue "resolve rejects rowKey on static control"
    (match (mkSnapshot {}).resolve badStatic with
     | .error e => e.contains "Scope.rowKey" && e.contains "static control"
     | .ok _ => false)
  let rkActJourney : LeanNative.Journey := {
    slug := "defect-rowkey-static-act"
    run := phase "bad-rk" do tap badStatic
  }
  let (rkActTrace, _, _) ← runJourney rkActJourney (mkFakeBackend rkRef)
  assertTrue "act rejects rowKey on static control" (!rkActTrace.passed)
  assertContains "act rowKey msg" (rkActTrace.failure.getD "") "Scope.rowKey"
  let rkExpectJourney : LeanNative.Journey := {
    slug := "defect-rowkey-static-expect"
    run := phase "bad-rk-expect" do expect badStatic (within := 0)
  }
  let (rkExpectTrace, _, _) ← runJourney rkExpectJourney (mkFakeBackend rkRef)
  assertTrue "expect rejects rowKey on static control" (!rkExpectTrace.passed)
  assertContains "expect rowKey msg" (rkExpectTrace.failure.getD "") "Scope.rowKey"

  -- Extra: blank frame rejected by capture, stale frameId rejected by act, --spec-out rejected by main.
  let blankRef ← IO.mkRef { blankNext := true }
  let blankJourney : LeanNative.Journey := {
    slug := "defect-blank"
    run := phase "cap" do discard <| capture "blank-shot"
  }
  let (blankTrace, _, _) ← runJourney blankJourney (mkFakeBackend blankRef)
  assertTrue "blank frame rejected" (!blankTrace.passed)
  assertContains "blank frame msg" (blankTrace.failure.getD "") "blank"

  let staleRef ← IO.mkRef { frameId := 5 }
  let staleJourney : LeanNative.Journey := {
    slug := "defect-stale"
    run := phase "act-stale" do tap (Target.button "Add") (frameId? := some 2)
  }
  let (staleTrace, _, _) ← runJourney staleJourney (mkFakeBackend staleRef)
  assertTrue "stale frameId rejected" (!staleTrace.passed)
  assertContains "stale frameId msg" (staleTrace.failure.getD "") "stale frameId"

  let rc ← LeanNative.Journey.main [] ["--spec-out", "/tmp/nope.md", "/tmp/dir"]
  assertEq "--spec-out refused exit 2" rc 2

def main : IO Unit := do
  testRectAndKey
  testWireCodecs
  testAllOpsAndTrace
  testConfigureHostSimctl
  testPlantedDefects
  IO.println "journey-v2-test: all checks passed"
