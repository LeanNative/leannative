import LeanNative.Native.Client

/-! # A file or a picture the person chooses (`pick.files`, `pick.photos`)

The system's own sheets: no permission is asked, and the app is given what was chosen and sees nothing else. Each chosen
file is copied into a folder of its own in the app's temporary folder, which the app deletes when it has done with it.

| request | answer | result |
|---|---|---|
| `files (most)` | `{"files":[{"path","name","type","bytes"}],"failed"}` | what was chosen; none when the sheet was closed |
| `photos (most) (largest)` | the same | with `largest`, each is a JPEG whose longer side has at most that many pixels, and that says nothing of where or when it was taken |
| either, while a sheet is open | `{"error":"busy"}` | `failed busy` |

`failed` counts what was chosen and could not be read (a document that is a folder, a picture that did not download).

Availability: iOS and Mac Catalyst. Ask from something the person tapped. A Debug build started with the environment's
`LEANNATIVE_PICK` shows no sheet and takes the file of that path, for tests: the sheets are other processes. -/

namespace LeanNative.Native.Client.Pick
open Lean

structure File where
  path : String
  name : String
  /-- Its MIME type by its name's ending; `application/octet-stream` when that says nothing. -/
  type : String
  bytes : Nat
  deriving FromJson, Repr, BEq, Inhabited

structure Chosen where
  files : List File
  failed : Nat := 0
  deriving Repr, BEq, Inhabited

def decode (j : Json) : Result Chosen := do
  if let some e ← optString j "error" then throw (failed e)
  match j.getObjValAs? (List File) "files" with
  | .ok files => return { files, failed := ← reqNat j "failed" }
  | .error e => throw (malformed e)

/-- `most := 0`: as many as the person likes. -/
def files (most : Nat := 0) : Request Chosen :=
  { capability := "pick.files", args := Json.mkObj [("most", most)], decode }

def photos (most : Nat := 0) (largest : Option Nat := none) : Request Chosen :=
  { capability := "pick.photos", args := Json.mkObj ([("most", toJson most)] ++ (largest.map fun n => ("largest", toJson n)).toList), decode }

end LeanNative.Native.Client.Pick
