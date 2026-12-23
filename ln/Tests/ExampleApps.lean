module

public import LN.Test
import Examples.BluetoothAuth
import Examples.NativeDemo
import LN.Host.Mem
import LN.Render.CAbiBluetoothAuth
import LN.Render.CAbiNativeDemo
import LN.Render.Diff
import LN.Render.Wire
import LN.Test.Journey
import LN.Test.World

/-!
End-to-end Lean tests for the ported `Examples.BluetoothAuth` and `Examples.NativeDemo` apps:
- Bluetooth SIG 2A37 Heart Rate Measurement parser unit tests
- `Spec` (`ui_sat`) proof witnesses (`trace_origin`)
- Pure `MemHost` journeys (`tour`, `tourAbsent`, `tourDropsAndLock`, `demoTour`, `widgetsAndProbesTour`, `columnsAndLetterTour`)
- `LN.Render.diff` / `applyPatches` / `Patch.encodeList` round-trip across app state transitions
- `CAbiBluetoothAuth` and `CAbiNativeDemo` wire sessions (`step_event`, `reply_cap`, `fire_timer`, `emit_sub`, `drain_asks`)
- Seeded `World.explore` over advertised events
-/

namespace Tests

open LN LN.Render LN.Test

private def checkTransition {Model Msg : Type} (label : String) (view : Env → Model → Html Msg)
    (m0 m1 : Model) : IO Unit := do
  let v0 := view {} m0
  let v1 := view {} m1
  checkEq s!"{label}: v0 fault?" (v0.fault?.map Problem.message) none
  checkEq s!"{label}: v1 fault?" (v1.fault?.map Problem.message) none
  let w0 := v0.toWire
  let w1 := v1.toWire
  let ps := diff w0 w1
  let enc := Patch.encodeList ps
  check (Patch.decodeList enc == some ps) s!"{label}: patch list roundtrip failed"
  check (applyPatches ps w0 == some w1) s!"{label}: applyPatches failed"

private def btAuthInv (h : MemHost UI Examples.BluetoothAuth.Model Examples.BluetoothAuth.Msg) :
    Except String Unit := do
  if !h.model.unlocked then
    check h.model.sensor.isNone "locked model still holds a connected sensor"
    check h.model.bpm.isNone "locked model still shows BPM"
    check h.subs.isEmpty "locked model still has active BLE subscriptions"

private def nativeDemoInv (h : MemHost UI Examples.NativeDemo.Model Examples.NativeDemo.Msg) :
    Except String Unit := do
  check (h.view.fault?.isNone) "NativeDemo view became invalid during exploration"

