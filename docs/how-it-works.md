# How BloodBook works

## The two halves

**Blood decides, Objective-C does.** Blood holds the state, the rules and most of the drawing. Objective-C holds what only Apple's code can do: the text view, sound, menus, the held key, typing in other apps. They meet in two places:

- Blood calls `nb_*` functions, all declared in `src/mac.blood`.
- Objective-C posts short lines of text with `nb_post`. `src/events.blood` turns each into a typed event, and `mac_event` in `src/main.blood` hands it to the part it belongs to.

Nothing else crosses. Objective-C never decides what a word, a highlight or a dictation means.

## Where things are

| To change | Look in |
|---|---|
| Finding, naming and saving notes | `notes.blood` (rules), `library.blood` (doing it) |
| Recording into a note | `recording.blood`, `sound.m` |
| Merging new readings without touching edited words | `live.blood` (rules), `live.m` |
| Who is speaking | `speakers.blood` (rules), `speakers/` (the model), `margin.m` (names on the page) |
| Dictating into other apps | `dictate.blood` (rules), `dictating.blood` (doing it), `dictate.m` (key and typing), `dict_box.blood` (looks) |
| Highlights and quotes | `quotes.blood` (rules), `highlights.blood`, `highlights.m`, `notion.m` |
| The capsule, in the window or floating | `capsule.blood` (looks), `floating.blood` (place and hover), `floating.m` (dragging) |
| The page's text and styling | `page.m`, `margin.m` |
| Colors, sizes and speeds | `look.blood` |
| Menus and the menu bar icon | `desk.m` |
| Closing, reopening and quitting | `window.m` |
| Word lists | `words.blood` |

A file of rules is pure: it reads no file, clock or screen, and has a `_tests` file beside it.

## From sound to text

1. `recorder.m` turns any sound into 16 kHz mono.
2. A quick model (`whisper_blood`, run as a separate program) reads the current phrase about every 0.4 seconds. Those words are gray on the page.
3. When a phrase ends, a larger model (`corrector.py`) reads it again. The result replaces the gray words, but never a word the person has edited.
4. For Listen and Call, the `speakers` program says who spoke when. `speakers.blood` matches those times to words.

Dictation has its own copy of steps 1 to 3, so it works while a note is recording. On release it sends the whole stretch to the larger model, and waits at most 3 seconds before using the quick words. The larger model stays loaded for ten minutes.

## What surprises people

- **The capsule is above the text view, on Blood's overlay layer.** Blood takes clicks there straight from the event queue, so an `NSEvent` monitor never sees them. `nb_watch_drags` in `floating.m` looks at the queue instead.
- **Closing and quitting are taken over from Blood** in `window.m`. Blood turns "quit" into "close each window", which would leave the app running with none, and it shows a window again after its close is answered.
- **Some names still say Notebook:** the notes folder, the models folder, the Keychain entry and the app's identifier. Changing them would lose notes, the Notion key and the permissions given in macOS. They are defined once, in `internal.h` and `build.sh`.
- **Reading what is typed at the cursor is not always possible.** Many apps do not say whether the cursor is in a text field. Then the words are pasted anyway, and by default today's note keeps a copy.
- **Only `notion.m` goes online,** and only when a quote is sent.
