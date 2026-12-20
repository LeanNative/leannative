import LeanNative.Wire

namespace LeanNative

/-- Erase handlers: this is exactly what the CLI serializes in its replies. -/
def Html.toWire {msg : Type} : Html msg → Wire
  | .text s st => .text s st
  | .col cs => .col (cs.map toWire)
  | .row cs => .row (cs.map toWire)
  | .button l r c => .button l r c.isSome
  | .field p v _ s => .field p v s.isSome
  | .toggle l on _ => .toggle l on
  | .divider => .divider
  | .spacer => .spacer
  | .input k l p v _ s => .input k l p v s.isSome
  | .list cs => .list (cs.map toWire)
  | .section h f cs => .section h f (cs.map toWire)
  | .labeled l v => .labeled l v
  | .screen t b cs r lt d => .screen t b.isSome (cs.map toWire) r.isSome lt d
  | .toolbar cs p => .toolbar (cs.map toWire) p
  | .tabs ls is sel _ cs => .tabs ls is sel (cs.map toWire)
  | .split sh cs => .split sh (cs.map toWire)
  | .sheet t d cs lt sz => .sheet t d.isSome (cs.map toWire) lt sz
  | .alert t m cs st => .alert t m (cs.map toWire) st
  | .picker l os sel _ => .picker l os sel
  | .progress l => .progress l
  | .icon n => .icon n
  | .qr t => .qr t
  | .share l t f => .share l t f
  | .link l u => .link l u
  | .page p => .page p
  | .document d r _ => .document d r
  | .empty t i m cs => .empty t i m (cs.map toWire)
  | .disclosure t e _ cs => .disclosure t e (cs.map toWire)
  | .stepper l v lo hi _ d => .stepper l v lo hi d
  | .identified i h => .identified i (toWire h)
  | .decorated d h => .decorated d (toWire h)

end LeanNative
