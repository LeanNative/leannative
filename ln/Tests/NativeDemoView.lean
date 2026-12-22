module

public import LN.UI

/-! The model, the update and the views of `../examples/native-demo`, ported onto `LN.UI`.
`Lean.Json` payloads in `Host` are represented as already-compressed `String`s so this module imports only `LN.UI`.
Ids are added on screens, sheets, alerts, editable controls, list rows, and non-root ancestors holding them as `LN.UI`
requires; `Html.tabs` and `Html.split` remain at the root. -/

@[expose] public section

namespace Tests.NativeDemoView
open LN

structure Model where
  count : Nat := 0
  ticks : Nat := 0
  ticking : Bool := false
  log : List String := []
  tab : Nat := 0
  fee : Nat := 1
  copies : Nat := 1
  /-- what the swipe row's last action was -/
  swiped : String := "Nothing yet"
  /-- what the clipboard held when it was last read (the selectable text's demo) -/
  pasted : String := ""
  /-- the columns (`Html.split`) in place of the tabs, and which of them a narrow window shows -/
  columns : Option Nat := none
  /-- the box chosen in the sidebar, and the item chosen in its list -/
  box : Nat := 0
  item : Nat := 0
  details : Bool := false
  secret : String := ""
  sheet : Bool := false
  /-- the screen the sheet's button opens, pushed over the Widgets tab's -/
  pushed : Bool := false
  alert : Bool := false
  /-- the command bar (a sheet whose field takes the keyboard as it opens, `Decor.autofocus`) -/
  commands : Bool := false
  command : String := ""
  elsewhere : String := ""
  markElsewhere : Bool := false
  name : String := ""
  /-- the command keys' sheet (`Html.keyOverField`) -/
  keyBar : Bool := false
  keyCommand : String := ""
  choice : Nat := 0
  ran : String := "Nothing yet"
  /-- the selftest's lines, newest first -/
  selftest : List String := []
  /-- `NATIVEDEMO_BLE_SERVICE`, when set at launch -/
  bleService : Option String := none
  /-- in the background since the last time the app was active -/
  away : Bool := false
  /-- the screen of someone else's HTML (`Html.document`), once the shell has it; with images from the web or not -/
  letter : Option Bool := none
  /-- the address of the letter's link that was tapped -/
  linked : String := "none"
  /-- what the letter asked the demo's own server for -/
  asked : List String := []
  /-- the keys typed with shift (and plain g) pressed so far, newest first -/
  keyed : List String := []
  deriving DecidableEq, Repr, Inhabited

inductive Host where
  | tick
  | authed (ok : Bool) (detail : String)
  | echoed (reply : String)
  | probed (label : String) (resultJson : String)
  | system (eventJson : String)
  | bgtask (expired : Bool) (id kind : String) (tag : Option Nat)
  | push (eventJson : String)
  | ran (id : String) (outcome : String)
  | background
  | foreground
  | dropped (what : String)
  | checked (line : String)
  | bleService (uuid : String)
  | bleSaid (line : String)
  | authCue
  | pasted (text : String)
  | lettered
  | fetched (path : String)
  deriving DecidableEq, Repr

inductive Msg where
  | openLetter
  | closeLetter
  | letterImages
  | letterLink (url : String)
  | inc
  | keyed (key : String)
  | startTicks
  | authenticate
  | echo
  | tab (i : Nat)
  | fee (i : Nat)
  | copies (n : Nat)
  | swiped (what : String)
  | readClipboard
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
  | name (s : String)
  | openKeyBar
  | closeKeyBar
  | keyCommand (s : String)
  | choiceUp
  | choiceDown
  | runChoice
  | bleState
  | bleConnect
  | host (h : Host)
  deriving DecidableEq, Repr

/-- The Probes tab's entries (label and capability name, matching `examples/native-demo`). -/
def probes : List (String × String) :=
  [ ("Refresh status", "bgtask.refreshStatus")
  , ("Schedule refresh", "bgtask.schedule")
  , ("Schedule processing", "bgtask.schedule")
  , ("Schedule unlisted id", "bgtask.schedule")
  , ("Complete (none pending)", "bgtask.complete")
  , ("Continue work", "bgtask.continue")
  , ("Continue unlisted id", "bgtask.continue")
  , ("Progress (none pending)", "bgtask.progress")
  , ("CloudKit account", "cloudkit.account")
  , ("CloudKit query", "cloudkit.query")
  , ("Keychain sync set", "keychain.set")
  , ("Keychain sync get", "keychain.get")
  , ("Keychain local get", "keychain.get")
  , ("Keychain sync delete", "keychain.delete")
  , ("HTTP via SOCKS", "http.get")
  , ("HTTP bad proxy", "http.get")
  , ("Push register", "push.register")
  , ("Push permission", "push.permission")
  , ("Push complete (the first notice)", "push.complete") ]

def items : Nat := 40

def note (m : Model) (s : String) : Model := { m with log := (s :: m.log).take 12 }

def commandNames : List String := ["Archive", "Snooze", "Reply"]

def matching (m : Model) : List String :=
  commandNames.filter (fun c => c.toLower.startsWith m.keyCommand.toLower)

def update : Msg → Model → Model
  | .inc, m => { m with count := m.count + 1 }
  | .keyed k, m => { m with keyed := k :: m.keyed }
  | .startTicks, m => { m with ticking := true }
  | .authenticate, m => note m "asking for Face ID or the passcode…"
  | .echo, m => note m "sending ping over TCP…"
  | .tab i, m => { m with tab := i }
  | .fee i, m => { m with fee := i }
  | .copies n, m => { m with copies := n }
  | .swiped what, m => { m with swiped := what }
  | .readClipboard, m => m
  | .openLetter, m => { m with linked := "none", asked := [] }
  | .host .lettered, m => { m with letter := some false }
  | .closeLetter, m => { m with letter := none }
  | .letterImages, m => { m with letter := some true }
  | .letterLink u, m => { m with linked := u }
  | .host (.fetched p), m => { m with asked := if m.asked.contains p then m.asked else (p :: m.asked).mergeSort }
  | .host (.pasted text), m => { m with pasted := text }
  | .columns shown, m => { m with columns := shown }
  | .box i, m => { m with box := i, item := 0, columns := some 1 }
  | .item i, m => { m with item := i, columns := some 2 }
  | .step forward, m => { m with item := if forward then min (m.item + 1) (items - 1) else m.item - 1 }
  | .jump toEnd, m => { m with item := if toEnd then items - 1 else 0 }
  | .details b, m => { m with details := b }
  | .secret s, m => { m with secret := s }
  | .openSheet, m => { m with sheet := true }
  | .closeSheet, m => { m with sheet := false }
  | .openPushed, m => { m with sheet := false, pushed := true }
  | .closePushed, m => { m with pushed := false }
  | .openAlert, m => { m with alert := true }
  | .closeAlert, m => { m with alert := false }
  | .openCommands, m => { m with commands := true }
  | .closeCommands, m => { m with commands := false, command := "", elsewhere := "" }
  | .command s, m => { m with command := s }
  | .elsewhere s, m => { m with elsewhere := s }
  | .clearCommand, m => { m with command := "" }
  | .moveMark, m => { m with markElsewhere := !m.markElsewhere }
  | .name s, m => { m with name := s }
  | .openKeyBar, m => { m with keyBar := true, keyCommand := "", choice := 0 }
  | .closeKeyBar, m => { m with keyBar := false }
  | .keyCommand s, m => { m with keyCommand := s, choice := 0 }
  | .choiceUp, m => { m with choice := m.choice - 1 }
  | .choiceDown, m => { m with choice := min (m.choice + 1) ((matching m).length - 1) }
  | .runChoice, m => { m with ran := (matching m)[m.choice]?.getD "Nothing matches" }
  | .probe i, m => note m s!"asking: {(probes[i]?.map (·.1)).getD "?"}…"
  | .host .tick, m => { m with ticks := m.ticks + 1 }
  | .host (.authed ok d), m => note m (if ok then s!"authenticated {d}" else s!"not authenticated: {d}")
  | .host (.echoed r), m => note m s!"TCP echo: {r}"
  | .host (.probed l r), m => note m s!"{l}: {r}"
  | .host (.system e), m => note m s!"system: {e}"
  | .host (.bgtask expired id kind _), m => note m s!"bgtask {if expired then "expired" else "launched"}: {id} ({kind})"
  | .host (.push e), m => note m s!"push: {e}"
  | .host (.ran id o), m => note m s!"background run {id}: {o}"
  | .host .background, m => { note m "went to the background" with away := true }
  | .host .foreground, m => if m.away then { note m "back in the foreground" with away := false } else m
  | .host (.dropped what), m => note m s!"dropped a stale answer: {what}"
  | .host (.checked line), m => { m with selftest := line :: m.selftest }
  | .bleState, m => note m "asking: BLE state…"
  | .bleConnect, m => note m "asking: BLE connect…"
  | .host (.bleService s), m => { m with bleService := some s }
  | .host (.bleSaid line), m => note m line
  | .host .authCue, m => note m "asking for Face ID or the passcode… (NATIVEDEMO_AUTH_AFTER)"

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
     , .row [ .text s!"Ticks from a Lean task: {m.ticks}" .body, .spacer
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
     , .row [.identified "faceID" (.button "Face ID" .plain (some .authenticate)), .button "TCP echo" .plain (some .echo)]
     , .identified "openColumns" (.button "Columns" .plain (some (.columns (some 0))))
     , .identified "openLetter" (.button "Letter" .plain (some .openLetter))
     , .identified "openKeyBar" (.button "Command keys" .plain (some .openKeyBar))
     , (if m.keyBar then commandKeys m else .spacer) ]
     ++ m.selftest.reverse.zipIdx.map (fun (l, i) => .identified s!"selftest-{i}" (.text l .caption))
     ++ [.divider] ++ m.log.map (fun s => .text s .caption))

