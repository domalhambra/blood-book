// The note text view: loading, reading, appending, styling, and search highlights.
// Leaves margin drawing to margin.m, highlights to highlights.m, and live voice edits to live.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Replaces the page's text and sets whether the user may edit it.
int32_t nb_set_text(const uint8_t *s, size_t n, uint32_t editable);

// Returns the UTF-8 byte length of the page's current text.
int64_t nb_text_len(void);

// Copies the page's current text as UTF-8 into `buf`, or returns -2 if it does not fit.
int64_t nb_get_text(uint8_t *buf, size_t len);

// Appends UTF-8 text at the end of the page as an undoable edit, keeping selection and scroll.
int32_t nb_page_append(const uint8_t *s, size_t n);

// Highlights each word of a search query on the page using temporary background attributes.
int32_t nb_marks(const uint8_t *s, size_t n);

// Replaces a note's audio Markdown link matching `path` with "(Audio deleted)".
int32_t nb_audio_gone(const uint8_t *path, size_t n);

// Sets the clear vertical room kept below the end of the page in points.
int32_t nb_under(float points);
