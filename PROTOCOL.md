# LeanNative wire protocol (v1)

The backend is an app's CLI, a Lean 4 program built on `LeanNative.Cli.main` (or `LeanNative.CmdCli.main`)
that owns the Elm architecture (`Model`, `Msg`, `update`, `view`). It speaks **newline-delimited
JSON** over stdin/stdout, for the app's self-test and `framework/scripts/protocol_test.py`. The native
shell on iOS speaks the same JSON through the C entry points of `LeanNative/Native.lean` (one event or
answer per call), and its replies are the same: a view at `seq + 1`, or an error.

## Transport rules

* One JSON object per line, both directions. `stdout` carries protocol lines only;
  diagnostics go to `stderr`. The CLI flushes after every line.
* On start the CLI prints exactly one line: `{"seq":0,"view":<node>}`.
* For **every** input line (including blank or malformed ones) the CLI prints
  exactly one reply line (one stdin-only exception: see "Shell limits" below). At EOF it exits 0.
* `seq` is the sequence number of the view the client rendered. The CLI dispatches
  a request against the **last view it emitted**; a request whose `seq` does not
  match is rejected as `stale`. `seq` advances only on a successful event (or `reset`).
* The CLI is deterministic: the same input lines always produce the same output lines.

## Client → CLI

```json
{"seq": 3, "path": [2, 0, 2], "event": {"k": "click"}}
```

* `path` — list of child indices from the root (`[]` is the root). Only `col` and
  `row` have children (their `c` arrays).
* `event` — one of
  * `{"k":"click"}` — buttons
  * `{"k":"input","value":"<full current text>"}` — fields (full value, not a delta)
  * `{"k":"submit"}` — fields with `"submits":true` (return key)
  * `{"k":"toggle","value":true|false}` — toggles; `value` is the control's new state and is
    authoritative (the app sets the flag to `value`, it does not flip), so two identical toggle
    *messages* for the same todo are idempotent (Lean: `Todo.setDone_idem` in the Todo example). At the wire
    level the same `path` may name another row once the view has changed, which the `seq`
    guard rejects as `stale`
* Unknown extra keys are ignored. Semantic validation failures (missing `seq`/`path`/`event`,
  non-integer `seq`, negative or non-integer path element, unknown `k`, missing or wrongly
  typed `value`) are reported as `bad-json`, and that check runs before the `stale` check.
* `seq` and every path element must be a JSON **number whose value is a non-negative
  integer**. The rule is about the value, not the spelling: `1`, `1.0`, `1e0` and `10e-1` all
  denote 1 and are accepted; `1.5`, `-1`, `"1"`, `true` and `null` are `bad-json`. The CLI
  normalises by value deliberately: Lean's parser keeps `1` and `1.0` apart (mantissa/exponent
  `⟨1,0⟩` vs `⟨10,1⟩`) and `LeanNative.Json.getNatValue?` accepts a spelling iff `10^exponent`
  divides the mantissa.
* **Shell limits**: Lean's standard JSON parser materialises `10^N` for a literal
  with exponent `N` before the CLI ever sees the value, so a literal with an astronomically large
  exponent (around `1e1000000000000000000`) aborts the process without a reply, and a literal
  with a million digits takes tens of seconds to parse. `framework/scripts/fake_cli.py` answers `bad-json`
  or `stale` on such lines instead; this is the one place where the two CLIs are allowed to differ.
* Shell-only test command: `{"reset":true}` → restores the initial model and replies
  `{"seq":<n+1>,"view":<init view>}`; any other keys in that line are ignored.
  Determinism is about payloads: the same input lines always yield the same `view` payloads
  and error codes, while `seq` numbers depend on how many successful steps preceded them.

## CLI → client

| reply | meaning | `seq` |
|---|---|---|
| `{"seq":n+1,"view":<node>}` | event applied, new view | advanced |
| `{"seq":n,"error":"stale","view":<node>}` | request `seq` ≠ current; the included view is the current one and may be adopted directly | unchanged |
| `{"seq":n,"error":"bad-path"}` | no node at `path` | unchanged |
| `{"seq":n,"error":"no-handler"}` | node exists but does not accept that event kind (disabled button, non-submitting field, click on text, …) | unchanged |
| `{"seq":n,"error":"bad-json","detail":"…"}` | line is not a valid request | unchanged |

