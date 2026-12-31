# Working here

- Language: Blood 0.0.22 (`~/.blood/bin/blood`). It is new, so do not guess: run `blood guide`, `blood guide std`, `blood guide language`, `blood guide traps`, and `blood show NAME --sig` before using a function.
- Run `blood check` and `blood test` after every edit. Both must pass before a commit.
- `src/corrector.py` runs a larger model over each finished phrase. `src/words.blood` reads word lists, which are notes called "Words for ...". Never commit a real list.
- `speakers/` is a small Swift program that says who is speaking, using FluidAudio (Apache 2.0). `src/speakers.blood` matches its times to words. `src/sound.m` records and runs the helpers.
- `src/quotes.blood` writes quotes. `src/notion.m` is the only code that goes online, and only when a quote is sent. Tests use a stand-in server on this Mac.
- `src/notes.blood` finds, names and saves notes. It has no window code. `src/main.blood` is the window.
- Tests use temporary folders. Never read or write `~/Documents/Notebook` in a test.
- Never commit notes, transcripts, recordings, names or personal paths. The code will be public.
