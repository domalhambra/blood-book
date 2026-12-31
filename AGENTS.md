# Working on BloodBook

Read `docs/how-it-works.md` first. It says where things are.

## Before every commit

Run `./check.sh`. It compiles, runs the tests, checks both languages for warnings, and refuses files over 700 lines, functions over 100, and anything private. Do not weaken it to get past it.

After changing how anything looks or behaves on screen, also run the self-test for it and look at the pictures: `./try.sh look|drag|desk|dictate|quit|names|marks`. These open windows that take the keyboard, so run them only when nobody is typing on this Mac.

## Rules

- **Put code where someone would look for it.** One file, one subject. No files called utils, helpers or common.
- **Rules are pure and tested. Effects are thin.** Decide in a file without effects, with a test for each rule, then do what it says somewhere else.
- **Never lose words.** If saving, typing or correcting fails, keep the words somewhere and tell the person plainly. Do not swallow a failure.
- **Never overwrite what the person edited.**
- **One name for one thing.** No unexplained numbers. Say what a value is.
- **Comments say why,** or what a reader could not see. Every file opens with what it is for.
- **Do not build ahead.** No option, layer or setting until something uses it. Delete what nothing calls.
- **Fix a bug with a test that fails without the fix.** Use accented letters, curly quotes and emoji in tests: transcripts have them.

## Traps

- Blood is 0.0.22 and new. Do not guess: run `blood guide`, `blood guide traps` and `blood show NAME --sig` (`~/.blood/bin/blood`).
- Slicing a Blood string inside a character crashes the app.
- Never press Listen, Speak or Call in a test: it records for real. `BLOODBOOK_TEST_WAV` plays a file instead.
- With `BLOODBOOK_DIR` set the app is in a self-test: it takes no key and types in no other app. Never read or write `~/Documents/Notebook` in a test.
- Never commit notes, word lists, transcripts, recordings, names or personal paths. The code will be public.
