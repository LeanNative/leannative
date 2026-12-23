module

public import LN.Core.Cap
public import LN.Core.RtProofs
public import LN.Test.Journey
public import LN.UI

/-!
`native-demo` as a whole `ln/` app: Demo, Widgets, and Probes tabs; 3-column `Html.split` view;
`Html.document` letter screen; sheets (`A sheet`, `Commands` autofocus sheet, `Command keys` sheet),
pushed screen, alert, picker, stepper, toggle, secure input, disclosure, QR, share, swipe actions,
timers (`Act.after`), and typed host capabilities (`Caps.{auth,clipboardGet,probeRun,bleState,bleConnect}`).

Includes `Spec` proven with `ui_sat` and pure headless `MemHost` journeys covering all tabs and modes.
-/

@[expose] public section

namespace Examples.NativeDemo

open LN LN.Test

structure Model where
  count : Nat := 0
  ticks : Nat := 0
  ticking : Bool := false
  log : List String := []
  tab : Nat := 0
  fee : Nat := 1
  copies : Nat := 1
  alertsEnabled : Bool := false
  swiped : String := "Nothing yet"
  pasted : String := ""
  columns : Option Nat := none
  box : Nat := 0
  item : Nat := 0
  details : Bool := false
  secret : String := ""
  sheet : Bool := false
  pushed : Bool := false
  alert : Bool := false
  commands : Bool := false
  command : String := ""
  elsewhere : String := ""
  markElsewhere : Bool := false
  name : String := ""
  keyBar : Bool := false
  keyCommand : String := ""
  choice : Nat := 0
  ran : String := "Nothing yet"
  selftest : List String := []
  bleService : Option String := none
  away : Bool := false
  letter : Option Bool := none
  linked : String := "none"
  asked : List String := []
  keyed : List String := []
  deriving DecidableEq, Repr, Inhabited

inductive Msg where
  | openLetter
  | closeLetter
  | letterImages
  | letterLink (url : String)
  | inc
  | keyed (key : String)
  | startTicks
  | tick
  | authenticate
  | authed (ok : Bool) (detail : String)
  | echo
  | echoed (reply : String)
  | tab (i : Nat)
  | fee (i : Nat)
  | copies (n : Nat)
  | alertsEnabled (on : Bool)
  | swiped (what : String)
  | readClipboard
  | pasted (text : String)
  | columns (shown : Option Nat)
  | box (i : Nat)
  | item (i : Nat)
  | step (forward : Bool)
  | jump (toEnd : Bool)
  | details (b : Bool)
  | secret (s : String)
  | openSheet
  | closeSheet
  | openPushed
  | closePushed
  | openAlert
  | closeAlert
  | openCommands
  | closeCommands
  | command (s : String)
  | elsewhere (s : String)
  | clearCommand
  | moveMark
  | probe (i : Nat)
  | probed (label : String) (result : String)
  | name (s : String)
  | openKeyBar
  | closeKeyBar
  | keyCommand (s : String)
  | choiceUp
  | choiceDown
  | runChoice
  | bleState
  | bleConnect
  | bleSaid (line : String)
  deriving DecidableEq, Repr

/-- The Probes tab's entries (label and capability probe name, matching `examples/native-demo`). -/
def probes : List (String × String) :=
  [ ("Refresh status", "bgtask.refreshStatus")
  , ("Schedule refresh", "bgtask.schedule")
  , ("Schedule processing", "bgtask.schedule.processing")
  , ("Schedule unlisted id", "bgtask.schedule.unlisted")
  , ("Complete (none pending)", "bgtask.complete")
  , ("Continue work", "bgtask.continue")
  , ("Continue unlisted id", "bgtask.continue.unlisted")
  , ("Progress (none pending)", "bgtask.progress")
  , ("CloudKit account", "cloudkit.account")
  , ("CloudKit query", "cloudkit.query")
  , ("Keychain sync set", "keychain.set")
  , ("Keychain sync get", "keychain.get.sync")
  , ("Keychain local get", "keychain.get.local")
  , ("Keychain sync delete", "keychain.delete")
  , ("HTTP via SOCKS", "http.get.socks")
  , ("HTTP bad proxy", "http.get.badproxy")
  , ("Push register", "push.register")
  , ("Push permission", "push.permission")
  , ("Push complete (the first notice)", "push.complete") ]

def items : Nat := 40
def tickScope : ScopeId := ⟨1⟩

