module

public import LN.Test
import LN.UI
import Tests.BluetoothAuthView
import Tests.NativeDemoView

/-! Validation, wire roundtrip, and touch/dispatch checks for the ported `bluetooth-auth` and `native-demo` views. -/

namespace Tests

open LN LN.Test

private def findPlaces {msg : Type} (targetId : String) : Html msg → Option (List Nat)
  | .node _ id _ _ _ cs =>
    if id == some targetId then some []
    else go cs 0
where
  go : List (Html msg) → Nat → Option (List Nat)
    | [], _ => none
    | c :: cs, i =>
      match findPlaces targetId c with
      | some p => some (i :: p)
      | none => go cs (i + 1)

private def isIdOnly (e : Event) : Bool :=
  e.path.all fun | .id _ => true | .at _ => false

private def checkViewValidAndRoundtrip {msg : Type} (label : String) (v : Html msg) : IO Unit := do
  checkEq s!"{label}: fault?" (v.fault?.map Problem.message) none
  let w := v.toWire
  check (Tree.decode (σ := UI) w.encode == some w) s!"{label}: wire encode/decode did not roundtrip"

private def touchAt {msg : Type} (label : String) (v : Html msg) (places : List Nat) (slot : Nat)
    (body : ByteArray := .empty) : IO Event := do
  let some e := v.toWire.touch? 0 places slot body | throw (IO.userError s!"{label}: no node at {places}")
  let some e' := Event.decode e.encode | throw (IO.userError s!"{label}: event did not roundtrip")
  return e'

private def touchId {msg : Type} (label : String) (v : Html msg) (id : String) (slot : Nat)
    (body : ByteArray := .empty) : IO Event := do
  let some places := findPlaces id v | throw (IO.userError s!"{label}: no node with id {id.quote}")
  touchAt s!"{label}#{id}" v places slot body

private def checkDispatch {msg : Type} [DecidableEq msg] [Repr msg]
    (label : String) (v : Html msg) (id : String) (slot : Nat) (expected : Option msg)
    (body : ByteArray := .empty) (edit : Bool := false) : IO Unit := do
  let e ← touchId label v id slot body
  if edit then
    check (isIdOnly e) s!"{label}#{id}: edit event path contained a positional step"
  checkEq s!"{label}#{id}" (v.dispatch e) expected

private def bluetoothAuthStates : List (String × BluetoothAuthView.Model) :=
  [ ("locked-default", {})
  , ("locked-test-mode", { testMode := true, status := "still locked: cancelled" })
  , ("unlocked-disconnected", { unlocked := true, bleState := "on", status := "unlocked" })
  , ("unlocked-connecting",
      { unlocked := true, bleState := "on", connecting := true, status := "looking for a heart-rate sensor…" })
  , ("unlocked-connected-reading",
      { unlocked := true, testMode := true, bleState := "on", sensor := some ("s1", "Polar H10")
        bpm := some 72, readings := 1, remembered := some "Polar H10", status := "connected to Polar H10" })
  , ("unlocked-connected-many",
      { unlocked := true, bleState := "on", sensor := some ("s2", "Wahoo")
        bpm := some 145, readings := 5, remembered := some "Wahoo", status := "energy expended reset" })
  , ("unlocked-remembered-only",
      { unlocked := true, bleState := "off", remembered := some "Old Sensor"
        status := "readings stopped: disconnected" }) ]

private def nativeDemoStates : List (String × NativeDemoView.Model) :=
  [ ("demo-default", {})
  , ("demo-populated",
      { count := 3, ticks := 5, ticking := true, name := "Ada", pasted := "Select these words."
        keyed := ["⌘J", "$", "g", "G", "#"]
        selftest := ["done", "TCP echo: echo: selftest"]
        log := ["echo: ping 2", "authenticated"] })
  , ("demo-keybar", { keyBar := true, keyCommand := "a", choice := 0, ran := "Archive" })
  , ("demo-keybar-empty", { keyBar := true, keyCommand := "zzz", choice := 0, ran := "Nothing matches" })
  , ("letter-no-images", { letter := some false, linked := "none", asked := [] })
  , ("letter-images", { letter := some true, linked := "https://example.com", asked := ["/img-plain"] })
  , ("widgets-default", { tab := 1 })
  , ("widgets-controls", { tab := 1, fee := 2, copies := 4, details := true, secret := "shh", swiped := "Archived" })
  , ("widgets-sheet", { tab := 1, sheet := true })
  , ("widgets-commands-first",
      { tab := 1, commands := true, command := "sync", elsewhere := "note", markElsewhere := false })
  , ("widgets-commands-elsewhere",
      { tab := 1, commands := true, command := "", elsewhere := "abc", markElsewhere := true })
  , ("widgets-alert", { tab := 1, alert := true })
  , ("widgets-pushed", { tab := 1, pushed := true, log := ["echo: pushed"] })
  , ("probes-default", { tab := 2, log := ["Refresh status: {}"] })
  , ("probes-ble", { tab := 2, bleService := some "180D", log := ["BLE state: poweredOn", "system: {}"] })
  , ("columns-boxes", { columns := some 0, box := 0, item := 0 })
  , ("columns-items", { columns := some 1, box := 1, item := 39, count := 7 })
  , ("columns-detail", { columns := some 2, box := 0, item := 3, count := 2 })
  , ("tab-out-of-range", { tab := 99 })
  , ("fee-out-of-range", { tab := 1, fee := 99 }) ]