def widgets (m : Model) : Html Msg :=
  .identified "widgets-screen" <| .screen "Widgets" none
    [ .toolbar [.button "Alert" .plain (some .openAlert), .identified "openCommands" (.button "Commands" .plain (some .openCommands))]
    , .identified "widgets-list" <| .list
        [ .identified "values-section" <| .section "Values" "Every value below lives in the Lean model."
            [ .identified "feeValue" (.labeled "Fee priority" (["Low", "Medium", "High"][m.fee]?.getD "?"))
            , .identified "copiesValue" (.labeled "Copies" s!"{m.copies}") ]
        , .identified "controls-section" <| .section "Controls" ""
            [ .identified "fee" (.picker "Fee" ["Low", "Medium", "High"] m.fee Msg.fee)
            , .identified "copies" (.stepper "Copies" m.copies 1 5 Msg.copies)
            , .identified "passphrase" (.input .secure "Passphrase" "Optional" m.secret Msg.secret none)
            , .identified "details" (.disclosure "Details" m.details Msg.details [.text "Hidden until expanded." .body]) ]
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
        [ .text "Swipe down or tap Close." .body, .button "Close" .plain (some .closeSheet)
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
        [.button "OK" .plain (some .closeAlert)] else .spacer) ]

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
    , .identified "letter" (.document "letter" images .letterLink)
    , .text "Under the letter." .caption ]
    (largeTitle := false) (depth := 1)

def view (m : Model) : Html Msg :=
  if let some shown := m.columns then columnsView m shown else
  .tabs ["Demo", "Widgets", "Probes"] ["sparkles", "slider.horizontal.3", "stethoscope"] m.tab Msg.tab
    [ if m.tab == 0 then
        if let some images := m.letter then letterView m images
        else .identified "demo-screen" <| .screen "Native mode" none [demoView m]
      else if m.tab == 1 then
        if m.pushed then pushedView m else widgets m
      else probesView m ]

end Tests.NativeDemoView
