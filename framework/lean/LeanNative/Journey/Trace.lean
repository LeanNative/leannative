import LeanNative.Journey.Protocol

/-! # Structured Journey Execution Trace & Non-Vacuity Validator

Every record in `TraceEvent` comes from executed driver commands or oracle checks —
there are zero free-text prose claim parameters anywhere. `RunTrace.validate` rejects
any phase (not marked `allowEmpty`) lacking at least one verification/audit/oracle check
or mutating action (`afterHash != beforeHash`), and `renderMarkdown` visibly lists every
audited `Scope.rowKey domain key` used during the run. -/

namespace LeanNative.Journey
open Lean

/-- Single verified event emitted by executing a Journey v2 verb.
Contains zero untrusted prose claim parameters. -/
inductive TraceEvent where
  | phaseStart (tag : String) (allowEmpty : Bool) (atMs : Nat)
  | phaseEnd (tag : String) (allowEmpty : Bool) (atMs : Nat) (passed : Bool) (error : Option String := none)
  | acted (phase : String) (action : String) (target : Option Target) (hitPoint : Point)
      (beforeHash afterHash : String) (atMs : Nat)
  | verified (phase : String) (target : Target) (actual : String) (expected : String) (atMs : Nat)
  | verifiedAbsent (phase : String) (target : Target) (atMs : Nat)
  | verifiedEnabled (phase : String) (target : Target) (expected actual : Bool) (atMs : Nat)
  | audited (phase : String) (rules : AuditRules) (issueCount : Nat) (issues : List VisualIssue) (atMs : Nat)
  | captured (phase : String) (name : String) (stats : PixelStats) (atMs : Nat)
  | oracleChecked (phase : String) (tag : String) (expected actual : String) (passed : Bool) (atMs : Nat)
  deriving Repr, BEq

/-- True when this event proves non-vacuity of its enclosing phase:
a verification, visual audit, passing oracle check, or mutating action (`afterHash != beforeHash`). -/
def TraceEvent.satisfiesNonVacuity : TraceEvent → Bool
  | .verified .. => true
  | .verifiedAbsent .. => true
  | .verifiedEnabled .. => true
  | .audited .. => true
  | .oracleChecked _ _ _ _ passed _ => passed
  | .acted _ _ _ _ beforeHash afterHash _ => beforeHash != afterHash
  | .phaseStart .. | .phaseEnd .. | .captured .. => false

/-- Optional `Target` referenced by this event, if any. -/
def TraceEvent.target? : TraceEvent → Option Target
  | .acted _ _ t _ _ _ _ => t
  | .verified _ t _ _ _ => some t
  | .verifiedAbsent _ t _ => some t
  | .verifiedEnabled _ t _ _ _ => some t
  | _ => none

/-- Phase tag enclosing this event. -/
def TraceEvent.phaseTag : TraceEvent → String
  | .phaseStart tag _ _ => tag
  | .phaseEnd tag _ _ _ _ => tag
  | .acted p _ _ _ _ _ _ => p
  | .verified p _ _ _ _ => p
  | .verifiedAbsent p _ _ => p
  | .verifiedEnabled p _ _ _ _ => p
  | .audited p _ _ _ _ => p
  | .captured p _ _ _ => p
  | .oracleChecked p _ _ _ _ _ => p

instance : ToJson TraceEvent where
  toJson
    | .phaseStart tag allowEmpty atMs => Json.mkObj [
        ("event", Json.str "phaseStart"),
        ("tag", Json.str tag),
        ("allowEmpty", Json.bool allowEmpty),
        ("atMs", toJson atMs)
      ]
    | .phaseEnd tag allowEmpty atMs passed err => Json.mkObj ([
        ("event", Json.str "phaseEnd"),
        ("tag", Json.str tag),
        ("allowEmpty", Json.bool allowEmpty),
        ("atMs", toJson atMs),
        ("passed", Json.bool passed)
      ] ++ optField "error" err)
    | .acted phase action target hitPoint beforeHash afterHash atMs => Json.mkObj ([
        ("event", Json.str "acted"),
        ("phase", Json.str phase),
        ("action", Json.str action),
        ("hitPoint", toJson hitPoint),
        ("beforeHash", Json.str beforeHash),
        ("afterHash", Json.str afterHash),
        ("atMs", toJson atMs)
      ] ++ optField "target" target)
    | .verified phase target actual expected atMs => Json.mkObj [
        ("event", Json.str "verified"),
        ("phase", Json.str phase),
        ("target", toJson target),
        ("actual", Json.str actual),
        ("expected", Json.str expected),
        ("atMs", toJson atMs)
      ]
    | .verifiedAbsent phase target atMs => Json.mkObj [
        ("event", Json.str "verifiedAbsent"),
        ("phase", Json.str phase),
        ("target", toJson target),
        ("atMs", toJson atMs)
      ]
    | .verifiedEnabled phase target expected actual atMs => Json.mkObj [
        ("event", Json.str "verifiedEnabled"),
        ("phase", Json.str phase),
        ("target", toJson target),
        ("expected", Json.bool expected),
        ("actual", Json.bool actual),
        ("atMs", toJson atMs)
      ]
    | .audited phase rules issueCount issues atMs => Json.mkObj [
        ("event", Json.str "audited"),
        ("phase", Json.str phase),
        ("rules", toJson rules),
        ("issueCount", toJson issueCount),
        ("issues", toJson issues),
        ("atMs", toJson atMs)
      ]
    | .captured phase name stats atMs => Json.mkObj [
        ("event", Json.str "captured"),
        ("phase", Json.str phase),
        ("name", Json.str name),
        ("stats", toJson stats),
        ("atMs", toJson atMs)
      ]
    | .oracleChecked phase tag expected actual passed atMs => Json.mkObj [
        ("event", Json.str "oracleChecked"),
        ("phase", Json.str phase),
        ("tag", Json.str tag),
        ("expected", Json.str expected),
        ("actual", Json.str actual),
        ("passed", Json.bool passed),
        ("atMs", toJson atMs)
      ]

