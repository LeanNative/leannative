import Lean.Data.Json
import LeanNative.Program

/-! TRUSTED SHELL: JSON codecs. Nothing here is proven; `framework/scripts/protocol_test.py`
exercises it against the theorems' statements. -/

namespace LeanNative
open Lean

def TextStyle.str : TextStyle → String
  | .title => "title"
  | .body => "body"
  | .caption => "caption"
  | .largeTitle => "largeTitle"
  | .title3 => "title3"
  | .headline => "headline"
  | .subheadline => "subheadline"
  | .callout => "callout"
  | .footnote => "footnote"
  | .caption2 => "caption2"

def Tone.str : Tone → String
  | .standard => "standard"
  | .secondary => "secondary"
  | .tint => "tint"
  | .positive => "positive"
  | .negative => "negative"
  | .warning => "warning"

def Swipe.str : Swipe → String
  | .none => "none"
  | .leading => "leading"
  | .trailing => "trailing"

def Placement.str : Placement → String
  | .trailing => "trailing"
  | .leading => "leading"
  | .cancel => "cancel"
  | .confirm => "confirm"
  | .bottom => "bottom"

def SheetSize.str : SheetSize → String
  | .large => "large"
  | .medium => "medium"

def AlertStyle.str : AlertStyle → String
  | .alert => "alert"
  | .actionSheet => "actionSheet"

/-- Every field, always (the shell decodes an absent one as its default). -/
def Decor.toJson (d : Decor) : Json :=
  Json.mkObj [("tone", Json.str d.tone.str), ("mono", Json.bool d.mono), ("badge", Json.bool d.badge),
              ("centered", Json.bool d.centered), ("symbol", Json.str d.symbol), ("chevron", Json.bool d.chevron),
              ("swipe", Json.str d.swipe.str), ("selected", Json.bool d.selected), ("menu", Json.bool d.menu),
              ("key", Json.str d.key), ("keys", Json.arr (d.keys.map Json.str).toArray), ("pointer", Json.str d.pointer),
              ("selectable", Json.bool d.selectable), ("autofocus", Json.bool d.autofocus), ("overField", Json.bool d.overField)]

def ButtonRole.str : ButtonRole → String
  | .plain => "plain"
  | .primary => "primary"
  | .destructive => "destructive"
  | .secondary => "secondary"
  | .cancel => "cancel"

def InputKind.str : InputKind → String
  | .plain => "plain"
  | .secure => "secure"
  | .multiline => "multiline"
  | .number => "number"
  | .decimal => "decimal"
  | .email => "email"
  | .letter => "letter"

def strs (xs : List String) : Json := Json.arr (xs.map Json.str).toArray

