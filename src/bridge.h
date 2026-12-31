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
int64_t nb_stamp(uint32_t form, uint8_t *buf, size_t len);  // now: 0 for a file name, 1 for reading
int32_t nb_wait(uint32_t ms);                          // lets events arrive
// The note being written by voice keeps its own text, even while another note is on the page.
int32_t nb_live_begin(uint32_t at_cursor);             // takes the page as the live note
int32_t nb_live_show(void);                            // puts the live note back on the page
int32_t nb_live_end(void);
int64_t nb_live_len(void);
int64_t nb_live_get(uint8_t *buf, size_t len);
int32_t nb_live_add(const uint8_t *s, size_t n);       // adds text at the very end
int32_t nb_word_put(uint64_t after, uint64_t before, uint64_t id, const uint8_t *s, size_t n);
int32_t nb_word_mark(uint64_t after, uint64_t id, const uint8_t *s, size_t n); // text as given, already settled
int32_t nb_word_change(uint64_t id, const uint8_t *s, size_t n);
int32_t nb_word_drop(uint64_t id);
int64_t nb_word_text(uint64_t id, uint8_t *buf, size_t len);
int32_t nb_word_settle(uint64_t id, uint32_t keep);    // no longer gray; `keep` leaves its number on it
int32_t nb_live_style(void);
int32_t nb_turn(uint64_t id, const uint8_t *s, size_t n); // starts a new paragraph just before a word
// Highlights are `==words==` in the note. A quote's parts are name, time and words, split by bytes 31 and 30.
int32_t nb_sel(void);                                  // 0 nothing, 1 words are selected, 2 a highlight is
int32_t nb_light(uint32_t on);                         // highlights the selection, or clears the one there
int32_t nb_light_count(void);
int32_t nb_lights_show(void);
int32_t nb_word_light(uint64_t from, uint64_t to);
int64_t nb_parts(int32_t which);                       // a highlight by number, or -1 for the selection; gives the size
int64_t nb_parts_get(uint8_t *buf, size_t len);
int32_t nb_clip(const uint8_t *s, size_t n);
int32_t nb_away(void);                                 // 1 while another app is in front
int32_t nb_drag_box(void);
int64_t nb_source_get(const uint8_t *note, size_t n, uint8_t *buf, size_t len);
int32_t nb_source_set(const uint8_t *note, size_t n, const uint8_t *s, size_t m);
int32_t nb_send(const uint8_t *parts, size_t n, const uint8_t *title, size_t m, const uint8_t *note, size_t k); // notion.m
int64_t nb_pref_get(uint8_t *buf, size_t len);         // the word list used last
int32_t nb_pref_set(const uint8_t *s, size_t n);
int32_t nb_audio_gone(const uint8_t *path, size_t n);  // swaps a note's audio link for a plain line
#ifdef __OBJC__
#import <Foundation/Foundation.h>
void nb_post(NSString *name);                          // main thread only
#endif