public def exampleViews : List Case := [
  test "views.bluetooth-auth.valid-and-roundtrip" do
    for (name, m) in bluetoothAuthStates do
      checkViewValidAndRoundtrip s!"bluetooth-auth/{name}" (BluetoothAuthView.view m),

  test "views.bluetooth-auth.dispatch" do
    let locked := BluetoothAuthView.view {}
    checkDispatch "locked" locked "unlock" 0 (some .unlock)
    let disconnected := BluetoothAuthView.view { unlocked := true, bleState := "on" }
    checkDispatch "disconnected" disconnected "connect" 0 (some .connect)
    checkDispatch "disconnected" disconnected "disconnect" 0 none
    checkDispatch "disconnected" disconnected "resetEnergy" 0 none
    checkDispatch "disconnected" disconnected "forget" 0 none
    checkDispatch "disconnected" disconnected "lock" 0 (some .lock)
    let connecting := BluetoothAuthView.view { unlocked := true, connecting := true }
    checkDispatch "connecting" connecting "connect" 0 none
    checkDispatch "connecting" connecting "disconnect" 0 none
    let connectedModel : BluetoothAuthView.Model :=
      { unlocked := true, testMode := true, bleState := "on"
        sensor := some ("s1", "Polar H10"), remembered := some "Polar H10" }
    let connected := BluetoothAuthView.view connectedModel
    checkDispatch "connected" connected "connect" 0 none
    checkDispatch "connected" connected "disconnect" 0 (some .disconnect)
    checkDispatch "connected" connected "resetEnergy" 0 (some .resetEnergy)
    checkDispatch "connected" connected "forget" 0 (some .forget)
    checkDispatch "connected" connected "lock" 0 (some .lock)
    -- inserting testModeSection above sensorSection must not break an event targeting connect
    let eConnect ← touchId "disconnected" disconnected "connect" 0
    check (isIdOnly eConnect) "connect event path should be id-only"
    let withBanner := BluetoothAuthView.view { unlocked := true, testMode := true, bleState := "on" }
    checkEq "connect with testMode banner" (withBanner.dispatch eConnect) (some .connect)
    let afterLock := BluetoothAuthView.update .lock connectedModel
    check (!afterLock.unlocked && afterLock.sensor.isNone) "lock should clear unlock and sensor",

  test "views.native-demo.valid-and-roundtrip" do
    for (name, m) in nativeDemoStates do
      checkViewValidAndRoundtrip s!"native-demo/{name}" (NativeDemoView.view m),

  test "views.native-demo.dispatch-demo" do
    let v := NativeDemoView.view {}
    let eTab ← touchAt "demo-root-tabs" v [] 0 (Codec.alone (1 : Nat))
    checkEq "root tab select" (v.dispatch eTab) (some (.tab 1))
    checkDispatch "demo" v "inc" 0 (some .inc)
    checkDispatch "demo" v "startTicks" 0 (some .startTicks)
    checkDispatch "demo" v "name" 0 (some (.name "Grace")) (Codec.alone "Grace") (edit := true)
    checkDispatch "demo" v "hashKey" 0 (some (.keyed "#"))
    checkDispatch "demo" v "capitalG" 0 (some (.keyed "G"))
    checkDispatch "demo" v "smallG" 0 (some (.keyed "g"))
    checkDispatch "demo" v "shift4" 0 (some (.keyed "$"))
    checkDispatch "demo" v "cmdCapitalJ" 0 (some (.keyed "⌘J"))
    checkDispatch "demo" v "openKeyBar" 0 (some .openKeyBar)
    checkDispatch "demo" v "openLetter" 0 (some .openLetter)
    checkDispatch "demo" v "openColumns" 0 (some (.columns (some 0)))
    let ticking := NativeDemoView.view { ticking := true }
    checkDispatch "demo-ticking" ticking "startTicks" 0 none
    let keyBar := NativeDemoView.view { keyBar := true, keyCommand := "a" }
    checkDispatch "keybar" keyBar "keyCommand" 0 (some (.keyCommand "re")) (Codec.alone "re") (edit := true)
    checkDispatch "keybar" keyBar "keyCommand" 1 (some .runChoice)
    checkDispatch "keybar" keyBar "choiceUp" 0 (some .choiceUp)
    checkDispatch "keybar" keyBar "choiceDown" 0 (some .choiceDown)
    checkDispatch "keybar" keyBar "runChoice" 0 (some .runChoice)
    checkDispatch "keybar" keyBar "closeKeyBar" 0 (some .closeKeyBar)
    checkDispatch "keybar" keyBar "commandKeys" 0 (some .closeKeyBar)
    let letter := NativeDemoView.view { letter := some false }
    checkDispatch "letter" letter "letterImages" 0 (some .letterImages)
    checkDispatch "letter" letter "letter" 0 (some (.letterLink "http://127.0.0.1/link")) (Codec.alone "http://127.0.0.1/link")
    checkDispatch "letter" letter "letter-screen" 0 (some .closeLetter)
    let letterImg := NativeDemoView.view { letter := some true }
    checkDispatch "letter-images" letterImg "letterImages" 0 none,

  test "views.native-demo.dispatch-widgets-probes-columns" do
    let w := NativeDemoView.view { tab := 1 }
    checkDispatch "widgets" w "fee" 0 (some (.fee 2)) (Codec.alone (2 : Nat)) (edit := true)
    checkDispatch "widgets" w "copies" 0 (some (.copies 4)) (Codec.alone (4 : Nat)) (edit := true)
    checkDispatch "widgets" w "passphrase" 0 (some (.secret "pw")) (Codec.alone "pw") (edit := true)
    checkDispatch "widgets" w "details" 0 (some (.details true)) (Codec.alone true) (edit := true)
    checkDispatch "widgets" w "swipe-archive" 0 (some (.swiped "Archived"))
    checkDispatch "widgets" w "swipe-flag" 0 (some (.swiped "Flagged"))
    checkDispatch "widgets" w "menu-unread" 0 (some (.swiped "Marked unread"))
    checkDispatch "widgets" w "menu-locked" 0 none
    checkDispatch "widgets" w "pick-one" 0 (some (.swiped "Picked"))
    checkDispatch "widgets" w "pick-run" 0 (some (.swiped "Picked to here"))
    let ws := NativeDemoView.view { tab := 1, sheet := true }
    checkDispatch "widgets-sheet" ws "sheetPush" 0 (some .openPushed)
    checkDispatch "widgets-sheet" ws "demo-sheet" 0 (some .closeSheet)
    let wc := NativeDemoView.view { tab := 1, commands := true }
    checkDispatch "widgets-commands" wc "command" 0 (some (.command "x")) (Codec.alone "x") (edit := true)
    checkDispatch "widgets-commands" wc "commandElsewhere" 0 (some (.elsewhere "y")) (Codec.alone "y") (edit := true)
    checkDispatch "widgets-commands" wc "moveMark" 0 (some .moveMark)
    checkDispatch "widgets-commands" wc "closeCommands" 0 (some .closeCommands)
    let wa := NativeDemoView.view { tab := 1, alert := true }
    let some alertPlaces := findPlaces "demo-alert" wa | throw (IO.userError "missing demo-alert")
    let eAlertOk ← touchAt "widgets-alert-ok" wa (alertPlaces ++ [0]) 0
    checkEq "widgets-alert OK" (wa.dispatch eAlertOk) (some .closeAlert)
    let wp := NativeDemoView.view { tab := 1, pushed := true }
    checkDispatch "widgets-pushed" wp "pushed-screen" 0 (some .closePushed)
    let pr := NativeDemoView.view { tab := 2, bleService := some "180D" }
    checkDispatch "probes" pr "probe-0" 0 (some (.probe 0))
    checkDispatch "probes" pr "probe-18" 0 (some (.probe 18))
    checkDispatch "probes" pr "ble-state" 0 (some .bleState)
    checkDispatch "probes" pr "ble-connect" 0 (some .bleConnect)
    let cols := NativeDemoView.view { columns := some 0, box := 0, item := 0 }
    checkDispatch "columns" cols "box-1" 0 (some (.box 1))
    checkDispatch "columns" cols "closeColumns" 0 (some (.columns none))
    checkDispatch "columns" cols "item-3" 0 (some (.item 3))
    checkDispatch "columns" cols "itemFirst" 0 (some (.jump false))
    checkDispatch "columns" cols "itemPrevious" 0 (some (.step false))
    checkDispatch "columns" cols "itemNext" 0 (some (.step true))
    checkDispatch "columns" cols "itemLast" 0 (some (.jump true))
    checkDispatch "columns" cols "columnInc" 0 (some .inc)
    checkDispatch "columns" cols "col-items" 0 (some (.columns (some 0)))
    checkDispatch "columns" cols "col-detail" 0 (some (.columns (some 1)))
]

end Tests
