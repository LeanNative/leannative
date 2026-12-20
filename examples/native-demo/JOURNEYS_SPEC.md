# Living Specification

## 1. Counting, typing, text patterns, keys, refused steps and the Home button on the Demo tab

A person counts with '+1' as the Lean model does, types names into the greeting, finds the count and the caption by pattern, counts with the keyboard's keys, is refused a missing control and a disabled one, and sends the app to the background and back.

### Steps

- ✓ Launching shows 'Count: 0' and 'Nobody yet'
- ✓ Tapping '+1' twice gives the count the app's own update gives: 'Count: 2'
- ✓ Typing replaces the name: 'Hello, Ada', then 'Hello, Grace Hopper', and an empty name is 'Nobody yet'
- ✓ Patterns: 'Count: 12' has two digits, and the caption ends in 'inside the iOS app.'
- ✓ The keys 'cmd+k' and 'down' each count one: 'Count: 13', then 'Count: 14'
- ✓ In 'Commands', 'down', 'down' and 'up' choose 'Reply', then 'Snooze', and 'return' runs 'Snooze' while the field keeps the keyboard
- ✓ Typed keys stay the field's: 'r' is typed, leaves 'Reply' the one choice, and 'return' runs 'Reply'
- ✓ Tapping 'noSuchControl', or 'Start' while it ticks, leaves 'Count: 0' as it was
- ✓ The Home button and back: the log says 'went to the background' and 'back in the foreground'

### Visual Checkpoints

- `journey-demo` — The Demo tab reads 'Count: 0' and 'Nobody yet'

## 2. The sheet, the alert, the Copies stepper, and a probe below the fold

A person opens and closes the sheet, pulls it down to close it, answers the alert, holds the Copies stepper up to 5 and back to 1, then scrolls the Probes tab to its last probe and asks it.

### Steps

- ✓ The Widgets tab shows 'Fee priority' and 'Copies'
- ✓ 'Open sheet' shows 'Swipe down or tap Close.' until 'Close'
- ✓ 'Open sheet' again, and a drag of 'Swipe down or tap Close.' downwards closes the sheet
- ✓ 'Alert' shows 'An alert' until its 'OK'
- ✓ Holding the stepper's halves takes 'Copies' to '5' and back to '1'
- ✓ The last probe, 'Push complete (the first notice)', is scrolled to, tapped and answered

### Visual Checkpoints

- `journey-widgets` — The Widgets tab shows 'Fee priority' and 'Copies'