/-- Record of one `phase` executed during a journey. -/
structure PhaseRecord where
  tag : String
  allowEmpty : Bool := false
  startMs : Nat := 0
  endMs : Nat := 0
  passed : Bool := true
  failure : Option String := none
  events : Array TraceEvent := #[]
  deriving Repr, BEq, Inhabited

def PhaseRecord.toJson (p : PhaseRecord) : Json :=
  Json.mkObj ([
    ("tag", Json.str p.tag),
    ("allowEmpty", Json.bool p.allowEmpty),
    ("startMs", Lean.toJson p.startMs),
    ("endMs", Lean.toJson p.endMs),
    ("passed", Json.bool p.passed),
    ("events", Json.arr (p.events.map Lean.toJson))
  ] ++ optField "failure" p.failure)

/-- Audited dynamic-row selector usage recorded for visibility in `trace.md`. -/
structure RowKeyAudit where
  phase : String
  domain : String
  key : String
  deriving Repr, BEq, Inhabited

def RowKeyAudit.toJson (r : RowKeyAudit) : Json :=
  Json.mkObj [
    ("phase", Json.str r.phase),
    ("domain", Json.str r.domain),
    ("key", Json.str r.key)
  ]

/-- Complete structured trace of one journey run. -/
structure RunTrace where
  slug : String
  passed : Bool := true
  startMs : Nat := 0
  endMs : Nat := 0
  failure : Option String := none
  phases : Array PhaseRecord := #[]
  events : Array TraceEvent := #[]
  rowKeysUsed : Array RowKeyAudit := #[]
  deriving Repr, BEq, Inhabited

/-- Deduplicated list of all `Scope.rowKey` entries referenced anywhere in `t`. -/
def RunTrace.collectRowKeys (t : RunTrace) : Array RowKeyAudit := Id.run do
  let mut out : Array RowKeyAudit := #[]
  let pushUnique (acc : Array RowKeyAudit) (r : RowKeyAudit) : Array RowKeyAudit :=
    if acc.contains r then acc else acc.push r
  for r in t.rowKeysUsed do
    out := pushUnique out r
  for ev in t.events do
    if let some tgt := ev.target? then
      for (d, k) in tgt.scope.rowKeys do
        out := pushUnique out { phase := ev.phaseTag, domain := d, key := k }
  for p in t.phases do
    for ev in p.events do
      if let some tgt := ev.target? then
        for (d, k) in tgt.scope.rowKeys do
          out := pushUnique out { phase := p.tag, domain := d, key := k }
  return out

/-- Return all per-phase non-vacuity violations in `t` (empty list means valid). -/
def RunTrace.validationErrors (t : RunTrace) : List String := Id.run do
  let mut errs : List String := []
  if t.phases.isEmpty then
    unless t.events.any TraceEvent.satisfiesNonVacuity do
      errs := errs ++ [s!"hollow journey '{t.slug}': no verification, audit, oracle check, or mutating action (afterHash != beforeHash)"]
  else
    for p in t.phases do
      unless p.allowEmpty do
        unless p.events.any TraceEvent.satisfiesNonVacuity do
          errs := errs ++ [s!"hollow phase '{p.tag}' in journey '{t.slug}': no verification, audit, oracle check, or mutating action (afterHash != beforeHash)"]
  return errs

