module

public import LN.Test
import LN.Tool.Facts

/-! `doctor`'s judgement on made-up facts, and the one reader of a tool's JSON. No case starts a process. -/

namespace Tests

open LN.Test LN.Tool

def hash (c : Char) (digits : Nat) : String := "".pushn c digits

def pinnedLock : Lock :=
  let asset (platform : String) (c : Char) : Asset :=
    { name := s!"lean-\{version}-{platform}.tar.zst", sha256 := .pinned (hash c 64) }
  { toolchainFile := "lean-toolchain", githash := hash 'a' 40
    darwinAarch64 := asset "darwin_aarch64" '1', darwin := asset "darwin" '2', linux := asset "linux" '3'
    siliconRepo := "owner/silicon", siliconVersion := "v0.1.0", siliconCommit := hash 'b' 40
    siliconDarwinAarch64Sha256 := .pinned (hash '4' 64), siliconLinuxSha256 := .pinned (hash '6' 64)
    runtimeVersion := "v0", runtimeSha256 := .pinned (hash '5' 64) }

def pendingLock : Lock :=
  { pinnedLock with
    darwinAarch64.sha256 := .pending, darwin.sha256 := .pending, linux.sha256 := .pending
    siliconDarwinAarch64Sha256 := .pending, siliconLinuxSha256 := .pending, runtimeSha256 := .pending }

def goodApple : AppleFacts where
  rosetta := .found ()
  xcode := .found "Xcode 9.9, Build version 9Z9"
  sdks := [("macosx", .found "9.1"), ("iphonesimulator", .found "9.2"), ("iphoneos", .found "9.2")]
  iosRuntimes := .found ["iOS 9.2"]

/-- A Mac on which every check passes. -/
def goodMac : Facts where
  host := .found { os := "Darwin", arch := "arm64" }
  toolchain := .found "owner/lean:v1.2.3-x.4"
  leanVersion := .found s!"Lean (version 1.2.3-x.4, arm64-apple-darwin, commit {hash 'a' 40}, Release)"
  leanGithash := .found (hash 'a' 40)
  lakeVersion := .found "Lake version 5"
  elanVersion := .found "elan 4"
  silicon := some { path := "bin/lean-silicon", sha256 := .found (hash '4' 64) }
  bincheck := .found "/toolchains/lean/bin/lean-bincheck"
  apple := some goodApple

def goodLinux : Facts :=
  { goodMac with host := .found { os := "Linux", arch := "x86_64" }, silicon := none, apple := none }

/-- The findings that are not `ok`, by check and level, and the exit status. -/
def expects (what : String) (policy : Policy) (l : Lock) (facts : Facts) (notOk : List (String × Level))
    (exit : UInt32) : Except String Unit := do
  let findings := judge policy l facts
  checkEq s!"{what}: findings" ((findings.filter (·.level != .ok)).map fun f => (f.check, f.level)) notOk
  checkEq s!"{what}: exit status" (exitCode findings) exit

def pins (level : Level) : List (String × Level) :=
  ["pin.compiler.darwin_aarch64", "pin.compiler.darwin", "pin.compiler.linux",
    "pin.lean-silicon.darwin_aarch64", "pin.lean-silicon.linux", "pin.runtime"].map
    (·, level)

