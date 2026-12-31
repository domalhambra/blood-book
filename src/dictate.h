#pragma once
#include <stddef.h>
#include <stdint.h>
// Dictating into any app. It has its own recorder and models, so it works while a note is recording.
// Events go through nb_post in bridge.m.

// The key to hold: 0 none, 1 Option-Space, 2 Control-Option-Space. Posts "key down", "key up", and "key esc"
// when Esc is pressed while a dictation is on.
int32_t nb_key(uint32_t which);
int32_t nb_key_shared(void);        // 1 when Handy is open and uses Option-Space too

// Posts "dP <from ms> <to ms> text" and "dF ..." from the quick model, "dC <from ms> text" from the accurate one,
// "dX" when the quick model has said everything, "dN" if the accurate one stops, and "dE message".
int32_t nb_dict_start(void);        // -1 busy, -2 no speech engine
int32_t nb_dict_stop(void);         // the last words follow
int32_t nb_dict_cancel(void);       // nothing follows
int32_t nb_dict_ms(void);           // sound taken so far
int32_t nb_dict_level(void);        // 0 to 100
int32_t nb_dict_words(const uint8_t *terms, size_t n); // for the accurate model
int32_t nb_dict_fix(uint64_t from_ms, uint64_t to_ms); // asks the accurate model to read this stretch

// Where the cursor is: 2 BloodBook's own page, 1 a place to type, 0 can't tell, -1 nowhere to type, -2 not allowed yet.
// Fills in the app's name, ended by a zero.
int32_t nb_target(uint8_t *name, size_t cap);
int32_t nb_target_joins(void);      // 1 when a space is needed before the words
// Puts words at the cursor, and what was on the clipboard back after it. Posts "dT 1", or "dT 0" if it could not.
int32_t nb_type(const uint8_t *text, size_t n);
int32_t nb_untype(void);            // takes them out again. -1 if that app is no longer in front
int32_t nb_allow_typing(void);      // has macOS ask for permission

int32_t nb_dict_pref(uint32_t what);               // 0 the key, 1 tidy up, 2 keep a copy
int32_t nb_dict_pref_set(uint32_t what, uint32_t to);
