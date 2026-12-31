// Floating box geometry, screen bounds, cursor shapes, remembered box state, and capsule dragging.
// Leaves window attachment to window.m and menus to desk.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Registers the draggable width and excluded button range for the capsule (0) or floating box (1).
int32_t nb_grab(uint32_t box, float w, float skip_from, float skip_to);

// Returns 1 when the main window is visible and not miniaturized.
int32_t nb_page_open(void);

// Returns the main window's frame origin X in screen coordinates.
float nb_page_x(void);

// Returns the main window's frame origin Y in screen coordinates.
float nb_page_y(void);

// Returns the main window's frame width in points.
float nb_page_w(void);

// Returns the main window's frame height in points.
float nb_page_h(void);

// Returns the floating box window's frame origin X in screen coordinates.
float nb_box_x(void);

// Returns the floating box window's frame origin Y in screen coordinates.
float nb_box_y(void);

// Returns the floating box window's Cocoa window number, or 0 when absent.
int32_t nb_box_win_id(void);

// Returns 1 if the given screen rectangle intersects any display's visible frame.
int32_t nb_on_screen(float x, float y, float w, float h);

// Returns the default horizontal screen coordinate for a floating box of width `w`.
float nb_default_box_x(float w);

// Returns the default vertical screen coordinate for the floating box.
float nb_default_box_y(void);

// Returns the top edge of the visible frame for the display containing `(x, y)`.
float nb_screen_top(float x, float y);

// Returns remembered floating-box flags: bit 0 out, bit 1 words pinned, bit 2 has position.
int32_t nb_box_pref_get(void);

// Returns the remembered floating-box X coordinate.
float nb_box_pref_x(void);

// Returns the remembered floating-box Y coordinate.
float nb_box_pref_y(void);

// Saves the floating-box flags and optional position to user defaults.
int32_t nb_box_pref_set(uint32_t out, uint32_t pinned, uint32_t has_pos, float x, float y);

// Sets the active cursor: 1 open hand, 2 closed hand, anything else arrow.
int32_t nb_cursor(uint32_t kind);