def note (m : Model) (s : String) : Model := { m with log := (s :: m.log).take 12 }

def commandNames : List String := ["Archive", "Snooze", "Reply"]

def matching (m : Model) : List String :=
  commandNames.filter (fun c => c.toLower.startsWith m.keyCommand.toLower)

def update : Msg → Model → Model × Cmd Msg
  | .inc, m => ({ m with count := m.count + 1 }, .none)
  | .keyed k, m => ({ m with keyed := k :: m.keyed }, .none)
  | .startTicks, m =>
    if m.ticking then (m, .none)
    else ({ m with ticking := true }, [.after 500 .tick tickScope])
  | .tick, m =>
    if !m.ticking then (m, .none)
    else ({ m with ticks := m.ticks + 1 }, [.after 500 .tick tickScope])
  | .authenticate, m =>
    (note m "asking for Face ID or the passcode…",
     Caps.auth.call "Authenticate NativeDemo" fun
       | .ok (ok, d) => .authed ok d
       | .error _ => .authed false "unavailable")
  | .authed ok d, m =>
    (note m (if ok then (if d.isEmpty then "authenticated" else s!"authenticated {d}")
             else s!"not authenticated: {d}"), .none)
  | .echo, m =>
    (note m "sending ping over TCP…",
     Caps.probeRun.call s!"tcp.echo:ping {m.count}" fun
       | .ok r => .echoed r
       | .error _ => .echoed "error")
  | .echoed r, m => (note m s!"TCP echo: {r}", .none)
  | .tab i, m => ({ m with tab := i }, .none)
  | .fee i, m => ({ m with fee := i }, .none)
  | .copies n, m => ({ m with copies := n }, .none)
  | .alertsEnabled on, m => ({ m with alertsEnabled := on }, .none)
  | .swiped what, m => ({ m with swiped := what }, .none)
  | .readClipboard, m =>
    (m, Caps.clipboardGet.call () fun
      | .ok text => .pasted text
      | .error _ => .pasted "")
  | .pasted text, m => ({ m with pasted := text }, .none)
  | .openLetter, m => ({ m with letter := some false, linked := "none", asked := [] }, .none)
  | .closeLetter, m => ({ m with letter := none }, .none)
  | .letterImages, m =>
    ({ m with
        letter := some true
        asked := if m.asked.contains "/img-plain" then m.asked else "/img-plain" :: m.asked }, .none)
  | .letterLink u, m => ({ m with linked := u }, .none)
  | .columns shown, m => ({ m with columns := shown }, .none)
  | .box i, m => ({ m with box := i, item := 0, columns := some 1 }, .none)
  | .item i, m => ({ m with item := i, columns := some 2 }, .none)
  | .step forward, m => ({ m with item := if forward then min (m.item + 1) (items - 1) else m.item - 1 }, .none)
  | .jump toEnd, m => ({ m with item := if toEnd then items - 1 else 0 }, .none)
  | .details b, m => ({ m with details := b }, .none)
  | .secret s, m => ({ m with secret := s }, .none)
  | .openSheet, m => ({ m with sheet := true }, .none)
  | .closeSheet, m => ({ m with sheet := false }, .none)
  | .openPushed, m =>
    ({ m with sheet := false, pushed := true },
     Caps.probeRun.call "tcp.echo:pushed" fun
       | .ok r => .echoed r
       | .error _ => .echoed "error")
  | .closePushed, m => ({ m with pushed := false }, .none)
  | .openAlert, m => ({ m with alert := true }, .none)
  | .closeAlert, m => ({ m with alert := false }, .none)
  | .openCommands, m => ({ m with commands := true }, .none)
  | .closeCommands, m => ({ m with commands := false, command := "", elsewhere := "" }, .none)
  | .command s, m => ({ m with command := s }, .none)
  | .elsewhere s, m => ({ m with elsewhere := s }, .none)
  | .clearCommand, m => ({ m with command := "" }, .none)
  | .moveMark, m => ({ m with markElsewhere := !m.markElsewhere }, .none)
  | .name s, m => ({ m with name := s }, .none)
  | .openKeyBar, m => ({ m with keyBar := true, keyCommand := "", choice := 0 }, .none)
  | .closeKeyBar, m => ({ m with keyBar := false }, .none)
  | .keyCommand s, m => ({ m with keyCommand := s, choice := 0 }, .none)
  | .choiceUp, m => ({ m with choice := m.choice - 1 }, .none)
  | .choiceDown, m => ({ m with choice := min (m.choice + 1) ((matching m).length - 1) }, .none)
  | .runChoice, m => ({ m with ran := (matching m)[m.choice]?.getD "Nothing matches" }, .none)
  | .probe i, m =>
    match probes[i]? with
    | none => (m, .none)
    | some (label, capName) =>
      (note m s!"asking: {label}…",
       Caps.probeRun.call capName fun
         | .ok r => .probed label r
         | .error _ => .probed label "error")
  | .probed label res, m => (note m s!"{label}: {res}", .none)
  | .bleState, m =>
    (note m "asking: BLE state…",
     Caps.bleState.call () fun
       | .ok s => .bleSaid s!"BLE state: {s}"
       | .error _ => .bleSaid "BLE state: error")
  | .bleConnect, m =>
    match m.bleService with
    | none => (m, .none)
    | some svc =>
      (note m "asking: BLE connect…",
       Caps.bleConnect.call svc fun
         | .ok (true, (id, n)) => .bleSaid s!"BLE connected: {n} ({id})"
         | .ok (false, (why, _)) => .bleSaid s!"BLE connect failed: {why}"
         | .error _ => .bleSaid "BLE connect: error")
  | .bleSaid line, m => (note m line, .none)

