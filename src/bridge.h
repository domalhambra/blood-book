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
int64_t nb_stamp(uint32_t form, uint8_t *buf, size_t len);  // now: 0 for a file name, 1 for reading, 2 for day ("Dec 31")
int32_t nb_page_append(const uint8_t *s, size_t n);    // undoable append at end of page, keeps selection and scroll
int32_t nb_front(void);                                // brings BloodBook's main window to the front
void nb_probe_menu(const char *title);                 // self-test: presses a menu line, or lists them
int32_t nb_leave(void);                                // ends the app now, after everything is saved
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
int64_t nb_source_get(const uint8_t *note, size_t n, uint8_t *buf, size_t len);
int32_t nb_source_set(const uint8_t *note, size_t n, const uint8_t *s, size_t m);
int32_t nb_send(const uint8_t *parts, size_t n, const uint8_t *title, size_t m, const uint8_t *note, size_t k); // notion.m
int64_t nb_pref_get(uint8_t *buf, size_t len);         // the word list used last
int32_t nb_pref_set(const uint8_t *s, size_t n);
int32_t nb_audio_gone(const uint8_t *path, size_t n);  // swaps a note's audio link for a plain line
// The note's heading, drawn at the top of the page and scrolling with it. `hint` shows while the note is empty.
int32_t nb_head(const uint8_t *title, size_t n, const uint8_t *meta, size_t m, const uint8_t *hint, size_t h);
int32_t nb_sel_x(void);                                // where the selection's own bar goes, in window points from
int32_t nb_sel_y(void);                                // the top left: just under its last line. -1 when out of view
int32_t nb_under(float points);                        // room kept clear at the end of the page
// desk.m. Menus open with their corner at a window point and post an event for what was picked.
int32_t nb_menu_record(float x, float y, uint32_t kind, const uint8_t *lists, size_t n); // lists: names, one per line, `*` before the one in use
int32_t nb_menu_more(float x, float y, uint32_t audio); // audio: 1 when the note has a recording
int32_t nb_tray(uint32_t state);                       // menu bar icon: 0 idle, 1 recording, 2 recording with the box hidden
int64_t nb_heard(const uint8_t *path, size_t n, uint8_t *buf, size_t len); // "Heard today at 5:13 PM, 14 minutes"
int64_t nb_edited(int64_t at, uint8_t *buf, size_t len); // "Edited 3 days ago"
int32_t nb_sound_len(const uint8_t *path, size_t n);   // seconds in a recording, -1 when unknown
int32_t nb_reduce(void);                               // 1 when the Mac is set to reduce motion
int32_t nb_kind_get(void);                             // the kind of recording used last: 1 Speak, 2 Listen, 3 Call
int32_t nb_kind_set(uint32_t kind);
int32_t nb_rec_level(void);                            // sound.m: how loud it is now, 0 to 100
// Floating box position, dragging, screens, cursor, and remembered state.
// Lets a drag carry the capsule (0) or the box (1), `w` points wide, 0 when it is not there. A drag that starts between
// the two skip points is left alone. Posts torn when it leaves the window, carried while it moves, and dropped.
int32_t nb_grab(uint32_t box, float w, float skip_from, float skip_to);
int64_t nb_now_ms(void);
int32_t nb_page_open(void);
float nb_page_x(void);
float nb_page_y(void);
float nb_page_w(void);
float nb_page_h(void);
float nb_box_x(void);
float nb_box_y(void);
int32_t nb_box_win_id(void);
int32_t nb_on_screen(float x, float y, float w, float h);
float nb_default_box_x(float w);
float nb_default_box_y(void);
float nb_screen_top(float x, float y);
int32_t nb_box_pref_get(void);
float nb_box_pref_x(void);
float nb_box_pref_y(void);
int32_t nb_box_pref_set(uint32_t out, uint32_t pinned, uint32_t has_pos, float x, float y);
int32_t nb_cursor(uint32_t kind);
int32_t nb_menu_record_box(float x, float y, uint32_t kind, const uint8_t *lists, size_t n, uint32_t put_back);
#ifdef __OBJC__
#import <Foundation/Foundation.h>
void nb_post(NSString *name);                          // main thread only
#endif
