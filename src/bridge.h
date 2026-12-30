#pragma once
#include <stddef.h>
#include <stdint.h>
// Text is UTF-8. Functions return 0 or a count on success, and a negative number on failure.
int32_t nb_wake_fd(void);                              // readable when an event is waiting
int64_t nb_next_event(uint8_t *buf, size_t len);       // next event's name, -1 when none
int32_t nb_attach(void);                               // 1 once the text editor is in the window
int32_t nb_layout(float top);                          // the page fills the window below `top` points
int32_t nb_set_text(const uint8_t *s, size_t n, uint32_t editable);
int64_t nb_text_len(void);
int64_t nb_get_text(uint8_t *buf, size_t len);
int32_t nb_marks(const uint8_t *s, size_t n);          // highlight each word of a search
int32_t nb_focus(uint32_t page);                       // 1 the page, 0 the search box
int32_t nb_dark(void);                                 // 1 when the Mac is in dark mode
int32_t nb_theme(uint32_t dark);
int64_t nb_folder(uint8_t *buf, size_t len);           // where notes live
int32_t nb_trash(const uint8_t *path, size_t n);       // moves a file to the Trash
int64_t nb_now(void);                                  // seconds since 1970
int32_t nb_probe(uint32_t what, const uint8_t *s, size_t n); // scripted input for the self-test
