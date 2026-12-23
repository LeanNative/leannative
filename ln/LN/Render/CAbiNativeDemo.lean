module

public import Examples.NativeDemo
public import LN.Render.CAbi

/-! C-callable ABI exports for `Examples.NativeDemo`. -/

public section

namespace LN.Render.CAbiNativeDemo

open LN LN.Render LN.Render.CAbi

initialize nativeDemoSessions : SessionTable Examples.NativeDemo.Model Examples.NativeDemo.Msg ← IO.mkRef #[]

@[export ln_nativedemo_init]
def lnNativeDemoInit (width : UInt32) (dark : UInt8) : IO UInt64 :=
  allocSession nativeDemoSessions (Session.init Examples.NativeDemo.app { width, dark := dark != 0 })

@[export ln_nativedemo_take_patches]
def lnNativeDemoTakePatches (handle : UInt64) : IO ByteArray :=
  withSession nativeDemoSessions handle Session.takePatches

@[export ln_nativedemo_step_event]
def lnNativeDemoStepEvent (handle : UInt64) (eventBytes : ByteArray) : IO ByteArray :=
  match Event.decode eventBytes with
  | none => pure encodeError
  | some ev => withSession nativeDemoSessions handle (Session.stepInput Examples.NativeDemo.app · (.event ev))

@[export ln_nativedemo_reply_cap]
def lnNativeDemoReplyCap (handle : UInt64) (callId : UInt64) (isOk : UInt8) (errCode : UInt32)
    (payload : ByteArray) : IO ByteArray :=
  let res : Result := if isOk != 0 then .ok payload else .error ⟨errCode⟩
  withSession nativeDemoSessions handle (Session.stepInput Examples.NativeDemo.app · (.signal callId.toNat (.reply res)))

@[export ln_nativedemo_fire_timer]
def lnNativeDemoFireTimer (handle : UInt64) (timerId : UInt64) : IO ByteArray :=
  withSession nativeDemoSessions handle (Session.stepInput Examples.NativeDemo.app · (.signal timerId.toNat .tick))

@[export ln_nativedemo_emit_sub]
def lnNativeDemoEmitSub (handle : UInt64) (subId : UInt64) (payload : ByteArray) : IO ByteArray :=
  withSession nativeDemoSessions handle (Session.stepInput Examples.NativeDemo.app · (.sub subId.toNat payload))

@[export ln_nativedemo_set_env]
def lnNativeDemoSetEnv (handle : UInt64) (width : UInt32) (dark : UInt8) : IO ByteArray :=
  withSession nativeDemoSessions handle (Session.stepInput Examples.NativeDemo.app · (.env { width, dark := dark != 0 }))

@[export ln_nativedemo_drain_asks]
def lnNativeDemoDrainAsks (handle : UInt64) : IO ByteArray :=
  withSession nativeDemoSessions handle Session.drainAsks

@[export ln_nativedemo_free]
def lnNativeDemoFree (handle : UInt64) : IO Unit :=
  freeSession nativeDemoSessions handle

end LN.Render.CAbiNativeDemo