public def exampleApps : List Case := [
  test "examples.bluetooth-auth.heart-rate-parser" do
    -- 8-bit format (flags bit 0 = 0)
    checkEq "8-bit 72 bpm" (Examples.BluetoothAuth.parseHeartRate ⟨#[0x00, 72]⟩) (some 72)
    checkEq "8-bit 180 bpm with extra flags" (Examples.BluetoothAuth.parseHeartRate ⟨#[0x16, 180, 0x01, 0x02]⟩) (some 180)
    -- 16-bit LE format (flags bit 0 = 1)
    checkEq "16-bit 260 bpm" (Examples.BluetoothAuth.parseHeartRate ⟨#[0x01, 0x04, 0x01]⟩) (some 260)
    -- Short / malformed packets
    checkEq "empty" (Examples.BluetoothAuth.parseHeartRate ⟨#[]⟩) none
    checkEq "1 byte" (Examples.BluetoothAuth.parseHeartRate ⟨#[0x00]⟩) none
    checkEq "16-bit missing high byte" (Examples.BluetoothAuth.parseHeartRate ⟨#[0x01, 0x48]⟩) none,

  Examples.BluetoothAuth.tour.toCase "examples.bluetooth-auth.journey-happy" Examples.BluetoothAuth.app,
  Examples.BluetoothAuth.tourAbsent.toCase "examples.bluetooth-auth.journey-absent" Examples.BluetoothAuth.app,
  Examples.BluetoothAuth.tourDropsAndLock.toCase "examples.bluetooth-auth.journey-drops-and-lock" Examples.BluetoothAuth.app,

  Examples.NativeDemo.demoTour.toCase "examples.native-demo.journey-demo" Examples.NativeDemo.app,
  Examples.NativeDemo.widgetsAndProbesTour.toCase "examples.native-demo.journey-widgets-probes" Examples.NativeDemo.app,
  Examples.NativeDemo.columnsAndLetterTour.toCase "examples.native-demo.journey-columns-letter" Examples.NativeDemo.app,

  test "examples.specs-and-reconciler" do
    -- Verify both apps satisfy `Spec` via `ui_sat`
    let _ := @Examples.BluetoothAuth.spec.trace_origin
    let _ := @Examples.NativeDemo.spec.trace_origin
    -- BluetoothAuth reconciler transitions
    let b0 : Examples.BluetoothAuth.Model := {}
    let b1 : Examples.BluetoothAuth.Model := { unlocked := true, bleState := "on", status := "unlocked" }
    let b2 : Examples.BluetoothAuth.Model :=
      { b1 with sensor := some ("s1", "LeanNative HR"), remembered := some "LeanNative HR", bpm := some 72, readings := 1 }
    let b3 : Examples.BluetoothAuth.Model := { b2 with bpm := some 77, readings := 2 }
    checkTransition "btauth lock->unlock" Examples.BluetoothAuth.view b0 b1
    checkTransition "btauth unlock->connected" Examples.BluetoothAuth.view b1 b2
    checkTransition "btauth beat->beat" Examples.BluetoothAuth.view b2 b3
    checkTransition "btauth connected->locked" Examples.BluetoothAuth.view b3 b0
    -- NativeDemo reconciler transitions
    let n0 : Examples.NativeDemo.Model := {}
    let n1 : Examples.NativeDemo.Model := { tab := 1, fee := 2, copies := 4, alertsEnabled := true, details := true }
    let n2 : Examples.NativeDemo.Model := { n1 with sheet := true }
    let n3 : Examples.NativeDemo.Model := { n1 with pushed := true }
    let n4 : Examples.NativeDemo.Model := { n1 with alert := true }
    let n5 : Examples.NativeDemo.Model := { tab := 2, log := ["Refresh status: ok"] }
    let n6 : Examples.NativeDemo.Model := { columns := some 1, box := 1, item := 3 }
    let n7 : Examples.NativeDemo.Model := { letter := some true, asked := ["/img-plain"] }
    checkTransition "nativedemo demo->widgets" Examples.NativeDemo.view n0 n1
    checkTransition "nativedemo widgets->sheet" Examples.NativeDemo.view n1 n2
    checkTransition "nativedemo sheet->pushed" Examples.NativeDemo.view n2 n3
    checkTransition "nativedemo widgets->alert" Examples.NativeDemo.view n1 n4
    checkTransition "nativedemo widgets->probes" Examples.NativeDemo.view n1 n5
    checkTransition "nativedemo probes->columns" Examples.NativeDemo.view n5 n6
    checkTransition "nativedemo columns->letter" Examples.NativeDemo.view n6 n7,

  test "examples.cabi-bluetooth-auth-roundtrip" do
    let h ← LN.Render.CAbiBluetoothAuth.lnBtAuthInit 390 0 1
    check (h != 0) "lnBtAuthInit returned 0"
    try
      let initBytes ← LN.Render.CAbiBluetoothAuth.lnBtAuthTakePatches h
      check (initBytes.size > 4 && initBytes[0]! == 1 && initBytes[1]! == 0) "bad btauth init header"
      let some (f0, j0) := Codec.nat.get initBytes 2 | throw (IO.userError "bad btauth frame0")
      let some ([.replaceRoot w0], _) := (Codec.list (α := Patch UI)).get initBytes j0
        | throw (IO.userError "expected replaceRoot")
      -- Tap Unlock (id "unlock")
      let some unlockPlaces := findIdPlaces? w0 "unlock" | throw (IO.userError "missing unlock button")
      let some evUnlock := w0.touch? f0 unlockPlaces 0 (Codec.alone ()) | throw (IO.userError "touch unlock failed")
      let _ ← LN.Render.CAbiBluetoothAuth.lnBtAuthStepEvent h evUnlock.encode
      let asks1 ← LN.Render.CAbiBluetoothAuth.lnBtAuthDrainAsks h
      check (asks1.size > 3 && asks1[0]! == 1 && asks1[1]! == 1 && asks1[2]! == 0) "expected 1 auth ask"
      -- Reply ok (true, "") to callId 0 -> triggers ble.state (id 1) + kv.get (id 2)
      let rAuth ← LN.Render.CAbiBluetoothAuth.lnBtAuthReplyCap h 0 1 0 (Caps.auth.encodeResp (true, ""))
      check (rAuth.size > 4 && rAuth[1]! == 0) "auth reply did not present"
      let asks2 ← LN.Render.CAbiBluetoothAuth.lnBtAuthDrainAsks h
      check (asks2.size > 3 && asks2[0]! == 1 && asks2[1]! == 2) "expected 2 asks (ble.state + kv.get)"
      let _ ← LN.Render.CAbiBluetoothAuth.lnBtAuthReplyCap h 1 1 0 (Caps.bleState.encodeResp "poweredOn")
      let rKv ← LN.Render.CAbiBluetoothAuth.lnBtAuthReplyCap h 2 1 0 (Caps.kvGet.encodeResp none)
      let some (f3, j3) := Codec.nat.get rKv 2 | throw (IO.userError "bad f3")
      check (f3 > f0) "frame did not advance"
      let _ := j3
      -- Now simulate connect + subscription beat via emitSub
      let wMon := (Examples.BluetoothAuth.view {} { unlocked := true, testMode := true, bleState := "on", status := "unlocked" }).toWire
      let some connPlaces := findIdPlaces? wMon "connect" | throw (IO.userError "missing connect")
      let some evConn := wMon.touch? f3 connPlaces 0 (Codec.alone ()) | throw (IO.userError "touch connect failed")
      let _ ← LN.Render.CAbiBluetoothAuth.lnBtAuthStepEvent h evConn.encode
      let _ ← LN.Render.CAbiBluetoothAuth.lnBtAuthDrainAsks h
      -- callId 3 is ble.connect; replying ok emits kv.set (id 4) + listen ble.measurements (id 5)
      let _ ← LN.Render.CAbiBluetoothAuth.lnBtAuthReplyCap h 3 1 0
        (Caps.bleConnect.encodeResp (true, ("fake-heart-rate-sensor", "LeanNative HR")))
      let asks3 ← LN.Render.CAbiBluetoothAuth.lnBtAuthDrainAsks h
      check (asks3.size > 3 && asks3[0]! == 1 && asks3[1]! == 2) "expected kv.set + listen asks"
      -- Emit a BPM beat on subId 5
      let rBeat ← LN.Render.CAbiBluetoothAuth.lnBtAuthEmitSub h 5 (Examples.BluetoothAuth.beatPayload 75)
      check (rBeat.size > 4 && rBeat[0]! == 1 && rBeat[1]! == 0) "emitSub did not present"
    finally
      LN.Render.CAbiBluetoothAuth.lnBtAuthFree h,

  test "examples.cabi-native-demo-timer-roundtrip" do
    let h ← LN.Render.CAbiNativeDemo.lnNativeDemoInit 390 0
    check (h != 0) "lnNativeDemoInit returned 0"
    try
      let initBytes ← LN.Render.CAbiNativeDemo.lnNativeDemoTakePatches h
      let some (f0, j0) := Codec.nat.get initBytes 2 | throw (IO.userError "bad nativedemo frame0")
      let some ([.replaceRoot w0], _) := (Codec.list (α := Patch UI)).get initBytes j0
        | throw (IO.userError "expected replaceRoot")
      let some startPlaces := findIdPlaces? w0 "startTicks" | throw (IO.userError "missing startTicks")
      let some evStart := w0.touch? f0 startPlaces 0 (Codec.alone ()) | throw (IO.userError "touch startTicks failed")
      let _ ← LN.Render.CAbiNativeDemo.lnNativeDemoStepEvent h evStart.encode
      let asks ← LN.Render.CAbiNativeDemo.lnNativeDemoDrainAsks h
      -- tag 3 = Ask.timer
      check (asks.size > 3 && asks[0]! == 1 && asks[1]! == 1 && asks[2]! == 3) "expected 1 timer ask"
      let rTick ← LN.Render.CAbiNativeDemo.lnNativeDemoFireTimer h 0
      check (rTick.size > 4 && rTick[0]! == 1 && rTick[1]! == 0) "fireTimer did not present"
    finally
      LN.Render.CAbiNativeDemo.lnNativeDemoFree h,

  test "examples.world-explore-both" do
    let btCfg : ExploreConfig UI :=
      { fakes := Examples.BluetoothAuth.happyFakes none, bodies := uiBodies, maxStates := 20, steps := 50 }
    let btRes := explore Examples.BluetoothAuth.app btCfg 20261223 btAuthInv
    checkEq "BluetoothAuth explore failure" btRes.failure none
    let ndCfg : ExploreConfig UI :=
      { fakes := Examples.NativeDemo.defaultFakes, bodies := uiBodies, maxStates := 20, steps := 40 }
    let ndRes := explore Examples.NativeDemo.app ndCfg 20261223 nativeDemoInv
    checkEq "NativeDemo explore failure" ndRes.failure none
]

end Tests