def commandKeys (m : Model) : Html Msg :=
  .identified "commandKeys" <| .sheet "Command keys" (some .closeKeyBar)
    ([ .identified "keyCommand" (.input .plain "Command" "Type to filter" m.keyCommand Msg.keyCommand (some .runChoice)) ]
     ++ (matching m).map (fun c => .text c .caption)
     ++ [ .row [ Html.keyOverField "up" (.identified "choiceUp" (.button "Previous" .plain (some .choiceUp)))
               , Html.keyOverField "down" (.identified "choiceDown" (.button "Next" .plain (some .choiceDown)))
               , Html.keyOverField "return" (.identified "runChoice" (.button "Run" .primary (some .runChoice))) ]
        , .identified "chosen" (.labeled "Chosen" ((matching m)[m.choice]?.getD "Nothing matches"))
        , .identified "ran" (.labeled "Ran" m.ran)
        , .identified "closeKeyBar" (.button "Close" .plain (some .closeKeyBar)) ])

def demoView (m : Model) : Html Msg :=
  .identified "demo" <| .col
    ([ .text "Native mode" .title
     , .text "This screen is Lean compiled to C, running inside the iOS app." .caption
     , .row [ .identified "count" (.text s!"Count: {m.count}" .body), .spacer
            , Html.key "cmd+k" (.identified "inc" (.button "+1" .primary (some .inc))) ]
     , .row [ .identified "ticks" (.text s!"Ticks from a Lean task: {m.ticks}" .body), .spacer
            , .identified "startTicks" (.button "Start" .plain (if m.ticking then none else some .startTicks)) ]
     , Html.selectable (.identified "words" (.text "Select these words." .body))
     , .row [ .identified "pasted" (Html.tone .secondary (.text (if m.pasted.isEmpty then "Nothing copied yet" else s!"Copied: {m.pasted}") .caption))
            , .spacer
            , .identified "readClipboard" (.button "Read clipboard" .plain (some .readClipboard))
            , Html.keys ["j", "cmd+j", "!"] (Html.key "down" (.identified "incDown" (.button "+1 (↓)" .plain (some .inc)))) ]
     , .identified "keyed" (.text (if m.keyed.isEmpty then "Keys: none yet" else "Keys: " ++ " ".intercalate m.keyed.reverse) .body)
     , .row [ Html.key "#" (.identified "hashKey" (.button "#" .plain (some (.keyed "#"))))
            , Html.key "G" (.identified "capitalG" (.button "G" .plain (some (.keyed "G"))))
            , Html.key "g" (.identified "smallG" (.button "g" .plain (some (.keyed "g"))))
            , Html.key "shift+4" (.identified "shift4" (.button "$" .plain (some (.keyed "$"))))
            , Html.key "cmd+J" (.identified "cmdCapitalJ" (.button "⌘J" .plain (some (.keyed "⌘J")))) ]
     , Html.key "cmd+f" (.identified "name" (.input .plain "Name" "Who is asking" m.name Msg.name none))
     , .identified "greeting" (.text (if m.name.isEmpty then "Nobody yet" else s!"Hello, {m.name}") .body)
     , .row [.identified "faceID" (.button "Face ID" .plain (some .authenticate)), .identified "tcpEcho" (.button "TCP echo" .plain (some .echo))]
     , .identified "openColumns" (.button "Columns" .plain (some (.columns (some 0))))
     , .identified "openLetter" (.button "Letter" .plain (some .openLetter))
     , .identified "openKeyBar" (.button "Command keys" .plain (some .openKeyBar))
     , (if m.keyBar then commandKeys m else .spacer) ]
     ++ m.selftest.reverse.zipIdx.map (fun (l, i) => .identified s!"selftest-{i}" (.text l .caption))
     ++ [.divider] ++ m.log.mapIdx (fun i s => .identified s!"demo-log-{i}" (.text s .caption)))

