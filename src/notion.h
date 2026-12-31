// Sending a highlight quote to the Inspiration database in Notion.
// Leaves quote extraction to highlights.m and all local note storage to Blood.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Sends a quote's packed parts (`name\x1ftime\x1ftext\x1e...`) to Notion under `title` from `note`.
int32_t nb_send(const uint8_t *parts, size_t n, const uint8_t *title, size_t m, const uint8_t *note, size_t k);
