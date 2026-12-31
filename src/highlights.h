// Highlights (`==words==`), selection bar position, quote extraction, clipboard copy, and the highlights popover.
// Leaves text storage to page.m and Notion sending to notion.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Returns 0 when nothing is selected, 1 when words are selected, or 2 when on a highlight.
int32_t nb_sel(void);

// Returns the horizontal window coordinate for the selection bar, or -1 when out of view.
int32_t nb_sel_x(void);

// Returns the vertical window coordinate from the top left for the selection bar, or -1 when out of view.
int32_t nb_sel_y(void);

// Adds `==` highlight marks around the selection when `on` is 1, or removes the active highlight when 0.
int32_t nb_light(uint32_t on);

// Returns the number of highlights in the current note.
int32_t nb_light_count(void);

// Opens the popover listing all highlights in the current note.
int32_t nb_lights_show(void);

// Extracts speaker, time, and text parts for highlight `which` (or -1 for the selection) and returns the UTF-8 byte length.
int64_t nb_parts(int32_t which);

// Copies the parts prepared by the previous `nb_parts` call into `buf`, split by bytes 31 and 30.
int64_t nb_parts_get(uint8_t *buf, size_t len);

// Copies quote text to the clipboard, or prints `clipboard: ...` to stderr during self-tests.
int32_t nb_clip(const uint8_t *s, size_t n);

// Copies plain text to the clipboard, or prints `COPIED ...` to stderr during self-tests.
int32_t nb_copy_text(const uint8_t *s, size_t n);
