// Global dictation hotkey, independent dictation session, cursor inspection, and pasting at the cursor.
// Leaves shared audio capture to recorder.m and speech subprocess control to speech.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Registers the hold-to-dictate hotkey: 0 off, 1 Option-Space, 2 Control-Option-Space.
int32_t nb_key(uint32_t which);

// Returns 1 when Handy is running and also uses Option-Space.
int32_t nb_key_shared(void);

// Starts an independent dictation recording; returns -1 if busy or -2 if no speech engine is available.
int32_t nb_dict_start(void);

// Stops capturing dictation audio so the remaining words finish arriving.
int32_t nb_dict_stop(void);

// Cancels dictation immediately and drops any late words from the run.
int32_t nb_dict_cancel(void);

// Returns the milliseconds of dictation audio captured so far.
int32_t nb_dict_ms(void);

// Returns the current dictation microphone loudness level from 0 to 100.
int32_t nb_dict_level(void);

// Sends the comma-separated word-list hint to dictation's accurate corrector model.
int32_t nb_dict_words(const uint8_t *terms, size_t n);

// Sends the dictation audio stretch `[from_ms, to_ms)` to the accurate corrector model.
int32_t nb_dict_fix(uint64_t from_ms, uint64_t to_ms);

// Inspects the frontmost cursor target (2 own page, 1 editable, 0 unknown, -1 not editable, -2 no permission) and writes the app name to `name`.
int32_t nb_target(uint8_t *name, size_t cap);

// Returns 1 when a leading space is needed before pasting dictated text at the cursor.
int32_t nb_target_joins(void);

// Pastes `text` at the cursor and restores the previous clipboard afterward; posts "dT 1" or "dT 0".
int32_t nb_type(const uint8_t *text, size_t n);

// Undoes the last pasted dictation in the frontmost app, or returns -1 if another app is now in front.
int32_t nb_untype(void);

// Prompts macOS Accessibility permission for pasting into other apps.
int32_t nb_allow_typing(void);

// Reads a dictation preference: 0 hotkey, 1 tidy up, 2 keep a copy in today's note.
int32_t nb_dict_pref(uint32_t what);

// Saves a dictation preference: 0 hotkey, 1 tidy up, 2 keep a copy in today's note.
int32_t nb_dict_pref_set(uint32_t what, uint32_t to);
