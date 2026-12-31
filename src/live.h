// The live note being written by voice while recording, kept separate even when viewing another note.
// Leaves regular note editing to page.m and audio recording to sound.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Claims the current page text storage as the live note, inserting at the cursor when `at_cursor` is 1.
int32_t nb_live_begin(uint32_t at_cursor);

// Restores the live note's text storage onto the page and scrolls to the insertion point.
int32_t nb_live_show(void);

// Releases the live note reference when recording finishes.
int32_t nb_live_end(void);

// Returns the UTF-8 byte length of the live note, or -1 if no live note is active.
int64_t nb_live_len(void);

// Copies the live note's text as UTF-8 into `buf`, or returns -1 if inactive.
int64_t nb_live_get(uint8_t *buf, size_t len);

// Appends text to the very end of the live note and restyles it.
int32_t nb_live_add(const uint8_t *s, size_t n);

// Reapplies Markdown and margin styling to the live note.
int32_t nb_live_style(void);

// Inserts a tentative (gray) word with `id` after `after` or before `before`.
int32_t nb_word_put(uint64_t after, uint64_t before, uint64_t id, const uint8_t *s, size_t n);

// Inserts already-settled text (such as a timestamp or speaker label) after `after`.
int32_t nb_word_mark(uint64_t after, uint64_t id, const uint8_t *s, size_t n);

// Replaces the text of a live word identified by `id`.
int32_t nb_word_change(uint64_t id, const uint8_t *s, size_t n);

// Removes a live word identified by `id`, preserving a leading space when needed.
int32_t nb_word_drop(uint64_t id);

// Copies the trimmed text of a live word into `buf`, or returns -1 if not found.
int64_t nb_word_text(uint64_t id, uint8_t *buf, size_t len);

// Marks a live word as settled (no longer gray); clears its ID attribute unless `keep` is 1.
int32_t nb_word_settle(uint64_t id, uint32_t keep);

// Highlights the live note from word `from` through word `to` without moving the cursor.
int32_t nb_word_light(uint64_t from, uint64_t to);

// Starts a new paragraph with prefix `s` immediately before live word `id`.
int32_t nb_turn(uint64_t id, const uint8_t *s, size_t n);
