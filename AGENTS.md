# Working here

- Language: Blood 0.0.22 (`~/.blood/bin/blood`). It is new, so do not guess: run `blood guide`, `blood guide std`, `blood guide language`, `blood guide traps`, and `blood show NAME --sig` before using a function.
- Run `blood check` and `blood test` after every edit. Both must pass before a commit.
- `src/notes.blood` finds, names and saves notes. It has no window code. `src/main.blood` is the window. `src/bridge.m` is the only file that calls Apple's code.
- Tests use temporary folders. Never read or write `~/Documents/Notebook` in a test.
- Never commit notes, transcripts, recordings, names or personal paths. The code will be public.