Error precedence: `bad-json` > `stale` > `bad-path` > `no-handler`.

## Node grammar (the UI language on the wire)

| node | JSON |
|---|---|
| text | `{"t":"text","s":"…","style":"title"\|"body"\|"caption"}` (native mode adds `"largeTitle"`, `"title3"`, `"headline"`, `"subheadline"`, `"callout"`, `"footnote"`, `"caption2"`) |
| column | `{"t":"col","c":[…]}` |
| row | `{"t":"row","c":[…]}` |
| button | `{"t":"button","label":"…","role":"plain"\|"primary"\|"destructive","enabled":true\|false}` (native mode adds the roles `"secondary"` and `"cancel"`) |
| field | `{"t":"field","placeholder":"…","value":"…","submits":true\|false}` |
| toggle | `{"t":"toggle","label":"…","on":true\|false}` |
| divider | `{"t":"divider"}` |
| spacer | `{"t":"spacer"}` |

The native shell (framework/native/README.md) also renders these nodes:

| node | JSON | children (`c`) | accepted events |
|---|---|---|---|
| input | `{"t":"input","kind":"plain"\|"secure"\|"multiline"\|"number"\|"decimal"\|"email"\|"letter","label","placeholder","value","submits"}` | — | `input`; `submit` iff `submits` |
| list | `{"t":"list","c":[…]}` | yes | — |
| section | `{"t":"section","header","footer","c":[…]}` | yes | — |
| labeled | `{"t":"labeled","label","value"}` | — | — |
| screen | `{"t":"screen","title","back":bool,"refreshable":bool,"largeTitle":bool,"depth":n,"c":[…]}` (`largeTitle`, default true: a large title that collapses as the page scrolls; `depth`: its place in its navigation stack, 0 the root, at least 1 with `back`: a deeper screen is pushed, a shallower one pops back to it, and the system back button or an edge swipe pops and sends `dismiss`) | yes | `dismiss` iff `back`; `click` iff `refreshable` (pull to refresh) |
| toolbar | `{"t":"toolbar","placement":"trailing"\|"leading"\|"cancel"\|"confirm"\|"bottom","c":[…]}` (in a screen or a sheet: its buttons in the navigation bar's trailing or leading end, `cancel` leading (a `cancel`-role button there is the system Close button, labelled with its label), `confirm` trailing and prominent, `bottom` the toolbar under the page; a pushed screen with a `bottom` toolbar hides a phone's tab bar while it is up, since the tab bar would lie over the toolbar) | yes | — |
| tabs | `{"t":"tabs","labels":[…],"icons":[…],"selected":n,"c":[…]}` | yes (the selected tab's content) | `select` |
| split | `{"t":"split","shown":n,"c":[…]}` (at the root: two or three columns, each a `screen` with its own title and toolbar, side by side where the window has room for them: a sidebar, a list and what the list's choice shows; where it has not, a phone or a narrow window, one column at a time, `shown` naming which, on a stack of the ones before it) | yes (the columns) | none of its own: going back from a column in a narrow window is that screen's `dismiss` |
| sheet | `{"t":"sheet","title","dismissable":bool,"largeTitle":bool,"size":"large"\|"medium","c":[…]}` (`largeTitle`, default false; `medium` opens at half height with a grabber) | yes | `dismiss` iff `dismissable` |
| alert | `{"t":"alert","title","message","style":"alert"\|"actionSheet","c":[buttons]}` (a `cancel`-role button is the Cancel action, a `primary` one the preferred action; `actionSheet` is a confirmation dialog anchored to the control last used) | yes | — |
| picker | `{"t":"picker","label","options":[…],"selected":n}` | — | `select` |
| progress | `{"t":"progress","label"}` | — | — |
| icon | `{"t":"icon","name"}` (an SF Symbols name) | — | — |
| qr | `{"t":"qr","text"}` | — | — |
| share | `{"t":"share","label","text","file"}` (`file`: `text` is a file path, shared as the file) | — | — |
| link | `{"t":"link","label","url"}` | — | — |
| page | `{"t":"page","path"}` (a bundled HTML file) | — | — |
| document | `{"t":"document","doc","remote":bool}` (HTML from someone else, given to the shell under the name `doc` by `document.put`; `remote`: images from the web may load) | — | `input` (the address of a link that was tapped) |
| empty | `{"t":"empty","title","icon","message","c":[actions]}` | yes | — |
| disclosure | `{"t":"disclosure","title","expanded":bool,"c":[…]}` | yes | `toggle` |
| stepper | `{"t":"stepper","label","value":n,"lo":n,"hi":n,"detail"}` (`detail` "" = show the number) | — | `select` |

Any node may also carry `"id":"…"` (`Html.identified id child`, native mode): an identifier for UI tests,
which the shell sets as the node's `accessibilityIdentifier` (on its control, else its label, else its
image). It is not a node of its own: the object is `child`'s, with `child`'s children and events, so
paths and events pass through it.

Any node may also carry `"decor":{"tone","mono","badge","centered","symbol","chevron","swipe","selected","menu","key","keys","pointer","selectable","autofocus","overField"}` (`Html.decorated d child`, native mode):
how it is drawn beyond its kind. `tone` is `"standard"` (the node's own colour), `"secondary"`, `"tint"`,
`"positive"` (green), `"negative"` (red) or `"warning"` (orange); `mono` is monospaced text wrapped at any
character; `badge` draws a text as a capsule in its tone; `centered` centres a text; `symbol` is an SF Symbols name drawn before a button's, a labeled row's or a text's
label; `chevron` marks a button that opens something (a link: in a list its whole row is the button, with a
disclosure chevron); `swipe` (`"none"`, `"leading"` or `"trailing"`) makes a button inside a list's row that
row's swipe action on that edge: it is not drawn in the row, the row is swiped for it, and the action shows the
button's label and `symbol` in its tone (else red for `destructive`, the tint for `primary`) and sends its
`click`. An edge's actions are in the tree's order, the first nearest the edge and what a full swipe does; a
disabled button is no action. Outside a list's row it is the button it was. `selected`, on a list's row, says
it is the chosen one (the mailbox whose mail is listed, the message being read): it is drawn on the platform's
selection colour and read as selected. A row newly chosen (one that was not, told apart by its `id`, else by its
place) is scrolled into view, by as little as it takes and not at all when it is in view already; a row that stays
chosen stays where the person scrolled it, and several rows chosen at once move nothing. `menu` makes a button
inside a list's row an item of that row's context menu (a right click on a Mac, a long press on a phone): like a
swipe action it is not drawn in the row, and the item shows the button's label and `symbol`, red for
`destructive` and greyed when disabled, and sends its `click`; the items are in the tree's order, and one button
may be a swipe action and a menu item. `key` is a key
equivalent, for a keyboard: the modifiers `cmd`, `shift`, `alt` and `ctrl` joined with `+`, then one key (a
character, or `return`, `escape`, `tab`, `space`, `delete`, `up`, `down`, `left`, `right`), as in `"cmd+r"` or
`"ctrl+cmd+a"`. The modifiers and a named key are read in any case. A capital letter is its small one with
`shift`: `"G"` is `"shift+g"`, another key than `"g"`, and `"cmd+K"` is cmd-shift-K. Any other character is
itself, also one typed with shift: `"#"` is the key that types `#` (Shift-3 on a US keyboard), as `"?"` is; and
`"shift+3"` is the 3 key with shift, whatever that types (on a US keyboard the same press as `"#"`).
Pressed, it sends the node's `click` (an enabled button's, a refreshable screen's); on an `input` or a `field`,
which has none, it puts the cursor in the field. A key reaches what is on top: with a sheet up only
the sheet's nodes, with an alert up none; of two nodes with one key the first in the tree has it; and a key with
neither `cmd` nor `ctrl` does nothing while a field is being typed in, unless the node claims it with
`overField`. `overField` (`Html.keyOverField`) lets the node's `key` reach it over a one-line field being typed in
(an `input` that is not `multiline`, or a `field`), which keeps the keyboard: a command bar's `up` and `down` move
its list's choice and `return` runs it. It takes only `up`, `down` and `return` with no modifier; on any other key it
changes nothing, and every other key, typed letters among them, is the field's as before. A multi-line input
keeps its own `up`, `down` and `return`, and a field with a word being composed in it (an input method's marked
text) keeps them until the word is done. Over a field the claimed `return` is the node's click and not the field's
`submit`; the on-screen keyboard's return is no key and is still the field's. A Mac lists the keys in its menu bar under
each node's label, where a system command of the same key gives way. Two keys are the shell's own unless a node
takes them: `cmd+[` and `escape` send the `dismiss` of the screen a person would go back from, and `escape` that of a
dismissable sheet. Escape does so also while a field is being typed in, unless a word is being composed in it (an
input method's marked text), whose own key it then is. `keys` is a list of more key equivalents for the same node (`Html.keys`), each written and
handled as `key` is: a letter beside a command key, `["e","cmd+e"]`, or two keys for one move, `["j","down"]`.
Each is a key of its own, listed under the node's label, and refused while a field is being typed in unless it has
`cmd` or `ctrl` (`overField` is `key`'s claim alone); `key` comes first, then these in order, and a key the node
already has is not repeated.
Decorations merged by `Html.decor` add their `keys` up, the inner first. Every field's default
(`"standard"`, `false`, `"none"`, `""`, `[]`) changes nothing, and a shell decodes an absent `decor` or field as its default, so
old and new trees and shells read each other. Like `id` it is not a node: the object, children and events
are `child`'s. `Html.decor` merges decorations, so `(body s).tone .positive |>.mono` is one `decor`. `pointer` (`"cmd"` or `"shift"`) on a button inside a list's row makes it the row's click with that
modifier key held (control counts as `cmd`; with both held, `shift`): it is not drawn in the row, it sends its own
`click` and the row's plain click is not sent, and a disabled one sends nothing. A finger has no modifier.
`selectable` on a `text` lets the person select its words (a drag, a double click) and brings the platform's
own menu on them (Copy, Look Up, Translate, Share); no event is sent, and inside a list's row it changes nothing.
`autofocus` on an `input` or a `field` gives it the keyboard when it appears, as a tap on it would (a command
bar's field as its sheet opens): once for each appearance, so a new tree that keeps the field at its `path` and
marked leaves the keyboard where the person put it. It appears again when it comes back after its node was gone,
when its `path` changes, or when a field that was not marked is marked; no event is sent, and on any other node it
changes nothing.

Events added with them: `{"k":"select","value":n}` (a tab, a picker option, a stepper value) and
`{"k":"dismiss"}` (back from a screen, a sheet swiped away).

Key order within an object is unspecified (the CLI emits keys alphabetically).
Strings are UTF-8; `"`, `\` and control characters are JSON-escaped, so a node
never contains a raw newline.

## What a client may send ("advertised" controls)

A control is *advertised* when the node at `path` accepts the event kind:

| node | accepted events |
|---|---|
| `button` with `"enabled":true` | `click` |
| `field` | `input`; and `submit` iff `"submits":true` |
| `toggle` | `toggle` |
| anything else | none |

**Guarantee (machine-checked in Lean, `LeanNative.Html.advertises_iff`):** for the
view the CLI emitted, a `(path, event)` pair is advertised **iff** dispatching it
yields a message. So a client that only fires advertised controls with the right
`seq` never receives `bad-path` or `no-handler`.

## Commands (apps with commands)

An app built as a `CmdApp` (`framework/lean/LeanNative/Cmd.lean`; the Send example) asks its host to do
things. Its CLI (`LeanNative.CmdCli.main`) speaks everything above, plus:

* **Every view reply carries `"cmds"`**, the commands that step asked for (possibly `[]`), in the JSON of
  Lean's derived `ToJson` for the app's `Cmd` type: `{"seq":n+1,"view":<node>,"cmds":[…]}`. The initial
  line and `reset` replies carry `"cmds":[]`. Error replies carry none. The commands of a step are
  `cmds msg m` for the message `msg` the step ran and the model `m` **before** it (`Session.step`).
* **Host answers**: `{"host":<answer>}`, where `<answer>` is a value of the app's `Host` type in the JSON
  of Lean's derived `FromJson`. There is no `seq` check: answers arrive asynchronously, and `update`
  decides what an answer means in the current model. The reply is a view at `seq + 1` with that step's
  `cmds`; an answer that does not decode is `bad-json` and changes nothing.
* **Shell-only test command** `{"samples":true}`: the Lean CLI replies `{"seq":n,"samples":[…]}`, plausible
  host answers in the current model, from the app's `CmdCli.Options.samples`, for test drivers that
  need plausible answers to send.

Line precedence: `reset`, then `samples`, then `host` (when the key is present), then a user event.

The JSON format of commands and answers (both CLIs, and the generated iOS host boundary):

| Lean | JSON |
|---|---|
| structure | object with every field; an `Option` field that is `none` is `null`, and a missing `Option` key decodes as `none` |
| constructor with fields | `{"<ctor>":{"<field>":…}}`, exactly one key |
| constructor without fields | `"<ctor>"` |
| `Nat` | a number with no more fractional digits than its exponent, not negative (`5`, `1e0`, `-0`; not `1.0`) |
| `String`, `Bool`, `List`, `Option` | string, boolean, array, `null` or the value |

## Capabilities (native mode): authentication and the Keychain

In native mode a reply may carry `"caps":[{"id":n,"name":"…","args":{…}}]`: requests to the shell, each answered
once with `{"id":n,"result":{…}}`. The names, arguments and answers are the table of
`framework/lean/LeanNativeShell/Capabilities.lean` (printed into `LeanNativeShell.h`), and
`framework/native/README.md` describes them. The ones below are stated here because an app's security rests on
them. Everything in this section is additive: a request without `access`, `context` or `keep` is sent and
answered as it was before these existed, and a shell that does not know `auth.end`, `keychain.protect` or
`keychain.attributes` answers `{"error":"unknown capability <name>"}`.

**An item behind the person's presence.** `"access":"userPresence"` in a keychain request asks for an access
control in place of the protection class: the Keychain gives the value only after Face ID, Touch ID or the
passcode. `status` is an `OSStatus` throughout (`0`, `-50` errSecParam, `-25293` errSecAuthFailed, `-25299`
errSecDuplicateItem, `-25300` errSecItemNotFound, `-25308` errSecInteractionNotAllowed).

| name | args | result |
|---|---|---|
| `keychain.add` | `key`, `value` or `hex`, `service`?, `synchronizable`?, `access`? | `{"ok","status","exists"}`; with `access` and the item added, also `"access":"userPresence"`. `access` with `synchronizable`, or any other `access`: `{"ok":false,"status":-50,"exists":false}`, the Keychain untouched |
| `keychain.set` | `key`, `value` or `hex`, `service`?, `synchronizable`? | `{"ok","status"}`; with `access`: `-50`; over an item behind the person's presence: `-25308`, the item as it was |
| `keychain.protect` | `key`, `service`?, `access`? (`"userPresence"` only) | `{"ok","status","changed"}`, with `ok` also `"access":"userPresence"`: the item is put behind the access control in place (one `SecItemUpdate`; never a delete, never an add, never a read of the value). `changed` is false when it already was. `-25300`: no such item; `-50`: `synchronizable`, or another `access`; any failure leaves the item as it was |
| `keychain.attributes` | `key`, `service`?, `synchronizable`? | `{"status","accessible","userPresence","synchronizable"}`: `accessible` a string or null, the other two booleans; never the value. `{"status":-25300,"accessible":null,"userPresence":false,"synchronizable":false}` for no such item. On a device the Keychain gives no attributes of an item behind an access control; while the device is unlocked that refusal is answered `{"status":0,"accessible":null,"userPresence":true,"synchronizable":false}`, and `keychain.protect` answers `changed` false for it |
| `keychain.get` | `key`, `service`?, `synchronizable`?, `hex`?, `context`? | `{"value"\|"hex":…\|null,"status"}`; `-25308` for an item behind the person's presence unless `context` names a kept authentication that lives |
| `auth` | `reason`, `keep`? (seconds) | `{"ok":true}` or `{"ok":false,"error","name","code","domain"}`; with `keep` above 0, a yes is `{"ok":true,"context":"<id>"}` |
| `auth.end` | `context` | `{"ok":true}` |

**The Keychain capability never prompts and never blocks the main thread.** Every `keychain.get` and
`keychain.attributes`, and every update of an existing item (`keychain.set`, `keychain.protect`), runs under an
authentication context: the kept one a live `context` names, otherwise one that allows no interaction. A read
the Keychain would have had to ask the person for is answered `-25308` instead. A `context` that has ended, or
never was, is treated as none.

**The lifetime of a kept authentication.** `auth` with `keep` (clamped to at most 60 seconds) keeps the
authentication the person gave under an unguessable id. It is invalidated and its id forgotten at the first of:
`auth.end`; `keep` seconds after the answer; the app entering the background. Not when the app resigns active,
which the Face ID sheet itself causes. Any number of reads may name it while it lives, and none of them asks
again: the kept context allows no interaction, so a read it does not satisfy is refused. An answer that arrives
with the app already in the background keeps nothing: `{"ok":true}` without `context`.

**A simulator.** On a simulator without a passcode `auth` answers `{"ok":true,"note":"simulator without a
passcode"}` as before, with a `context` when `keep` asked for one (it has checked nothing and satisfies no
access control). A simulator whose Keychain refuses an access control for want of a passcode has `keychain.add`
store the item in the plain class and `keychain.protect` leave it as it is, each answering
`"access":"unlocked"`; a device answers the status and stores nothing unprotected. A simulator's Keychain may
also take the access control and not hold the item to it (the iOS 27.2 simulator does): a read without a
context is then not refused there.

## Capabilities (native mode): hardware enclave keys, sealing, and entropy

Portable, platform-neutral cryptography capabilities backed by Apple Secure Enclave, Android StrongBox
(Titan M2), Android Trusty TEE KeyMint, or Silo EL2 Vault. These capabilities are strictly
protocol- and chain-agnostic; applications protect secrets for non-hardware curves at rest with
`enclave.seal` / `enclave.unseal`.

**Key operations (`key.*`).** `alg` selects the asymmetric algorithm (`"p256"` default and guaranteed
cross-platform hardware baseline; `"ed25519"` and `"x25519"` optional on TEE KeyMint ≥ 2.0; `"mlKem768"`
and `"mlDsa65"` reserved for post-quantum enclaves). `backed` identifies where the private key lives:
`"secureEnclave"`, `"strongbox"`, `"keymint"`, `"el2Vault"`, or `"software"`. `access` is `"unlocked"`
(default) or `"userPresence"` (requires Face ID, Touch ID, or device confirmation). `hardware` is
`"required"` (default: fail closed with `kind: "unsupported"` rather than silently downgrading to
software) or `"preferred"` (allows software fallback only on simulators / development hosts).

| name | args | result |
|---|---|---|
| `key.create` | `key`, `service`?, `alg`? (`"p256"`), `access`?, `hardware`? | `{"ok":true,"alg":…,"publicKey":hex,"backed":…,"access":…}` |
| `key.publicKey` | `key`, `service`? | `{"ok":true,"alg"?:…,"publicKey":hex}` |
| `key.agree` | `key`, `peerPublicKey` (hex), `service`?, `context`? | `{"ok":true,"alg"?:…,"sharedSecret":hex}` |
| `key.sign` | `key`, `message` (hex) or `digest32` (hex32), `service`?, `context`? | `{"ok":true,"alg"?:…,"signature":hex}` |
| `key.delete` | `key`, `service`? | `{"ok":true}` (succeeds when absent) |
| `key.info` | `key`, `service`? | `{"ok":true,"exists":true,"alg":…,"publicKey":hex,"backed":…,"access":…}` or `{"ok":true,"exists":false}` |

Raw wire encodings per algorithm:
* `p256`: 65-byte uncompressed SEC1 public key (`0x04||x||y`), 32-byte ECDH shared secret, 64-byte raw `r||s` ECDSA-SHA256 signature.
* `ed25519`: 32-byte public key, 64-byte EdDSA signature (no `key.agree`).
* `x25519`: 32-byte public key, 32-byte ECDH shared secret (no `key.sign`).
* `mlKem768` (FIPS 203): 1184-byte encapsulation key, 32-byte shared secret (no `key.sign`).
* `mlDsa65` (FIPS 204): 1952-byte verification key, 3309-byte signature (no `key.agree`).

**Hardware-bound sealing (`enclave.seal` / `enclave.unseal`).** Wrap and unwrap opaque application
secret blobs (up to 16 KiB plaintext) under a non-exportable hardware key. Optional `aad` (hex) is
cryptographically bound to the ciphertext; `unseal` fails closed on modified blobs or mismatched `aad`.
On Apple Secure Enclave, sealing uses `kSecKeyAlgorithmECIESEncryptionCofactorVariableIVX963SHA256AESGCM`
over `0x01 || SHA256(aad) || plaintext` with constant-time AAD verification on unwrap.

| name | args | result |
|---|---|---|
| `enclave.seal` | `key`, `plaintext` (hex, ≤ 16 KiB), `service`?, `aad`? (hex), `access`?, `hardware`?, `context`? | `{"ok":true,"blob":hex,"backed":…}` |
| `enclave.unseal` | `key`, `blob` (hex), `service`?, `aad`? (hex), `context`? | `{"ok":true,"plaintext":hex,"backed":…}` |

Errors from `key.*` and `enclave.*` return `{"ok":false,"error":…,"kind":…,"code"?:…,"domain"?:…,"detail"?:…}`
with `kind ∈ {"unsupported","denied","cancelled","malformed","failed"}`. Private-key operations never
prompt on the main thread; when `access` is `"userPresence"`, callers pass a live `context` obtained
from `auth` (with `keep`), or the shell fails closed (`denied` / `interactionNotAllowed`).

**Hardware entropy (`random.bytes`).** Request `count` (`0..4096`) cryptographically random bytes:
`{"ok":true,"hex":…}`. Backed by `SecRandomCopyBytes` (seeded from Secure Enclave TRNG) on Apple,
hardware CSPRNG seeded by Titan M2 / ST54L TRNG on Android, and SMCCC TRNG / BLAKE3-DRBG on Silo EL2.
**Fail-closed contract:** if hardware entropy is unavailable or unhealthy, the shell MUST return
`{"ok":false,"error":"unsupported","kind":"unsupported"}` or `{"ok":false,"error":"failed","kind":"failed",…}`
and MUST NEVER fall back to non-cryptographic PRNGs, timestamps, or zero-filled buffers.

**Verified hardware algorithm matrix.**

| Algorithm | Titan M2 (StrongBox) | Tensor G4 Trusty TEE (KeyMint 3.0) | Apple Secure Enclave |
|---|---|---|---|
| P-256 (ECDSA + ECDH) | Yes | Yes | Yes |
| P-384 (ECDSA + ECDH) | Yes | Yes | No (software only) |
| Ed25519 / X25519 (Curve25519) | No (excluded from StrongBox) | Yes (KeyMint ≥ 2.0) | No (software only) |
| AES-GCM / HMAC-SHA256-512 | Yes | Yes | Internal sealing (ECIES/AES-GCM) |
| RSA-2048 | Yes | Yes | No |
| ML-KEM-768/1024 (FIPS 203) | No on Titan M2 (future Titan M3) | Not in Tensor G4 KeyMint 3.0 | Yes |
| ML-DSA-65/87 (FIPS 204) | No on Titan M2 (future Titan M3) | Android 17+ KeyMint | Yes |
| Non-hardware curves (e.g., `secp256k1`) | No | No | No |

Guaranteed cross-platform hardware intersection today: **P-256 (ECDSA + ECDH) + hardware-bound
`enclave.seal` / `enclave.unseal` + hardware TRNG (`random.bytes`)**.
