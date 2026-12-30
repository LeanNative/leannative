# Living Specification

## 1. Counting, typing, text patterns, keys, refused steps and the Home button on the Demo tab

A person counts with '+1' as the Lean model does, types names into the greeting, finds the count and the caption by pattern, counts with the keyboard's keys, is refused a missing control and a disabled one, and sends the app to the background and back.

### Steps

- ✓ Launching shows 'Count: 0' and 'Nobody yet'
- ✓ Tapping '+1' twice gives the count the app's own update gives: 'Count: 2'
- ✓ Typing replaces the name: 'Hello, Ada', then 'Hello, Grace Hopper', and an empty name is 'Nobody yet'
- ✓ Patterns: 'Count: 12' has two digits, and the caption ends in 'inside the iOS app.'
- ✓ The keys 'cmd+k' and 'down' each count one: 'Count: 13', then 'Count: 14'
- ✓ In 'Command keys', 'down', 'down' and 'up' choose 'Reply', then 'Snooze', and 'return' runs 'Snooze' while the field keeps the keyboard
- ✓ Typed keys stay the field's: 'r' is typed, leaves 'Reply' the one choice, and 'return' runs 'Reply'
- ✓ 'escape' closes 'Command keys' while its field has the keyboard, and 'Count: 14' stays
- ✓ The keys '#' and 'G', typed with shift, are their buttons': 'Keys: #', then 'Keys: # G'; 'g' is another: 'Keys: # G g'
- ✓ The keys 'j' and 'cmd+j' each count one: 'Count: 15', then 'Count: 16'; after 'cmd+f', 'j' is typed: 'Hello, j', and 'Count: 16' stays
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
- ✓ The keys: 'escape' closes the sheet; 'Open a screen' in it, and 'escape' goes back from 'Pushed', as 'cmd+[' does
- ✓ 'Alert' shows 'An alert' until its 'OK'
- ✓ Holding the stepper's halves takes 'Copies' to '5' and back to '1'
- ✓ The last probe, 'Push complete (the first notice)', is scrolled to, tapped and answered

### Visual Checkpoints

- `journey-widgets` — The Widgets tab shows 'Fee priority' and 'Copies'

## 3. A hostile letter: formatted, reaching nobody, its pictures only when asked for

A person opens a letter that tries every way HTML has to reach the network. It shows formatted and whole and nothing is asked for; a tapped link only says where it goes; and 'Show images' fetches its images and nothing else.

### Steps

- ✓ 'Letter' shows 'Formatted words.' down to 'The last line.', and 'Under the letter.' after it
- ✓ Ten seconds later it has still asked for nothing: 'Requests: none'
- ✓ Tapping 'Open the offer' says where it goes, 'link?who=me', and opens nothing: 'Requests: none'
- ✓ 'Show images' fetches its images, 'img-plain' among them, and images alone

### Visual Checkpoints

- `journey-letter` — The letter reads 'Formatted words.' under 'Requests: none'
- `journey-letter-images` — The requests name 'img-plain'