public def doctor : List Case := [
  test "doctor.githash" do
    expects "the pinned compiler" {} pinnedLock goodMac [] 0
    let other := { goodMac with leanGithash := .found (hash 'c' 40) }
    expects "another compiler" {} pinnedLock other [("lean.githash", .fail)] 1
    let message := (judge {} pinnedLock other).findSome? fun f => if f.check == "lean.githash" then some f.message else none
    checkEq "message" message
      (some s!"the lean on PATH was built from {hash 'c' 40}, but ln.lock pins {hash 'a' 40}"),

  test "doctor.version" do
    let v := s!"Lean (version 1.2.3-pre, arm64-apple-darwin, commit {hash 'a' 40}, Release)"
    expects "another version" {} pinnedLock { goodMac with leanVersion := .found v } [("lean.version", .warn)] 0
    expects "no version in the id" {} pinnedLock { goodMac with toolchain := .found "my-lean" } [("toolchain", .fail)] 1,

  test "doctor.pending-sha256" do
    let noBinary := { goodMac with silicon := none }
    expects "by default" {} pendingLock noBinary (pins .warn ++ [("lean-silicon", .skip)]) 0
    expects "--require-pinned" { requirePinned := true } pendingLock noBinary (pins .fail ++ [("lean-silicon", .skip)]) 1
    expects "--require-pinned, pinned" { requirePinned := true } pinnedLock goodMac [] 0
    let noIntel := { pinnedLock with darwin.sha256 := .unavailable }
    expects "--require-pinned, unavailable darwin" { requirePinned := true } noIntel goodMac [("pin.compiler.darwin", .skip)] 0,

  test "doctor.headless" do
    let skipped := [("lean-silicon", Level.skip), ("apple", .skip)]
    expects "Linux --headless" { headless := true } pinnedLock goodLinux skipped 0
    expects "Linux" {} pinnedLock goodLinux [("lean-silicon", .skip), ("apple", .fail)] 1
    let bare := { goodMac with apple := some { goodApple with xcode := .missing "no Xcode" } }
    expects "a Mac without Xcode, --headless" { headless := true } pinnedLock bare [("apple", .skip)] 0,

  test "doctor.apple" do
    let mac (a : AppleFacts) := { goodMac with apple := some a }
    let none' (α : Type) : Probe α := .missing "requires Xcode"
    let noXcode : AppleFacts := { goodApple with
      xcode := none' _, iosRuntimes := none' _
      sdks := goodApple.sdks.map fun (n, v) => if n == "macosx" then (n, v) else (n, none' _) }
    expects "no Xcode" {} pinnedLock (mac noXcode)
      [("apple.xcode", .fail), ("apple.sdk.iphonesimulator", .fail), ("apple.sdk.iphoneos", .fail),
        ("apple.ios-runtime", .fail)] 1
    expects "no runtime" {} pinnedLock (mac { goodApple with iosRuntimes := .found [] }) [("apple.ios-runtime", .fail)] 1
    let noRosetta := mac { goodApple with rosetta := .missing "no Rosetta" }
    expects "no Rosetta" {} pinnedLock noRosetta [("apple.rosetta", .warn)] 0
    expects "an Intel Mac" {} pinnedLock
      { noRosetta with host := .found { os := "Darwin", arch := "x86_64" }, silicon := none }
      [("lean-silicon", .skip), ("apple.rosetta", .skip)] 0,

  test "doctor.lean-silicon" do
    let set (sha : Probe String) := { goodMac with silicon := some { path := "s", sha256 := sha } }
    expects "another binary" {} pinnedLock (set (.found (hash '9' 64))) [("lean-silicon", .fail)] 1
    expects "no such file" {} pinnedLock (set (.missing "gone")) [("lean-silicon", .fail)] 1
    expects "nothing to compare" {} { pinnedLock with siliconDarwinAarch64Sha256 := .pending } goodMac
      [("pin.lean-silicon.darwin_aarch64", .warn), ("lean-silicon", .warn)] 0
    expects "Linux pinned binary" { headless := true } pinnedLock
      { goodLinux with silicon := some { path := "s", sha256 := .found (hash '6' 64) } }
      [("apple", .skip)] 0
    expects "Linux wrong binary (darwin hash)" { headless := true } pinnedLock
      { goodLinux with silicon := some { path := "s", sha256 := .found (hash '4' 64) } }
      [("lean-silicon", .fail), ("apple", .skip)] 1
    expects "Intel Mac unsupported host pin" {} pinnedLock
      { goodMac with host := .found { os := "Darwin", arch := "x86_64" } }
      [("lean-silicon", .warn), ("apple.rosetta", .skip)] 0,

  test "doctor.lean-bincheck" do
    expects "missing" {} pinnedLock { goodMac with bincheck := .missing "not installed" }
      [("lean-bincheck", .warn)] 0
    expects "broken" {} pinnedLock { goodMac with bincheck := .broken "prefix failed" }
      [("lean-bincheck", .unknown)] 4,

  test "doctor.unanswered-question" do
    let facts := { goodMac with leanGithash := .broken "`lean --githash` exited 1", lakeVersion := .missing "no lake" }
    expects "a broken fact outranks a failure" {} pinnedLock facts [("lean.githash", .unknown), ("lake", .fail)] 4
    expects "an unknown machine" {} pinnedLock { goodMac with host := .found { os := "Linux", arch := "aarch64" } }
      [("host", .fail), ("lean-silicon", .warn)] 1,

  test "doctor.last-words" do
    checkEq "elan's error, not its notice" (lastWords "info: a new elan\nerror: no such toolchain\ninfo: bye\n" "")
      "error: no such toolchain"
    checkEq "no error line" (lastWords "one\ntwo\n\n" "out\n") "two"
    checkEq "stdout only" (lastWords "" "out\n") "out"
    checkEq "nothing" (lastWords "\n" "") "",

  test "doctor.ios-runtimes" do
    let json := "{\"runtimes\":[{\"platform\":\"iOS\",\"isAvailable\":true,\"name\":\"iOS 9.2\"},
      {\"platform\":\"iOS\",\"isAvailable\":false,\"name\":\"iOS 8\"},
      {\"platform\":\"watchOS\",\"isAvailable\":true,\"name\":\"watchOS 9\"}]}"
    checkEq "names" (← iosRuntimes json) ["iOS 9.2"]
    checkEq "none" (← iosRuntimes "{\"runtimes\":[]}") []
    check (iosRuntimes "{}" matches .error _) "accepted an object without runtimes"
    check (iosRuntimes "No runtimes" matches .error _) "accepted text that is not JSON",

  golden "doctor.report" do
    let facts := { goodMac with leanGithash := .found (hash 'c' 40), silicon := none }
    let findings := judge {} pendingLock facts
    return report findings ++ doctorJson findings ++ "\n"
]

end Tests
