module

public import LN.Test
import Examples.NoProofCounter
import Examples.Simple
import LN.Core.Cap
import LN.Core.Worker
import LN.Host.Line
import LN.Host.Mem
import LN.LockFile
import LN.Root
import LN.Test.Journey
import LN.Test.World

/-!
Tests for #159: capability declarations and append-only `caps.lock`, `Worker` monad,
`MemHost`, deterministic `Line` protocol host, `World`/`explore` deterministic replay,
`Examples.Simple` full-app journey, and `Examples.NoProofCounter` (zero separate view proof).
-/

namespace Tests

open LN LN.Test

/-! ## Small helper apps for timer and replay-determinism tests -/

private inductive TimerMsg where
  | start
  | done
  deriving DecidableEq, Repr

private def timerApp : App UI Bool TimerMsg where
  init := (false, .none)
  update
    | .start, _ => (true, [.after 250 .done])
    | .done, _ => (false, .none)
  view _ busy :=
    Html.identified "timer-root" <| .col
      [ .identified "timer-state" <| .text (if busy then "waiting" else "idle") .body
      , .identified "timer-btn" <| .button "Go" .primary (if busy then none else some .start) ]

private inductive BugMsg where
  | inc
  | trip
  | reset
  deriving DecidableEq, Repr

private def buggyApp : App UI (Nat × Bool) BugMsg where
  init := ((0, false), .none)
  update
    | .inc, (n, bad) => ((n + 1, bad), .none)
    | .trip, (n, _) => ((n, n ≥ 2), .none)
    | .reset, _ => ((0, false), .none)
  view _ s :=
    Html.identified "bug-root" <| .col
      [ .identified "bug-val" <| .text s!"{s.1}" .body
      , .identified "bug-inc" <| .button "Inc" .primary (some .inc)
      , .identified "bug-trip" <| .button "Trip" .destructive (some .trip)
      , .identified "bug-reset" <| .button "Reset" .plain (some .reset) ]

private def buggyInv (h : MemHost UI (Nat × Bool) BugMsg) : Except String Unit :=
  check (!h.model.2) s!"invariant tripped at count {h.model.1}"

private def simpleOpeningInv (h : MemHost UI Examples.Simple.Model Examples.Simple.Msg) :
    Except String Unit :=
  check (h.model.opening == !h.pendingCalls.isEmpty)
    s!"opening={h.model.opening} mismatched pendingCalls={h.pendingCalls.length}"

