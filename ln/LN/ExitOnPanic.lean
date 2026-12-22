module

public import Init.System.IO

/-!
Importing this ends the process at the first panic, with exit status 1 and the panic's message on stderr. Lean's
own default is to print the message and go on with a default value, so a test that panicked could still pass.
Only an executable's root imports it, and first: it takes effect before the initializers of the later imports run.
No library here does, for that would decide it for every app.
-/

namespace LN

/-- A function of the runtime; the `lean` command's own exit-on-panic option calls it too. -/
@[extern "lean_internal_set_exit_on_panic"]
opaque setExitOnPanic (exit : Bool) : BaseIO Unit

initialize setExitOnPanic true

end LN
