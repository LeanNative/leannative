import LeanNative.AppSpec
import LeanNative.HostRuntime
import LeanNative.Native
import LeanNativeShell.Manifest
import LeanNativeShell.HvcTable

/-! # App / Renderer / Host (Unikernel) abstraction tests

Verifies `AppSpec`, single-threaded `CooperativeRuntime` (`IO.Ref` only, zero threads),
`Native.App.toHostApp` bridging, `Manifest.toAppSpec` / `AppleManifest`, `HvcTable`
1:1 coverage, `UnikernelManifest.validate`, `compilePolicy`, and freestanding C header
compilation via `/usr/bin/clang -fsyntax-only -ffreestanding`. -/

namespace LeanNativeTest.AppAbstraction
open Lean LeanNative LeanNativeShell

def check (failures : IO.Ref Nat) (name : String) (ok : Bool) (why : String := "") : IO Unit := do
  if ok then IO.println s!"ok   {name}"
  else IO.println s!"FAIL {name}{if why.isEmpty then "" else s!": {why}"}"; failures.modify (· + 1)

def has (haystack needle : String) : Bool := (haystack.splitOn needle).length > 1

def seqOf (reply : String) : Option Nat :=
  (Json.parse reply).toOption.bind fun j => (j.getObjValAs? Nat "seq").toOption

def answered (act : IO String) : IO String := do
  try act catch e => pure s!"threw: {e}"

structure Model where
  applied : List Nat := []
  taps : Nat := 0

inductive Host where
  | answer (n : Nat)

inductive Msg where
  | host (h : Host)
  | tap

inductive Cmd where
  | keep
  | boom (why : String)
  | note (n : Nat)
  | reqCap (name : String)

def update : Msg → Model → Model
  | .host (.answer n), m => { m with applied := m.applied ++ [n] }
  | .tap, m => { m with taps := m.taps + 1 }

def cmds : Msg → Model → List Cmd
  | .host (.answer n), _ => if n % 2 == 1 then [.boom s!"answer {n}", .note n] else [.note n]
  | .tap, _ => [.boom "tap", .note 100]

def view (m : Model) : Html Msg :=
  .col [.text s!"applied {m.applied} taps {m.taps}" .body, .button "Tap" .plain (some .tap)]

def isSortedUnique : List UInt16 → Bool
  | [] => true
  | [_] => true
  | a :: b :: rest => a < b && isSortedUnique (b :: rest)

