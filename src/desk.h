// Menus, menu bar icon, note folder and trash, date formatting, audio duration, and saved preferences.
// Leaves window layout to window.m and audio recording to sound.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Opens the recording-kind and word-list menu at window point `(x, y)` from the top left.
int32_t nb_menu_record(float x, float y, uint32_t kind, const uint8_t *lists, size_t n);

// Opens the recording menu on the floating box window, optionally including "Put back".
int32_t nb_menu_record_box(float x, float y, uint32_t kind, const uint8_t *lists, size_t n, uint32_t put_back);

// Opens the note actions menu at `(x, y)`, or at the mouse cursor when both are 0.
int32_t nb_menu_more(float x, float y, uint32_t audio);

// Updates the menu bar icon and menu: 0 idle, 1 recording, 2 recording with the floating box hidden.
int32_t nb_tray(uint32_t state);

// Formats a recording's path and duration into a human-readable line like "Heard today at 5:13 PM, 14 minutes".
int64_t nb_heard(const uint8_t *path, size_t n, uint8_t *buf, size_t len);

// Formats a Unix timestamp into a relative label like "Edited 3 days ago".
int64_t nb_edited(int64_t at, uint8_t *buf, size_t len);

// Returns the duration of an audio file in whole seconds, or -1 if it cannot be read.
int32_t nb_sound_len(const uint8_t *path, size_t n);

// Formats the current date and time: 0 for filenames, 1 for reading, 2 for month and day.
int64_t nb_stamp(uint32_t form, uint8_t *buf, size_t len);

// Copies the path to the notes folder into `buf`.
int64_t nb_folder(uint8_t *buf, size_t len);

// Moves the file at `path` to the macOS Trash.
int32_t nb_trash(const uint8_t *path, size_t n);

// Returns 1 when macOS Reduce Motion is enabled.
int32_t nb_reduce(void);

// Returns the last-used recording kind: 1 Speak, 2 Listen, or 3 Call.
int32_t nb_kind_get(void);

// Saves the preferred recording kind (1 Speak, 2 Listen, 3 Call) and refreshes the menu bar.
int32_t nb_kind_set(uint32_t kind);

// Copies the name of the last-used word list into `buf`.
int64_t nb_pref_get(uint8_t *buf, size_t len);

// Saves the name of the active word list to user defaults.
int32_t nb_pref_set(const uint8_t *s, size_t n);

// Copies the last Inspiration source title used for `note` into `buf`.
int64_t nb_source_get(const uint8_t *note, size_t n, uint8_t *buf, size_t len);

// Remembers the Inspiration source title `s` for `note` in user defaults.
int32_t nb_source_set(const uint8_t *note, size_t n, const uint8_t *s, size_t m);
