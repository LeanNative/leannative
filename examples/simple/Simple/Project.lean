import LeanNativeShell.Manifest

/-! Simple's Xcode project: `lake exe ios-project` writes its XcodeGen spec (framework/native/ci/build-ios runs
it). The app never imports this module, so none of it is in the app. -/

open LeanNativeShell

def manifest : Manifest where
  name := "Simple"
  displayName := "Simple"
  bundleId := "art.fralex.leannative.simple"
  -- the only capability the app calls: the shell gets no other, and links no framework it would need
  uses := ["open"]
  -- the journey only: the test kit's driver, no Objective-C tests of its own
  uiTests := some { sources := [] }

-- with its argument written out: LeanCov arms an executable's `main` when it stages the package, and armed, a
-- point-free `def main := manifest.main` no longer has main's type
def main (args : List String) : IO UInt32 := manifest.main args