def widgets (m : Model) : Html Msg :=
  .identified "widgets-screen" <| .screen "Widgets" none
    [ .toolbar [.identified "openAlert" (.button "Alert" .plain (some .openAlert)), .identified "openCommands" (.button "Commands" .plain (some .openCommands))]
    , .identified "widgets-list" <| .list
        [ .identified "values-section" <| .section "Values" "Every value below lives in the Lean model."
            [ .identified "feeValue" (.labeled "Fee priority" (["Low", "Medium", "High"][m.fee]?.getD "?"))
            , .identified "copiesValue" (.labeled "Copies" s!"{m.copies}")
            , .identified "alertsValue" (.labeled "Alerts" (if m.alertsEnabled then "On" else "Off")) ]
        , .identified "controls-section" <| .section "Controls" ""
            [ .identified "fee" (.picker "Fee" ["Low", "Medium", "High"] m.fee Msg.fee)
            , .identified "copies" (.stepper "Copies" m.copies 1 5 Msg.copies)
            , .identified "alertsToggle" (.toggle "Enable alerts" m.alertsEnabled Msg.alertsEnabled)
            , .identified "passphrase" (.input .secure "Passphrase" "Optional" m.secret Msg.secret none)
            , .identified "details" (.disclosure "Details" m.details Msg.details [.identified "detailsBody" (.text "Hidden until expanded." .body)]) ]
        , .identified "share-section" <| .section "Share" ""
            [ .identified "qr" (.qr "bitcoin:tb1qexample")
            , .identified "share" (.share "Share address" "tb1qexample")
            , .identified "openSheet" (.button "Open sheet" .primary (some .openSheet)) ]
        , .identified "swipe-section" <| .section "Swipe" "Swipe the row from either edge, or open its menu."
            [ .identified "swipe-col" <| .col
                [ .identified "swipeRow" (.text "A row with swipe actions" .body)
                , .identified "swipedValue" (Html.tone .secondary (.text m.swiped .caption))
                , Html.inMenu (Html.swipe .trailing (Html.symbol "archivebox" (.identified "swipe-archive" (.button "Archive" .primary (some (.swiped "Archived"))))))
                , Html.inMenu (Html.swipe .trailing (Html.symbol "trash" (.identified "swipe-delete" (.button "Delete" .destructive (some (.swiped "Deleted"))))))
                , Html.swipe .trailing (.button "Never" .plain none)
                , Html.swipe .leading (Html.symbol "flag" (Html.tone .warning (.identified "swipe-flag" (.button "Flag" .plain (some (.swiped "Flagged"))))))
                , Html.inMenu (Html.symbol "envelope.badge" (.identified "menu-unread" (.button "Mark unread" .plain (some (.swiped "Marked unread")))))
                , Html.inMenu (.identified "menu-locked" (.button "Locked" .plain none)) ]
            , .identified "pick-col" <| .col
                [ .row [ Html.decorated { chevron := true } (.identified "pickRow" (.button "A row to pick" .plain (some (.swiped "Opened")))) ]
                , Html.onClickWith "cmd" (.identified "pick-one" (.button "Pick" .plain (some (.swiped "Picked"))))
                , Html.onClickWith "shift" (.identified "pick-run" (.button "Pick to here" .plain (some (.swiped "Picked to here")))) ] ] ]
    , (if m.sheet then .identified "demo-sheet" <| .sheet "A sheet" (some .closeSheet)
        [ .identified "sheetPrompt" (.text "Swipe down or tap Close." .body)
        , .identified "closeSheet" (.button "Close" .plain (some .closeSheet))
        , .identified "sheetPush" (.button "Open a screen" .plain (some .openPushed)) ] else .spacer)
    , (if m.commands then .identified "commands-sheet" <| .sheet "Commands" (some .closeCommands)
        (let marked (on : Bool) (h : Html Msg) := if on then Html.autofocus h else h
         [ marked (!m.markElsewhere) (.identified "command" (.input .plain "Command" "Type a command" m.command Msg.command none))
         , .identified "commandEcho" (.text (if m.command.isEmpty then "No command yet" else s!"Command: {m.command}") .body)
         , marked m.markElsewhere (.identified "commandElsewhere" (.input .plain "Elsewhere" "Another field" m.elsewhere Msg.elsewhere none))
         , .row [ .identified "clearCommand" (.button "Clear" .plain (some .clearCommand))
                , .identified "moveMark" (.button "Move mark" .plain (some .moveMark)), .spacer
                , .identified "closeCommands" (.button "Close" .plain (some .closeCommands)) ] ]) else .spacer)
    , (if m.alert then .identified "demo-alert" <| .alert "An alert" "Rendered from a Lean `alert` node."
        [.identified "alertOK" (.button "OK" .plain (some .closeAlert))] else .spacer) ]

