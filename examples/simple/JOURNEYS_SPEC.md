# Living Specification

## Counting, greeting, notes, and opening the site

A person launches Simple, counts up and down against the Lean model, types their name, jots down two notes and clears them, and asks the shell to open leannative.com.

### Steps

- ✓ Launching starts at Count: 0 with nobody greeted and note actions disabled
- ✓ Tapping '+1' three times and '−1' once matches the pure model update, and typing 'Ada' greets her
- ✓ Adding 'Buy milk' and 'Prove it in Lean' lists them in order, and 'Clear' removes them
- ✓ Opening 'leannative.com' asks the shell capability and reports its answer

### Visual Checkpoints

- `simple-launch` — The counter reads 'Count: 0' and the greeting reads 'Nobody yet'
- `simple-counter` — The counter reads 'Count: 2' and the greeting reads 'Hello, Ada'
- `simple-notes` — The notes read '2 notes', 'Buy milk' and 'Prove it in Lean'
