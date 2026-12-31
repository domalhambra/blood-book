// The note heading, margin speaker names and times, and the speaker-renaming popover.
// Leaves text storage and styling to page.m and highlight popovers to highlights.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Updates the heading drawn at the top of the page and the empty-note hint.
int32_t nb_head(const uint8_t *title, size_t n, const uint8_t *meta, size_t m, const uint8_t *hint, size_t h);
