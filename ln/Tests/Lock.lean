module

public import LN.Test
import LN.Root
import LN.Tool.Lock

namespace Tests

open LN LN.Test LN.Tool

def hex (digits : Nat) : Gen String := Gen.string "0123456789abcdef" digits digits

def word : Gen String := Gen.string "abcxyzABC019._-/{}=#" 1 12

def sha : Gen Sha256 := do if ← Gen.bool then return .pending else return .pinned (← hex 64)

def genAsset : Gen Asset := do return { name := ← word, sha256 := ← sha }

def genLock : Gen Lock := do return {
  toolchainFile := ← word, githash := ← hex 40
  darwinAarch64 := ← genAsset, darwin := ← genAsset, linux := ← genAsset
  siliconRepo := ← word, siliconVersion := ← word, siliconCommit := ← hex 40
  siliconDarwinAarch64Sha256 := ← sha, siliconLinuxSha256 := ← sha
  runtimeVersion := ← word, runtimeSha256 := ← sha }

/-- A lock's lines, one of them changed; parsing them must give an error that contains `why`. -/
def refuses (change : List String → List String) (why : String) : Except String Unit := do
  let lines := ((genLock.run 1).render.splitOn "\n").dropLast
  let text := "\n".intercalate (change lines)
  match Lock.parse text with
  | .ok _ => throw s!"accepted, expected an error with {repr why}:\n{text}"
  | .error e => check ((e.splitOn why).length > 1) s!"the error {repr e} does not contain {repr why}"

public def lock : List Case := [
  prop "lock.round-trip" genLock fun l =>
    match Lock.parse l.render with
    | .ok l' => checkEq "parse (render l)" l' l
    | .error e => .error e,

  -- the file in the tree, without its comments, is what its own contents print as
  test "lock.committed" do
    let some root ← findRoot | throw (IO.userError "no ln.lock")
    let text ← IO.FS.readFile (root / "ln.lock")
    let l ← Lock.parse text
    let lines := (text.splitOn "\n").filter fun s => !s.isEmpty && !s.startsWith "#"
    checkEq "render" (l.render.splitOn "\n") (lines ++ [""]),

  test "lock.refuses-malformed-lines" do
    refuses (· ++ ["nonsense"]) "line 17: expected `key = value`"
    refuses (· ++ ["a=b"]) "line 17: expected `key = value`"
    refuses (· ++ ["a = b = c"]) "line 17: expected `key = value`"
    refuses (· ++ [" a = b"]) "line 17: \" a\" is not a key"
    refuses (· ++ ["a = b # why"]) "line 17: \"b # why\" is not a value"
    refuses (· ++ ["a = "]) "line 17: \"\" is not a value"
    refuses (·.map (· ++ "\r")) "is not a value",

  test "lock.refuses-wrong-keys" do
    refuses (· ++ ["compiler.windows.sha256 = pending"]) "line 17: compiler.windows.sha256 is not a key of ln.lock"
    refuses (· ++ ["runtime.version = v1"]) "line 17: runtime.version was already given on line 15"
    refuses (·.filter (!·.startsWith "runtime.version")) "runtime.version is missing"
    refuses ("version = 2" :: ·.drop 1) "line 1: version: \"2\" is not 1",

  test "lock.refuses-wrong-hashes" do
    let set (key value : String) (lines : List String) :=
      lines.map fun s => if s.startsWith (key ++ " ") then s!"{key} = {value}" else s
    refuses (set "compiler.githash" "875ad62") "line 3: compiler.githash: \"875ad62\" is not 40 lower-case hex digits"
    refuses (set "lean-silicon.commit" ("".pushn 'A' 40)) "is not 40 lower-case hex digits"
    refuses (set "runtime.sha256" "Pending") "is neither 64 lower-case hex digits nor `pending`"
]

end Tests
