import LeanNative.Native.Client

/-! # Documents to show (`document.put`, `document.drop`)

HTML that came from someone else, and the images it carries, given to the shell once under a name; the node
`Html.document` then shows it by that name. They are kept in memory and never written to disk. In the view tree itself
they would cross the wire again at every update.

| request | answer | result |
|---|---|---|
| `put doc html parts` | `{"ok"}` | `failed refused` when a part is not an image (SVG is not taken: it is a document of its own) |
| `drop doc` | `{"ok"}` | forgets it; a view that shows it goes on showing it |

Availability: iOS and Mac Catalyst. -/

namespace LeanNative.Native.Client.Document
open Lean

/-- An image the HTML names as `cid:<cid>`. -/
structure Part where
  cid : String
  type : String
  bytes : ByteArray

private def decodeOk (j : Json) : Result Unit := do
  unless ← reqBool j "ok" do throw (failed "refused")

def put (doc html : String) (parts : List Part := []) : Request Unit :=
  { capability := "document.put"
    args := Json.mkObj [("doc", doc), ("html", html), ("parts", Json.arr (parts.map fun p =>
      Json.mkObj [("cid", Json.str p.cid), ("type", Json.str p.type), ("hex", Json.str (hexOf p.bytes))]).toArray)]
    decode := decodeOk }

def drop (doc : String) : Request Unit :=
  { capability := "document.drop", args := Json.mkObj [("doc", doc)], decode := decodeOk }

end LeanNative.Native.Client.Document