def pushedView (m : Model) : Html Msg :=
  .identified "pushed-screen" <| .screen "Pushed" (some .closePushed)
    [ .identified "pushedText" (.text "Opened from the sheet." .body)
    , .identified "pushedLog" (.text (m.log.head?.getD "Nothing yet") .caption) ]
    (largeTitle := false) (depth := 1)

def probesView (m : Model) : Html Msg :=
  .identified "probes-screen" <| .screen "Probes" none
    [ .identified "probes-list" <| .list
        ([ .identified "capabilities-section" <| .section "Capabilities" "Each button asks the shell; the answer is logged below."
             (probes.zipIdx.map fun ((l, _), i) => .identified s!"probe-{i}" (.button l .plain (some (.probe i)))) ]
         ++ (match m.bleService with
             | some s =>
               [ .identified "bluetooth-section" <| .section "Bluetooth"
                   s!"The first peripheral offering {s} (NATIVEDEMO_BLE_SERVICE); connected, logged and closed."
                   [ .identified "ble-state" (.button "BLE state" .plain (some .bleState))
                   , .identified "ble-connect" (.button "BLE connect" .plain (some .bleConnect)) ] ]
             | none => [])
         ++ [ .identified "log-section" <| .section "Log" "Newest first, with system events."
                (m.log.mapIdx fun i s => .identified s!"log-{i}" (.text s .caption)) ]) ]

def boxes : List String := ["Inbox", "Archive"]

def columnsView (m : Model) (shown : Nat) : Html Msg :=
  let box := boxes[m.box]?.getD "?"
  .split shown
    [ .identified "col-boxes" <| .screen "Boxes" none
        [ .identified "boxes-list" <| .list
            [ .identified "boxes-section" <| .section "" ""
                (boxes.zipIdx.map fun (l, i) =>
                  Html.chosen (i == m.box) (.identified s!"box-{i}" (.button l .plain (some (.box i)))))
            , .identified "boxes-exit-section" <| .section "" ""
                [ .identified "closeColumns" (.button "Back to the tabs" .plain (some (.columns none))) ] ] ]
    , .identified "col-items" <| .screen box (some (.columns (some 0)))
        [ .toolbar [ Html.key "cmd+up" (Html.symbol "arrow.up.to.line" (.identified "itemFirst" (.button "First" .plain (some (.jump false)))))
                   , Html.key "up" (Html.symbol "chevron.up" (.identified "itemPrevious" (.button "Previous" .plain (some (.step false)))))
                   , Html.key "down" (Html.symbol "chevron.down" (.identified "itemNext" (.button "Next" .plain (some (.step true)))))
                   , Html.key "cmd+down" (Html.symbol "arrow.down.to.line" (.identified "itemLast" (.button "Last" .plain (some (.jump true))))) ]
        , .identified "items-list" <| .list
            [ .identified "items-section" <| .section "" s!"{items} items, count {m.count}"
                ((List.range items).map fun i =>
                  Html.chosen (i == m.item) (.identified s!"item-{i}" (.button s!"{box} item {i + 1}" .plain (some (.item i))))) ] ]
        (largeTitle := false)
    , .identified "col-detail" <| .screen s!"Item {m.item + 1}" (some (.columns (some 1)))
        [ .toolbar [ Html.key "cmd+k" (Html.symbol "plus" (.identified "columnInc" (.button "+1" .plain (some .inc)))) ]
        , .identified "columnItem" (.text s!"{box} item {m.item + 1}" .title)
        , .identified "columnCount" (.text s!"Count: {m.count}" .body) ]
        (largeTitle := false) ]