private partial def flattenDecor (w : Wire) (outer : Option Decor := none) : Option Decor × Wire :=
  match w with
  | .decorated d inner =>
    let merged := match outer with | some o => d.merge o | none => d
    flattenDecor inner (some merged)
  | .identified i inner =>
    let (d?, inner') := flattenDecor inner outer
    (d?, .identified i inner')
  | other => (outer, other)

partial def Wire.toJson : Wire → Json
  | .text s st => Json.mkObj [("t", Json.str "text"), ("s", Json.str s), ("style", Json.str st.str)]
  | .col cs => Json.mkObj [("t", Json.str "col"), ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .row cs => Json.mkObj [("t", Json.str "row"), ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .button l r en =>
    Json.mkObj [("t", Json.str "button"), ("label", Json.str l), ("role", Json.str r.str), ("enabled", Json.bool en)]
  | .field p v s =>
    Json.mkObj [("t", Json.str "field"), ("placeholder", Json.str p), ("value", Json.str v), ("submits", Json.bool s)]
  | .toggle l on => Json.mkObj [("t", Json.str "toggle"), ("label", Json.str l), ("on", Json.bool on)]
  | .divider => Json.mkObj [("t", Json.str "divider")]
  | .spacer => Json.mkObj [("t", Json.str "spacer")]
  | .input k l p v s =>
    Json.mkObj [("t", Json.str "input"), ("kind", Json.str k.str), ("label", Json.str l), ("placeholder", Json.str p),
                ("value", Json.str v), ("submits", Json.bool s)]
  | .list cs => Json.mkObj [("t", Json.str "list"), ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .section h f cs =>
    Json.mkObj [("t", Json.str "section"), ("header", Json.str h), ("footer", Json.str f), ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .labeled l v => Json.mkObj [("t", Json.str "labeled"), ("label", Json.str l), ("value", Json.str v)]
  | .screen t b cs r lt d =>
    Json.mkObj [("t", Json.str "screen"), ("title", Json.str t), ("back", Json.bool b), ("refreshable", Json.bool r),
                ("largeTitle", Json.bool lt), ("depth", Lean.toJson d),
                ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .toolbar cs p =>
    Json.mkObj [("t", Json.str "toolbar"), ("placement", Json.str p.str), ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .tabs ls is sel cs =>
    Json.mkObj [("t", Json.str "tabs"), ("labels", strs ls), ("icons", strs is), ("selected", Lean.toJson sel),
                ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .split sh cs =>
    Json.mkObj [("t", Json.str "split"), ("shown", Lean.toJson sh), ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .sheet t d cs lt sz =>
    Json.mkObj [("t", Json.str "sheet"), ("title", Json.str t), ("dismissable", Json.bool d), ("largeTitle", Json.bool lt),
                ("size", Json.str sz.str),
                ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .alert t m cs st =>
    Json.mkObj [("t", Json.str "alert"), ("title", Json.str t), ("message", Json.str m), ("style", Json.str st.str),
                ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .picker l os sel => Json.mkObj [("t", Json.str "picker"), ("label", Json.str l), ("options", strs os), ("selected", Lean.toJson sel)]
  | .progress l => Json.mkObj [("t", Json.str "progress"), ("label", Json.str l)]
  | .icon n => Json.mkObj [("t", Json.str "icon"), ("name", Json.str n)]
  | .qr t => Json.mkObj [("t", Json.str "qr"), ("text", Json.str t)]
  | .share l t f => Json.mkObj [("t", Json.str "share"), ("label", Json.str l), ("text", Json.str t), ("file", Json.bool f)]
  | .link l u => Json.mkObj [("t", Json.str "link"), ("label", Json.str l), ("url", Json.str u)]
  | .page p => Json.mkObj [("t", Json.str "page"), ("path", Json.str p)]
  | .document d r => Json.mkObj [("t", Json.str "document"), ("doc", Json.str d), ("remote", Json.bool r)]
  | .empty t i m cs =>
    Json.mkObj [("t", Json.str "empty"), ("title", Json.str t), ("icon", Json.str i), ("message", Json.str m),
                ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .disclosure t e cs =>
    Json.mkObj [("t", Json.str "disclosure"), ("title", Json.str t), ("expanded", Json.bool e), ("c", Json.arr (cs.map Wire.toJson).toArray)]
  | .stepper l v lo hi d =>
    Json.mkObj [("t", Json.str "stepper"), ("label", Json.str l), ("value", Lean.toJson v), ("lo", Lean.toJson lo), ("hi", Lean.toJson hi),
                ("detail", Json.str d)]
  | .identified i w => (Wire.toJson w).setObjVal! "id" (Json.str i)
  | w@(.decorated _ _) =>
    let (d?, inner) := flattenDecor w
    let j := Wire.toJson inner
    match d? with
    | some d => j.setObjVal! "decor" d.toJson
    | none => j

instance : ToJson Wire := ⟨Wire.toJson⟩

def Event.fromJson? (j : Json) : Except String Event := do
  let k ← j.getObjVal? "k" >>= Json.getStr?
  match k with
  | "click" => pure .click
  | "submit" => pure .submit
  | "input" => return .input (← j.getObjVal? "value" >>= Json.getStr?)
  | "toggle" => return .toggle (← j.getObjVal? "value" >>= Json.getBool?)
  | "select" => return .select (← j.getObjValAs? Nat "value")
  | "dismiss" => pure .dismiss
  | other => throw s!"unknown event kind '{other}'"

/-- PROTOCOL.md: `seq` and every path element must be a JSON number whose VALUE is a
non-negative integer, whatever the spelling (`1`, `1.0`, `1e0`, `10e-1` all denote 1; `1.5`,
`-1`, `"1"`, `true`, `null` do not). Lean parses a number into `⟨mantissa, exponent⟩` with
value `mantissa / 10^exponent`, so the value is a natural number iff `mantissa ≥ 0` and
`10^exponent` divides `mantissa`, and then it is `mantissa / 10^exponent`. (`Json.getNat?`
would accept `1e0` but reject `1.0` and `10e-1`, because the parser normalises only the former.)

Cost: `10^exponent` can only divide a positive `mantissa` if `2^exponent ≤ mantissa`, so an
exponent above `Nat.log2 mantissa` is rejected without computing anything (`1e-99999999`);
otherwise `10^exponent` has at most about 3.4 times the mantissa's bits and the decision is one
`Nat.log2`, one `Nat.pow` and one division with remainder, each a single GMP call, so a mantissa
with `10^6` trailing zeros (`1`, a million zeros, `e-1000000`) is decided in a few milliseconds.
(The bit length is used rather than the decimal length because `toString` on a big `Nat` is a
digit-by-digit division loop in Lean itself, 2 s for `10^5` digits; the first version of this
function stripped the zeros one by one in the same way and was quadratic in their number.)

Lean 4.38's `Json.parse` rejects positive exponents above `100_000` (`"exponent too large"`) to
avoid materialising `10^N` in `JsonNumber.shiftl`. `Json.parseProtocol` pre-clamps syntactically
valid RFC 8259 number tokens outside string literals whose positive exponent exceeds `100_000`:
zero mantissas collapse to `0`, values with `exp ≥ fracDigits + 100` (integers of magnitude
`≥ 10^100`, always `stale` as a `seq` and `bad-path` as a child index) clamp to `±1e100`, and
high-precision decimals with `exp < fracDigits + 100` shift their decimal point directly. -/
def Json.getNatValue? : Json → Except String Nat
  | .num ⟨m, e⟩ =>
    if m < 0 then throw "natural number expected"
    else if m == 0 then pure 0
    else
      let n := m.toNat
      -- `10^e ∣ n` with `n ≥ 1` needs `2^e ≤ 10^e ≤ n`, i.e. `e ≤ n.log2`
      if e > n.log2 then throw "natural number expected"
      else
        let p := 10 ^ e
        if n % p == 0 then pure (n / p) else throw "natural number expected"
  | _ => throw "natural number expected"

namespace Json

@[inline] private def isAsciiDigit (c : UInt8) : Bool :=
  c >= '0'.toUInt8 && c <= '9'.toUInt8

@[inline] private def isJsonStartDelim (c : UInt8) : Bool :=
  c == '{'.toUInt8 || c == '['.toUInt8 || c == ':'.toUInt8 || c == ','.toUInt8 ||
  c == ' '.toUInt8 || c == '\t'.toUInt8 || c == '\n'.toUInt8 || c == '\r'.toUInt8

@[inline] private def isJsonEndDelim (c : UInt8) : Bool :=
  c == '}'.toUInt8 || c == ']'.toUInt8 || c == ','.toUInt8 || c == ':'.toUInt8 ||
  c == ' '.toUInt8 || c == '\t'.toUInt8 || c == '\n'.toUInt8 || c == '\r'.toUInt8

/-- Pre-clamp syntactically valid RFC 8259 JSON number tokens outside string literals whose
positive exponent exceeds Lean 4.38's `100_000` `Json.parse` cap. Leaves lines without such
tokens untouched without copying. -/
def clampHugeExponents (line : String) : String := Id.run do
  let b := line.toUTF8
  let n := b.size
  let mut hasE := false
  for idx in [0:n] do
    let c := b[idx]!
    if c == 'e'.toUInt8 || c == 'E'.toUInt8 then
      hasE := true
      break
  if !hasE then
    return line
  let mut out : ByteArray := ByteArray.empty
  let mut flushed : Nat := 0
  let mut changed := false
  let mut i : Nat := 0
  while i < n do
    let c := b[i]!
    if c == '"'.toUInt8 then
      i := i + 1
      while i < n do
        let sc := b[i]!
        if sc == '\\'.toUInt8 then
          i := if i + 1 < n then i + 2 else i + 1
        else if sc == '"'.toUInt8 then
          i := i + 1
          break
        else
          i := i + 1
    else if (c == '-'.toUInt8 || isAsciiDigit c) && (i == 0 || isJsonStartDelim b[i - 1]!) then
      let start := i
      let mut j := i
      let neg := b[j]! == '-'.toUInt8
      if neg then j := j + 1
      let mut valid := false
      let mut hasNonZero := false
      let mut intStart := j
      let mut intEnd := j
      let mut fracStart := j
      let mut fracEnd := j
      if j < n && isAsciiDigit b[j]! then
        intStart := j
        if b[j]! == '0'.toUInt8 then
          j := j + 1
          valid := !(j < n && isAsciiDigit b[j]!)
        else
          hasNonZero := true
          j := j + 1
          while j < n && isAsciiDigit b[j]! do
            j := j + 1
          valid := true
        intEnd := j
      if valid && j < n && b[j]! == '.'.toUInt8 then
        j := j + 1
        if j < n && isAsciiDigit b[j]! then
          fracStart := j
          while j < n && isAsciiDigit b[j]! do
            if b[j]! != '0'.toUInt8 then hasNonZero := true
            j := j + 1
          fracEnd := j
        else
          valid := false
      if valid && j < n && (b[j]! == 'e'.toUInt8 || b[j]! == 'E'.toUInt8) then
        j := j + 1
        let mut expNeg := false
        if j < n && b[j]! == '-'.toUInt8 then
          expNeg := true
          j := j + 1
        else if j < n && b[j]! == '+'.toUInt8 then
          j := j + 1
        if j < n && isAsciiDigit b[j]! then
          let fracDigits := fracEnd - fracStart
          let cap := fracDigits + 100_001
          let mut expVal : Nat := 0
          while j < n && isAsciiDigit b[j]! do
            if expVal < cap then
              expVal := expVal * 10 + (b[j]! - '0'.toUInt8).toNat
            j := j + 1
          if (j == n || isJsonEndDelim b[j]!) && !expNeg && expVal > 100_000 then
            let repl : String := Id.run do
              if !hasNonZero then
                return "0"
              else if expVal >= fracDigits + 100 then
                return if neg then "-1e100" else "1e100"
              else
                let digits := b.extract intStart intEnd ++ b.extract fracStart fracEnd
                let split := (intEnd - intStart) + expVal
                if split < digits.size then
                  let mut ws := 0
                  while ws + 1 < split && digits[ws]! == '0'.toUInt8 do
                    ws := ws + 1
                  let whole := String.fromUTF8! (digits.extract ws split)
                  let frac := String.fromUTF8! (digits.extract split digits.size)
                  return (if neg then "-" else "") ++ whole ++ "." ++ frac
                else
                  let mut ws := 0
                  while ws + 1 < digits.size && digits[ws]! == '0'.toUInt8 do
                    ws := ws + 1
                  let whole := String.fromUTF8! (digits.extract ws digits.size)
                  let rem := expVal - fracDigits
                  return (if neg then "-" else "") ++ whole ++ (if rem == 0 then "" else s!"e{rem}")
            out := out ++ b.extract flushed start ++ repl.toUTF8
            flushed := j
            changed := true
      i := if j > start then j else start + 1
    else
      i := i + 1
  if !changed then
    return line
  out := out ++ b.extract flushed n
  String.fromUTF8! out

/-- Parse one incoming protocol JSON line, clamping positive exponents above Lean 4.38's
`100_000` `Json.parse` cap to preserve value-based `PROTOCOL.md` number handling. -/
def parseProtocol (line : String) : Except String Json :=
  Json.parse (clampHugeExponents line)

end Json

def Request.ofJson? (j : Json) : Except String Request := do
  let seq ← j.getObjVal? "seq" >>= Json.getNatValue?
  let pathArr ← j.getObjVal? "path" >>= Json.getArr?
  let path ← pathArr.toList.mapM Json.getNatValue?
  let event ← j.getObjVal? "event" >>= Event.fromJson?
  pure ⟨seq, path, event⟩

def ErrorCode.str : ErrorCode → String
  | .stale => "stale"
  | .badPath => "bad-path"
  | .noHandler => "no-handler"
  | .badJson _ => "bad-json"

def Reply.toJson : Reply → Json
  | .view seq w => Json.mkObj [("seq", Lean.toJson seq), ("view", w.toJson)]
  | .error seq code cur =>
    let base := [("seq", Lean.toJson seq), ("error", Json.str code.str)]
    let detail := match code with
      | .badJson d => [("detail", Json.str d)]
      | _ => []
    let view := match cur with
      | some w => [("view", w.toJson)]
      | none => []
    Json.mkObj (base ++ detail ++ view)

end LeanNative