/-- Per-phase non-vacuity validator: rejects any non-`allowEmpty` phase lacking at
least one verification/audit/oracle check or mutating `acted` (`afterHash != beforeHash`). -/
def RunTrace.validate (t : RunTrace) : Except String Unit :=
  match t.validationErrors with
  | [] => .ok ()
  | errs => .error ("; ".intercalate errs)

/-- Serialize a single `RunTrace` to deterministic JSON for `trace.json`. -/
def RunTrace.toJson (t : RunTrace) : Json :=
  let rks := t.collectRowKeys
  Json.mkObj ([
    ("slug", Json.str t.slug),
    ("passed", Json.bool t.passed),
    ("startMs", Lean.toJson t.startMs),
    ("endMs", Lean.toJson t.endMs),
    ("phases", Json.arr (t.phases.map PhaseRecord.toJson)),
    ("events", Json.arr (t.events.map Lean.toJson)),
    ("rowKeysUsed", Json.arr (rks.map RowKeyAudit.toJson))
  ] ++ optField "failure" t.failure)

/-- Serialize an array of `RunTrace` records as `trace.json` contents. -/
def tracesToJson (traces : Array RunTrace) : Json :=
  Json.mkObj [
    ("schemaVersion", toJson (2 : Nat)),
    ("journeys", Json.arr (traces.map RunTrace.toJson))
  ]

private def renderEventLine : TraceEvent → Option String
  | .phaseStart .. | .phaseEnd .. => none
  | .acted _ action target hit beforeH afterH _ =>
    let tgt := match target with | some t => s!" on {t.describe}" | none => ""
    let changed := if beforeH != afterH then "changed" else "unchanged"
    some s!"act `{action}`{tgt} @ ({hit.x}, {hit.y}) [{changed}]"
  | .verified _ target actual expected _ =>
    if expected.isEmpty then
      some s!"verified {target.describe} == \"{actual}\""
    else
      some s!"verified {target.describe} == \"{actual}\" (expected \"{expected}\")"
  | .verifiedAbsent _ target _ =>
    some s!"verified absent {target.describe}"
  | .verifiedEnabled _ target expected actual _ =>
    some s!"verified enabled={actual} (expected {expected}) on {target.describe}"
  | .audited _ _ issueCount issues _ =>
    if issueCount == 0 then
      some "auditVisual: 0 issues"
    else
      let details := "; ".intercalate (issues.map ToString.toString)
      some s!"auditVisual: {issueCount} issue(s) — {details}"
  | .captured _ name stats _ =>
    let shaShort := (stats.sha256.take 12).toString
    some s!"captured `{name}` ({stats.width}×{stats.height}, blank={stats.blank}, sha256={shaShort})"
  | .oracleChecked _ tag expected actual passed _ =>
    let mark := if passed then "ok" else "FAIL"
    some s!"oracle `{tag}` [{mark}]: actual=\"{actual}\" expected=\"{expected}\""

/-- Render a deterministic human-readable `trace.md` solely from executed `TraceEvent`s,
with an audited section visibly listing every `Scope.rowKey domain key` used. -/
def renderMarkdown (traces : Array RunTrace) : String := Id.run do
  let mut lines : Array String := #["# Journey Trace", ""]
  for t in traces do
    let status := if t.passed then "PASS" else "FAIL"
    lines := lines.push s!"## {t.slug} ({status})"
    lines := lines.push ""
    if let some err := t.failure then
      lines := lines.push s!"Failure: `{err}`"
      lines := lines.push ""
    if !t.phases.isEmpty then
      lines := lines.push "### Phases"
      lines := lines.push ""
      for p in t.phases do
        let mark := if p.passed then "✓" else "✗"
        let emptyNote := if p.allowEmpty then " *(allowEmpty)*" else ""
        lines := lines.push s!"- {mark} `{p.tag}`{emptyNote}"
        for ev in p.events do
          if let some detail := renderEventLine ev then
            lines := lines.push s!"  - {detail}"
        if let some err := p.failure then
          lines := lines.push s!"  - failure: `{err}`"
      lines := lines.push ""
    else if !t.events.isEmpty then
      lines := lines.push "### Events"
      lines := lines.push ""
      for ev in t.events do
        if let some detail := renderEventLine ev then
          lines := lines.push s!"- {detail}"
      lines := lines.push ""
    let rks := t.collectRowKeys
    if !rks.isEmpty then
      lines := lines.push "### Audited Row Keys"
      lines := lines.push ""
      for rk in rks do
        lines := lines.push s!"- `{rk.domain}:{rk.key}` (phase `{rk.phase}`)"
      lines := lines.push ""
  while lines.back? == some "" do
    lines := lines.pop
  return "\n".intercalate lines.toList ++ "\n"

end LeanNative.Journey