def testCooperativeRuntime (failures : IO.Ref Nat) : IO Unit := do
  let check := check failures
  let fx ← IO.mkRef (none : Option (HostEffects Host))
  let noted ← IO.mkRef (#[] : Array Nat)
  let app : HostApp Model Msg Cmd Host :=
    { init := {}, update, view, cmds, host := Msg.host
      perform := fun c e => match c with
        | .keep => fx.set (some e)
        | .boom why => throw (IO.userError why)
        | .note n => noted.modify (·.push n)
        | .reqCap name => e.cap name Json.null (fun j => .answer (if j.isNull then 99 else 42))
      boot := [.boom "boot", .keep]
      system := fun _ => some (.answer 7) }
  let rt ← cooperativeRuntime app
  let started ← answered rt.start
  check "coop: start answers view despite boot throw" (has started "applied [] taps 0")
  let some e ← fx.get | check "coop: sibling boot cmd after throw ran" false
  check "coop: sibling boot cmd after throw ran" true
  -- Repeated start does not re-run boot
  let boots ← IO.mkRef 0
  let bootRt ← cooperativeRuntime
    { init := {}, update, view, cmds, host := Msg.host
      perform := fun _ _ => boots.modify (· + 1)
      boot := [.keep] }
  discard <| bootRt.start
  discard <| bootRt.start
  check "coop: repeated start does not re-run boot" ((← boots.get) == 1)
  -- stepOnce processes FIFO one host answer at a time
  e.post (.answer 1)
  e.post (.answer 2)
  let stepped1 ← rt.stepOnce
  check "coop: stepOnce returns true when inbox non-empty" stepped1
  check "coop: stepOnce applied only first queued answer" ((← noted.get) == #[1])
  let drained ← answered rt.drain
  check "coop: drain applies remaining queued answer" (has drained "applied [1, 2] taps 0" && seqOf drained == some 2)
  let steppedEmpty ← rt.stepOnce
  check "coop: stepOnce returns false when inbox empty" (!steppedEmpty)
  -- Event and system event isolate perform exceptions
  let tapped ← answered (rt.event "{\"seq\":2,\"path\":[1],\"event\":{\"k\":\"click\"}}")
  check "coop: event isolates perform exception" (has tapped "applied [1, 2] taps 1")
  let sys ← answered (rt.system "{}")
  check "coop: system isolates perform exception" (has sys "applied [1, 2, 7] taps 1")
  check "coop: sibling commands ran after event & system throws" ((← noted.get) == #[1, 2, 100, 7])
  -- Queued answer behind a failing answer still runs
  e.post (.answer 6)
  e.post (.answer 9)
  e.post (.answer 8)
  let drained2 ← answered rt.drain
  check "coop: drain applies answers behind failure" (has drained2 "applied [1, 2, 7, 6, 9, 8] taps 1")
  -- Cap request -> pendingCaps -> malformed ignored -> valid capResult -> drain
  let capRt ← cooperativeRuntime
    { init := {}, update, view, cmds, host := Msg.host
      perform := fun _ eff => eff.cap "device" Json.null (fun j => .answer (if j.isNull then 99 else 42))
      boot := [.reqCap "device"] }
  let capStart ← capRt.start
  let pending1 ← capRt.pendingCaps
  check "coop: start reply carries cap request and pendingCaps tracks it"
    (has capStart "\"name\":\"device\"" && pending1.size == 1 && pending1[0]!.id == 0)
  capRt.capResult "not-json"
  capRt.capResult "{\"result\":\"oops\"}"
  let stillPending ← capRt.pendingCaps
  let afterBad ← capRt.drain
  check "coop: malformed capResult does not corrupt cap #0"
    (stillPending.size == 1 && !has afterBad "99")
  capRt.capResult "{\"id\":0,\"result\":{\"ok\":true}}"
  let pendingAfter ← capRt.pendingCaps
  let afterGood ← capRt.drain
  check "coop: valid capResult clears pendingCaps and wakes continuation"
    (pendingAfter.isEmpty && has afterGood "42")
  -- HostEffects.pollCaps drains outgoing queue
  let pollRtFx ← IO.mkRef (none : Option (HostEffects Host))
  let pollRt ← cooperativeRuntime
    { init := {}, update, view, cmds, host := Msg.host
      perform := fun _ eff => do
        pollRtFx.set (some eff)
        eff.cap "timezone" Json.null (fun _ => .answer 5)
      boot := [.keep] }
  let _ ← pollRt.start
  if let some pe ← pollRtFx.get then
    pe.cap "device" Json.null (fun _ => .answer 6)
    let polled ← pe.pollCaps
    check "coop: HostEffects.pollCaps drains queued cap requests"
      (polled.size == 1 && polled[0]!.name == "device")
  else
    check "coop: HostEffects.pollCaps drains queued cap requests" false
  -- Native.App.toHostApp bridge runs in CooperativeRuntime without threading
  let askResult ← IO.mkRef ""
  let nativeApp : Native.App Model Msg Cmd Host :=
    { init := {}, update, view, cmds, host := Msg.host
      perform := fun _ eff => do
        let t ← eff.ask "device" Json.null
        askResult.set t.get.compress
      boot := [.keep] }
  let bridgedRt ← cooperativeRuntime nativeApp.toHostApp
  let _ ← bridgedRt.start
  check "native: App.toHostApp bridges cleanly and returns unsupported for ask"
    (has (← askResult.get) "unsupported-cooperative")

def testManifestAndAppSpec (failures : IO.Ref Nat) : IO Unit := do
  let check := check failures
  let m : AppleManifest :=
    { name := "Winnow"
      displayName := "Winnow"
      bundleId := "art.fralex.winnow"
      version := .settings "1.2.3" "45"
      uses := ["auth", "keychain.*", "ble.*"]
      unlisted := ["cloudkit.*"] }
  let spec := m.toAppSpec
  check "manifest: toAppSpec projects portable fields"
    (spec.name == "Winnow"
      && spec.displayName == "Winnow"
      && spec.bundleId == "art.fralex.winnow"
      && spec.version == .settings "1.2.3" "45"
      && spec.uses == ["auth", "keychain.*", "ble.*"]
      && spec.unlisted == ["cloudkit.*"])
  let fixedRoundTrip := Version.ofAppVersion (Version.fixed "0.2.0" "9").toAppVersion
  let fixedOk := match fixedRoundTrip with | .fixed "0.2.0" "9" => true | _ => false
  check "manifest: Version <-> AppVersion round-trips" fixedOk

def testHvcTableAndPolicy (failures : IO.Ref Nat) : IO Unit := do
  let check (name : String) (ok : Bool) (why : String := "") := check failures name ok why
  check "hvc: HvcTable.problems == []" HvcTable.problems.isEmpty s!"{HvcTable.problems}"
  check "hvc: covers all LeanNativeShell.capabilities" (hvcTable.length == capabilities.length)
  let winnowSpec : AppSpec :=
    { name := "Winnow"
      displayName := "Winnow"
      bundleId := "art.fralex.winnow"
      uses := ["auth", "keychain.*", "ble.*"] }
  let winnowMan : UnikernelManifest := { app := winnowSpec }
  match compilePolicy winnowMan with
  | .error e => check "hvc: Winnow policy compiles" false e
  | .ok pol =>
    let hasName (n : String) := pol.entries.any (·.name == n)
    check "hvc: Winnow policy allows auth, auth.end, keychain.*, ble.*"
      (hasName "auth" && hasName "auth.end" && hasName "keychain.get"
        && hasName "keychain.protect" && hasName "ble.connect" && hasName "ble.write")
    check "hvc: Winnow policy denies http, cloudkit, push, documents"
      (!hasName "http.get" && !hasName "cloudkit.query" && !hasName "push.register" && !hasName "documents")
    check "hvc: Winnow opcodes are sorted and unique" (isSortedUnique pol.hvcOpcodes)
    let expectedMask := domainMask [.vault, .bt]
    check "hvc: Winnow s2mpuMask is strictly vault | bt"
      (pol.s2mpuMask == expectedMask
        && (pol.s2mpuMask &&& S2mpuDomain.modem.bit) == 0
        && (pol.s2mpuMask &&& S2mpuDomain.camera.bit) == 0
        && (pol.s2mpuMask &&& S2mpuDomain.wifi.bit) == 0
        && (pol.s2mpuMask &&& S2mpuDomain.ufs.bit) == 0
        && (pol.s2mpuMask &&& S2mpuDomain.usb.bit) == 0)
    let hdr := renderHvcHeader pol
    check "hvc: renderHvcHeader emits freestanding C defines and helper"
      (has hdr "#include <stdint.h>"
        && has hdr "#define LN_HVC_OP_AUTH "
        && has hdr "#define LN_HVC_OP_KEYCHAIN_GET "
        && has hdr "#define LN_HVC_OP_BLE_CONNECT "
        && has hdr "#define LN_HVC_ALLOW_MASK "
        && has hdr "#define LN_S2MPU_ALLOW_MASK "
        && has hdr "ln_hvc_req_t;"
        && has hdr "static inline int ln_hvc_allowed(uint16_t op)"
        && !has hdr "malloc"
        && !has hdr "stdio.h"
        && !has hdr "json"
        && !has hdr "JSON")
    -- Compile-check the emitted C header as freestanding C via stdin (no temp files)
    let child ← IO.Process.spawn
      { cmd := "/usr/bin/clang"
        args := #["-fsyntax-only", "-ffreestanding", "-Wall", "-Wextra", "-Werror", "-x", "c", "-"]
        stdin := .piped
        stdout := .piped
        stderr := .piped }
    let probe := hdr ++ "\nint _ln_check_header(uint16_t op) { return ln_hvc_allowed(op) && sizeof(ln_hvc_req_t) > 0 && sizeof(ln_hvc_rsp_t) > 0; }\n"
    let child ← (do
      let (stdin, child) ← child.takeStdin
      stdin.putStr probe
      stdin.flush
      pure child)
    let err ← child.stderr.readToEnd
    let rc ← child.wait
    check "hvc: emitted LNHvcCaps.h passes /usr/bin/clang -fsyntax-only -ffreestanding -Werror" (rc == 0) err
  -- Unknown capability rejection
  let badCap : UnikernelManifest := { app := { winnowSpec with uses := ["camera.scan"] } }
  check "hvc: compilePolicy rejects unknown capability"
    (match compilePolicy badCap with | .error e => has e "camera.scan" | .ok _ => false)
  let badFam : UnikernelManifest := { app := { winnowSpec with uses := ["nfc.*"] } }
  check "hvc: compilePolicy rejects unknown family"
    (match compilePolicy badFam with | .error e => has e "nfc.*" | .ok _ => false)
  -- Modem RFCFG carveout rejections (0x86000000..0x86BFFFFF)
  for addr in [0x86000000, 0x86800000, 0x86BFFFFF] do
    let m : UnikernelManifest := { app := winnowSpec, fixedBaseAddr? := some addr }
    check s!"hvc: validate rejects fixedBaseAddr? collision at {addr}"
      (match m.validate with | .error e => has e "0x86000000" | .ok () => false)
  let validBase : UnikernelManifest := { app := winnowSpec, fixedBaseAddr? := some 0x88000000 }
  check "hvc: validate accepts non-colliding fixedBaseAddr? 0x88000000"
    (match validBase.validate with | .ok () => true | .error _ => false)
  -- Overlapping sharedBlock & reserved blocks 0..7
  let overlap : UnikernelManifest := { app := winnowSpec, el1ArenaOffsetBlocks := 24, el1BlockCount := 24, sharedBlock := 30 }
  check "hvc: validate rejects sharedBlock overlapping EL1 arena"
    (match overlap.validate with | .error e => has e "overlaps EL1 arena" | .ok () => false)
  let lowShared : UnikernelManifest := { app := winnowSpec, sharedBlock := 4 }
  check "hvc: validate rejects sharedBlock in reserved blocks 0..7"
    (match lowShared.validate with | .error e => has e "0..7" | .ok () => false)
  let lowArena : UnikernelManifest := { app := winnowSpec, el1ArenaOffsetBlocks := 7 }
  check "hvc: validate rejects el1ArenaOffsetBlocks in reserved blocks 0..7"
    (match lowArena.validate with | .error e => has e "0..7" | .ok () => false)
  let badSafe : UnikernelManifest := { app := winnowSpec, safeTopPx := 2800, safeBottomPx := 2732 }
  check "hvc: validate rejects invalid safe area"
    (match badSafe.validate with | .error e => has e "safe area" | .ok () => false)

end LeanNativeTest.AppAbstraction

def main : IO UInt32 := do
  let failures ← IO.mkRef 0
  LeanNativeTest.AppAbstraction.testCooperativeRuntime failures
  LeanNativeTest.AppAbstraction.testManifestAndAppSpec failures
  LeanNativeTest.AppAbstraction.testHvcTableAndPolicy failures
  let n ← failures.get
  IO.println (if n == 0 then "app-abstraction: all passed" else s!"app-abstraction: {n} failed")
  return if n == 0 then 0 else 1
