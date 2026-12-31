// Main window attachment, layout, focus, theme, activation, and keyboard shortcuts.
// Leaves text editing to page.m and floating-box dragging to floating.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Attaches the text editor and window observers to BloodBook's main window; returns 1 once ready.
int32_t nb_attach(void);

// Positions the page scroll view to fill the main window below `top` points.
int32_t nb_layout(float top);

// Moves keyboard focus to the page when `page` is 1, or back to the search box when 0.
int32_t nb_focus(uint32_t page);

// Returns 1 when macOS is currently set to Dark appearance.
int32_t nb_dark(void);

// Switches the page and margin views between light (0) and dark (1) appearance.
int32_t nb_theme(uint32_t dark);

// Activates BloodBook and brings its main window to the front.
int32_t nb_front(void);

// Returns 1 while another application is in front of BloodBook.
int32_t nb_away(void);
// Puts the page window away. The app goes on, and the Dock or the menu bar brings the window back.
int32_t nb_hide_page(void);