def letterView (m : Model) (images : Bool) : Html Msg :=
  .identified "letter-screen" <| .screen "Letter" (some .closeLetter)
    [ .identified "asked" (.text s!"Requests: {if m.asked.isEmpty then "none" else " ".intercalate m.asked}" .body)
    , .identified "linked" (.text s!"Link: {m.linked}" .body)
    , .identified "letterImages" (.button "Show images" .plain (if images then none else some .letterImages))
    , .identified "letter" (.document "Formatted words. Open the offer. The last line." images .letterLink)
    , .text "Under the letter." .caption ]
    (largeTitle := false) (depth := 1)

def view (_env : Env) (m : Model) : Html Msg :=
  if let some shown := m.columns then columnsView m shown else
  .tabs ["Demo", "Widgets", "Probes"] ["sparkles", "slider.horizontal.3", "stethoscope"] m.tab Msg.tab
    [ if m.tab == 0 then
        if let some images := m.letter then letterView m images
        else .identified "demo-screen" <| .screen "Native mode" none [demoView m]
      else if m.tab == 1 then
        if m.pushed then pushedView m else widgets m
      else probesView m ]

def app : App UI Model Msg where
  init := ({}, .none)
  update := update
  view := view

/-- Guard conditions proven for every message that `view` can emit. -/
def Fits (m : Model) : Msg → Prop
  | .startTicks => m.ticking = false
  | .letterImages => m.letter = some false
  | .bleConnect => m.bleService.isSome = true
  | .tick | .authed .. | .echoed .. | .pasted .. | .probed .. | .bleSaid .. => False
  | _ => True

private theorem commandKeys_fits (m : Model) : Tree.Sat (Fits m) (commandKeys m) := by
  ui_sat [commandKeys, Fits]

private theorem demoView_fits (m : Model) : Tree.Sat (Fits m) (demoView m) := by
  have hck := commandKeys_fits m
  ui_sat [demoView, Fits, hck]

private theorem widgets_fits (m : Model) : Tree.Sat (Fits m) (widgets m) := by
  ui_sat [widgets, Fits]

private theorem pushedView_fits (m : Model) : Tree.Sat (Fits m) (pushedView m) := by
  ui_sat [pushedView, Fits]

private theorem probesView_fits (m : Model) : Tree.Sat (Fits m) (probesView m) := by
  ui_sat [probesView, Fits]

private theorem columnsView_fits (m : Model) (shown : Nat) : Tree.Sat (Fits m) (columnsView m shown) := by
  ui_sat [columnsView, Fits]

private theorem letterView_fits (m : Model) (images : Bool) (h : m.letter = some images) :
    Tree.Sat (Fits m) (letterView m images) := by
  ui_sat [letterView, Fits, h]

theorem view_fits (env : Env) (m : Model) : Tree.Sat (Fits m) (view env m) := by
  unfold view
  cases hcol : m.columns with
  | some shown => exact columnsView_fits m shown
  | none =>
    refine Tree.Sat.node (fun _ _ h => ?_) (fun c hc => ?_)
    · cases h; simp [Fits]
    · simp only [List.mem_singleton] at hc
      subst hc
      split
      · cases hlet : m.letter with
        | some images => exact letterView_fits m images hlet
        | none =>
          have hd := demoView_fits m
          ui_sat [Fits, hd]
      · split
        · split
          · exact pushedView_fits m
          · exact widgets_fits m
        · exact probesView_fits m

def spec : Spec app where
  Inv _ := True
  Target := Fits
  init_inv := trivial
  update_inv _ _ _ := trivial
  view_sat env m _ := view_fits env m

def defaultFakes : List CapFake :=
  [ Caps.auth.defaultFake
  , Caps.clipboardGet.defaultFake
  , Caps.probeRun.fakeWith (fun req =>
      if req.startsWith "tcp.echo:" then .ok ("echo: " ++ (req.drop 9).toString)
      else .ok s!"ok:{req}")
  , Caps.bleState.defaultFake
  , Caps.bleConnect.defaultFake ]