public def memHost : List Case := [
  test "mem.caps-lock" do
    let some root ← LN.findRoot | throw (IO.userError "no ln.lock found")
    let lockText ← IO.FS.readFile (root / "caps.lock")
    -- Compatible with repo-wide `LN.LockFile` parser
    match LN.LockFile.parse lockText with
    | .ok _ => pure ()
    | .error e => throw (IO.userError s!"caps.lock rejected by LockFile.parse: {e}")
    -- Parse and verify against declared `Caps.registry`
    let locked ← match Cap.parseLock lockText with
      | .ok es => pure es
      | .error e => throw (IO.userError s!"caps.lock parse error: {e}")
    let current := Caps.registry.map (·.golden.lockEntry)
    checkEq "caps.lock matches Caps.registry" (locked.map (·.line)) (current.map (·.line))
    match Cap.checkRegistry locked Caps.registry with
    | .ok () => pure ()
    | .error e => throw (IO.userError s!"caps.lock check failed: {e}")
    -- Derived codec roundtrips and default fakes
    let url := "https://leannative.com"
    checkEq "openUrl codec" (Caps.openUrl.decodeReq (Caps.openUrl.encodeReq url)) (some url)
    check (Caps.openUrl.defaultFake.2 (Caps.openUrl.encodeReq url) == .ok (Caps.openUrl.encodeResp true))
      "openUrl fake did not return encoded true"
    checkEq "kvGet codec" (Caps.kvGet.decodeResp (Caps.kvGet.encodeResp (some "v"))) (some (some "v"))
    -- Positive: appending a brand-new CapId passes
    let extraCap : Cap.LockEntry :=
      { id := ⟨0x0301⟩, name := "echo", layout := "string->string"
        layoutHash := fnv64Hex "echo", reqHex := hexEncode (Codec.alone "hi")
        respHex := hexEncode (Codec.alone "hi") }
    match Cap.checkAppendOnly locked (locked ++ [extraCap]) with
    | .ok () => pure ()
    | .error e => throw (IO.userError s!"append of new CapId refused: {e}")
    -- Negative tests: mutating layout, hash, golden bytes, name, deleting, reordering, duplicates
    let first :: rest := locked | throw (IO.userError "caps.lock is empty")
    let mutations : List (String × List Cap.LockEntry) :=
      [ ("changed layout", { first with layout := "string->nat" } :: rest)
      , ("changed hash", { first with layoutHash := "0000000000000000" } :: rest)
      , ("changed req golden", { first with reqHex := "00" } :: rest)
      , ("changed resp golden", { first with respHex := "00" } :: rest)
      , ("renamed under same id", { first with name := "open2" } :: rest)
      , ("deleted entry", rest)
      , ("reordered entries", locked.reverse)
      , ("duplicate CapId", locked ++ [first])
      , ("duplicate name", locked ++ [{ extraCap with name := first.name }]) ]
    for (label, bad) in mutations do
      match Cap.checkAppendOnly locked bad with
      | .ok () => throw (IO.userError s!"append-only check accepted mutation: {label}")
      | .error _ => pure (),

  test "mem.worker" do
    let env0 : Worker.Env :=
      { topics := [("events", ["ab".toUTF8, "cde".toUTF8])]
        fakes := Caps.defaultFakes }
    -- Write, read, and chunk-stream a file off the main loop
    let prog : Worker (Nat × Nat × Bool) := do
      Worker.writeFile "note.txt" "hello!".toUTF8
      let bytes ← Worker.readFile "note.txt"
      if bytes != "hello!".toUTF8 then Worker.fail CapError.decode
      let fileChunks ← Worker.streamFile "note.txt" 2
      let streamChunks ← Worker.withStream "events" fun h => Worker.streamAll h 10 10
      Worker.sleep 40
      let ok ← Worker.callCap Caps.openUrl "https://leannative.com"
      return (fileChunks, streamChunks, ok)
    let (res, env1) := Worker.run env0 100 prog
    checkEq "worker result" res.toOption (some (3, 2, true))
    checkEq "worker clock" env1.clockMs 40
    checkEq "worker emitted" (env1.emitted.map hexEncode)
      (["he".toUTF8, "ll".toUTF8, "o!".toUTF8, "ab".toUTF8, "cde".toUTF8].map hexEncode)
    checkEq "worker closed stream" env1.closedHandles [0]
    checkEq "worker no leaked open stream" env1.openStreams.length 0
    -- Structured stream cleanup on failure
    let failProg : Worker Unit := Worker.withStream "events" fun _ => .fail CapError.missing
    let (failRes, envFail) := Worker.run env0 10 failProg
    check (match failRes with | .error e => e == CapError.missing | .ok _ => false)
      "fail result not preserved"
    checkEq "stream closed on fail" envFail.closedHandles [0]
    checkEq "openStreams empty on fail" envFail.openStreams.length 0,

  test "mem.line-protocol" do
    let script :=
      [ "START"
      , "STATE"
      , "TOUCH 0 0.0.1.2 0 -"  -- tap +1 on Simple
      , "TOUCH 1 0.3.0 0 -"    -- tap leannative.com
      , "DRAIN"
      , "ENV 1024 1"
      , "EVENT zz"
      , "STATE"
      , "QUIT"
      , "STATE" ]
    let out1 := Host.Line.runScript Examples.Simple.app script {} Caps.defaultFakes
    let out2 := Host.Line.runScript Examples.Simple.app script {} Caps.defaultFakes
    checkEq "line protocol deterministic" out1 out2
    check (out1.any (·.startsWith "PRESENT 0 ")) "missing initial PRESENT"
    check (out1.any (·.startsWith "CALL 0 257 ")) "missing typed CALL for openUrl (0x101 = 257)"
    check (out1.contains "ERROR bad-event") "malformed EVENT not rejected"
    check (out1.contains "BYE") "missing BYE"
    check (out1.contains "ERROR halted") "post-QUIT command not refused"
    -- Virtual clock TICK test on timerApp
    let tOut := Host.Line.runScript timerApp ["TOUCH 0 1 0 -", "TICK 249", "TICK 1", "STATE"]
    check (tOut.any (·.startsWith "TIMER 0 250")) "missing TIMER 0 250"
    check (tOut.any (·.startsWith "PRESENT 2 ")) "timer tick did not redraw frame 2"
    check (tOut.any (·.startsWith "STATE frame=2 now=250 ")) "virtual clock did not reach 250ms",

  test "mem.world-explore-simple" do
    let h0 := MemHost.start Examples.Simple.app {} Caps.defaultFakes
    let adv := advertisedEvents uiBodies h0.wire h0.frame
    check (!adv.isEmpty) "Simple initial view advertised no events"
    for e in adv do
      check (h0.wire.advertises e) "advertisedEvents emitted an unadvertised event"
    let cfg : ExploreConfig UI :=
      { fakes := Caps.defaultFakes, bodies := uiBodies, maxStates := 25, steps := 60 }
    let bfs := exploreAll Examples.Simple.app cfg simpleOpeningInv
    checkEq "exploreAll failure" bfs.failure none
    check (bfs.eventsWalked ≥ adv.length) "exploreAll did not walk every initial advertised event"
    let seeded := explore Examples.Simple.app cfg 20261221 simpleOpeningInv
    checkEq "seeded explore failure" seeded.failure none
    check (seeded.stepsRun == 60) "seeded explore stopped early",

  test "mem.explore-replay-determinism" do
    let cfg : ExploreConfig UI := { bodies := uiBodies, steps := 40 }
    let some f := exploreMany buggyApp cfg 7 50 buggyInv
      | throw (IO.userError "exploreMany did not find planted bug")
    check (f.trace.length == f.step) "trace length mismatch"
    for i in [0:3] do
      let replay := explore buggyApp cfg f.seed buggyInv
      checkEq s!"replay {i + 1}" replay.failure (some f),

  Examples.Simple.tour.toCase "mem.simple-journey" Examples.Simple.app,

  Examples.NoProofCounter.journey.toCase "mem.noproof-counter" Examples.NoProofCounter.app,

  test "mem.simple-app-and-noproof-spec" do
    -- Both apps satisfy their `Spec` via `Rt.Spec.trace_origin` (Simple via `ui_sat`, NoProofCounter without it)
    let _ := @Examples.Simple.spec.trace_origin
    let _ := @Examples.NoProofCounter.spec.trace_origin
    let h0 := MemHost.start Examples.Simple.app {} Caps.defaultFakes
    checkEq "Simple valid" (h0.view.fault?.map Problem.message) none
    -- Next-frame double tap on `open` is guarded by app-side `opening` busy flag
    let h1 ← match h0.touch Examples.Simple.app [0, 3, 0] 0 (Codec.alone ()) with
      | .ok h => pure h
      | .error e => throw (IO.userError e)
    checkEq "first tap opened pending call" h1.pendingCalls.length 1
    checkEq "model busy" h1.model.opening true
    let h2 := h1.drainCalls Examples.Simple.app
    checkEq "reply cleared busy" h2.model.opening false
    checkEq "status updated" h2.model.status s!"opened {Examples.Simple.site}"
]

end Tests
