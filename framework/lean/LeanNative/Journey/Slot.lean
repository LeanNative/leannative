import LeanNative.Journey.Protocol

/-! # Opt-in Value Slots and Locale String Keys

Lightweight, optional helpers so journeys share formatting logic (`fmtSats`,
`fmtLen`, locale tables) with app code without requiring a mandatory screen schema. -/

namespace LeanNative.Journey

/-- An opt-in typed UI value binding pairing a visible `(role, label, scope)`
with a formatter (and optional parser) shared with the app. -/
structure ValueSlot (α : Type) where
  label : String
  scope : Scope := .any
  role : Role := .labeled
  format : α → String
  parse? : String → Option α := fun _ => none

/-- The visible-label `Target` addressed by this `ValueSlot`. -/
def ValueSlot.target {α : Type} (s : ValueSlot α) : Target :=
  { role := s.role, label := s.label, scope := s.scope }

/-- An opt-in localized string key resolved against a locale identifier (e.g. `"en"`). -/
structure StringKey where
  key : String
  resolve : String → String

/-- Look up the localized visible string for `locale` (defaults to `"en"`). -/
def StringKey.text (k : StringKey) (locale : String := "en") : String :=
  k.resolve locale

/-- Build a visible-label `Target` using the localized string for `locale`. -/
def StringKey.target (k : StringKey) (role : Role := .text) (scope : Scope := .any)
    (locale : String := "en") : Target :=
  { role, label := k.resolve locale, scope }

/-- A `StringKey` with a single constant string across all locales. -/
def StringKey.const (key value : String) : StringKey :=
  { key, resolve := fun _ => value }

/-- A `StringKey` backed by an association list of `(locale, text)` pairs with fallback. -/
def StringKey.ofTable (key fallback : String) (table : List (String × String)) : StringKey :=
  { key, resolve := fun loc => (table.lookup loc).getD fallback }

end LeanNative.Journey
