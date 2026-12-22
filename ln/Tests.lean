module

public import LN.Test
import Tests.Archive
import Tests.Doctor
public import Tests.Framework
import Tests.Gates
import Tests.Lock
import Tests.Runtime
import Tests.UI

/-! Every case `lake exe lntest` runs, in this order. -/

namespace Tests

public def cases : List LN.Test.Case := framework ++ lock ++ doctor ++ archive ++ runtime ++ ui ++ gates

end Tests
