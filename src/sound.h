#pragma once
#include <stddef.h>
#include <stdint.h>
// Recording and playing. Events go through nb_post in bridge.m.
int32_t nb_rec_start(uint32_t from, const uint8_t *path, size_t n); // 1 microphone, 2 the Mac's sound, 3 both
int32_t nb_rec_stop(void);          // the engine then finishes the last phrase and posts "X"
int32_t nb_rec_seconds(void);
int32_t nb_rec_ms(void);
int32_t nb_rec_heard(void);         // 1 once any sound has arrived
int32_t nb_play(const uint8_t *path, size_t n, float at); // plays from `at` seconds
int32_t nb_play_pause(void);        // pauses or goes on
int32_t nb_play_stop(void);
int32_t nb_play_at(void);           // seconds, -1 when nothing is loaded
int32_t nb_play_on(void);
// The corrector: a larger model that reads each finished phrase again. It posts "C <start ms> text",
// and "N" if it stops.
int32_t nb_fix_start(void);
int32_t nb_fix_on(void);
int32_t nb_fix_words(const uint8_t *terms, size_t n);
int32_t nb_fix(uint64_t from_ms, uint64_t to_ms);
int32_t nb_fix_stop(void);
// Who is speaking, for Listen and Call. It posts "D <from ms> <to ms> <who>", and "M" at the end.
int32_t nb_who_on(void);