/-- Demo tab journey: counting, ticks via virtual clock, greeting, clipboard, Face ID, TCP echo, Command keys sheet. -/
def demoTour : UIJourney Model Msg where
  name := "NativeDemo Demo tab, timer ticks, capabilities, and Command keys sheet"
  fakes := defaultFakes
  steps :=
    [ .base .expectValid
    , .see "Count: 0"
    , .see "Nobody yet"
    , .click "+1"
    , .click "+1"
    , .see "Count: 2"
    , .enter "Ada" "Name"
    , .see "Hello, Ada"
    , .click "Start"
    , .isDisabled "Start"
    , .base (.advance 1000)
    , .see "Ticks from a Lean task: 2"
    , .click "Read clipboard"
    , .base .drainCalls
    , .see "Copied: Select these words."
    , .click "Face ID"
    , .base .drainCalls
    , .see "authenticated"
    , .click "TCP echo"
    , .base .drainCalls
    , .see "TCP echo: echo: ping 2"
    , .click "Command keys"
    , .seeLabeled "Chosen" "Archive"
    , .click "Next"
    , .seeLabeled "Chosen" "Snooze"
    , .click "Run"
    , .seeLabeled "Ran" "Snooze"
    , .enter "r" "keyCommand"
    , .seeLabeled "Chosen" "Reply"
    , .click "Run"
    , .seeLabeled "Ran" "Reply"
    , .click "Close"
    , .seeNo "Chosen"
    , .base .expectValid ]

/-- Widgets & Probes journey: tabs, picker, stepper, toggle, disclosure, sheet -> pushed, commands sheet, alert, probes. -/
def widgetsAndProbesTour : UIJourney Model Msg where
  name := "NativeDemo Widgets controls, sheets, alert, pushed screen, and Probes"
  fakes := defaultFakes
  steps :=
    [ .base (.touch [] 0 (Codec.alone (1 : Nat)))  -- switch to Widgets tab
    , .base .expectValid
    , .seeLabeled "Fee priority" "Medium"
    , .seeLabeled "Copies" "1"
    , .seeLabeled "Alerts" "Off"
    , .base (.tapId "fee" 0 (Codec.alone (2 : Nat)))
    , .seeLabeled "Fee priority" "High"
    , .base (.tapId "copies" 0 (Codec.alone (4 : Nat)))
    , .seeLabeled "Copies" "4"
    , .toggle "Enable alerts" true
    , .seeLabeled "Alerts" "On"
    , .base (.tapId "details" 0 (Codec.alone true))
    , .see "Hidden until expanded."
    , .click "Open sheet"
    , .see "Swipe down or tap Close."
    , .click "Open a screen"
    , .base .drainCalls
    , .see "Opened from the sheet."
    , .see "TCP echo: echo: pushed"
    , .base (.tapId "pushed-screen" 0)  -- Back from pushed screen
    , .click "Commands"
    , .enter "sync" "command"
    , .see "Command: sync"
    , .click "Close"
    , .click "Alert"
    , .see "An alert"
    , .click "OK"
    , .seeNo "An alert"
    , .base (.touch [] 0 (Codec.alone (2 : Nat)))  -- switch to Probes tab
    , .click "Refresh status"
    , .base .drainCalls
    , .see "Refresh status: ok:bgtask.refreshStatus"
    , .base .expectValid ]

/-- Split columns & Letter document journey. -/
def columnsAndLetterTour : UIJourney Model Msg where
  name := "NativeDemo split columns navigation and Letter document"
  fakes := defaultFakes
  steps :=
    [ .click "Columns"
    , .base .expectValid
    , .click "Archive"
    , .click "Archive item 2"
    , .see "Archive item 2"
    , .click "+1"
    , .see "Count: 1"
    , .base (.tapId "col-detail" 0)  -- Back to items
    , .base (.tapId "col-items" 0)   -- Back to boxes
    , .click "Back to the tabs"
    , .see "Count: 1"
    , .click "Letter"
    , .see "Requests: none"
    , .base (.tapId "letter" 0 (Codec.alone "http://127.0.0.1/link?who=me"))
    , .see "Link: http://127.0.0.1/link?who=me"
    , .click "Show images"
    , .see "Requests: /img-plain"
    , .isDisabled "Show images"
    , .base (.tapId "letter-screen" 0)  -- Back to Demo
    , .see "Native mode"
    , .base .expectValid ]

end Examples.NativeDemo
