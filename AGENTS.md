# Working here

- Language: Blood 0.0.22 (`~/.blood/bin/blood`). It is new, so do not guess: run `blood guide`, `blood guide std`, `blood guide language`, `blood guide traps`, and `blood show NAME --sig` before using a function.
- Run `blood check` and `blood test` after every edit. Both must pass before a commit.
- `src/corrector.py` runs a larger model over each finished phrase. `src/words.blood` reads word lists, which are notes called "Words for ...". Never commit a real list.
- `speakers/` is a small Swift program that says who is speaking, using FluidAudio (Apache 2.0). `src/speakers.blood` matches its times to words. `src/sound.m` records and runs the helpers.
- `src/quotes.blood` writes quotes. `src/notion.m` is the only code that goes online, and only when a quote is sent. Tests use a stand-in server on this Mac.
- `src/notes.blood` finds, names and saves notes. It has no window code. `src/main.blood` is the window.
- `src/look.blood` holds every color, size and speed. `src/capsule.blood` draws the capsule, in the window and floating. `src/desk.m` holds the menus and the menu bar icon.
- `src/dictate.blood` holds the pure dictation state machine, stretch splitting, tidying and note joining (`src/dictate_tests.blood` tests it); `src/dictate.h` and `src/dictate.m` hold the hot key, recorder and typing bridge.
- Blood draws the capsule on its overlay layer, above the NSTextView. It takes clicks there straight from the event queue, so an NSEvent monitor never sees them: `watch_drags` in `src/bridge.m` looks at the queue instead.
- `./try.sh look|drag|desk|dictate|names|marks` runs a self-test on made-up notes and takes pictures. Look at them after changing how anything is drawn. Never press Listen, Speak or Call in a test: it records for real.
- Tests use temporary folders. Never read or write `~/Documents/Notebook` in a test.
- Never commit notes, transcripts, recordings, names or personal paths. The code will be public.
