// Note recording (microphone, Mac audio, speaker diarization, corrector) and audio playback.
// Leaves shared audio conversion to recorder.m, subprocess control to speech.m, and dictation to dictate.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Starts recording from microphone (1), Mac audio (2), or both (3) to an AAC file at `path`.
int32_t nb_rec_start(uint32_t from, const uint8_t *path, size_t n);

// Stops capturing audio and closes the stream so the quick engine finishes its last phrase and posts "X".
int32_t nb_rec_stop(void);

// Returns the whole seconds recorded so far.
int32_t nb_rec_seconds(void);

// Returns the milliseconds recorded so far.
int32_t nb_rec_ms(void);

// Returns 1 once any non-silent audio has arrived during the current recording.
int32_t nb_rec_heard(void);

// Returns the current input loudness level from 0 to 100 while recording, or 0 when idle.
int32_t nb_rec_level(void);

// Plays the audio file at `path` starting at `at` seconds.
int32_t nb_play(const uint8_t *path, size_t n, float at);

// Toggles playback between paused and playing.
int32_t nb_play_pause(void);

// Stops playback and releases the current audio player.
int32_t nb_play_stop(void);

// Returns the current playback position in seconds, or -1 when nothing is loaded.
int32_t nb_play_at(void);

// Returns 1 while audio is actively playing.
int32_t nb_play_on(void);

// Starts the accurate corrector model for note recording; posts "C <ms> text" and "N" on exit.
int32_t nb_fix_start(void);

// Returns 1 when the note corrector process is running.
int32_t nb_fix_on(void);

// Sends the comma-separated word-list hint to the running note corrector.
int32_t nb_fix_words(const uint8_t *terms, size_t n);

// Sends the recorded audio stretch `[from_ms, to_ms)` to the note corrector.
int32_t nb_fix(uint64_t from_ms, uint64_t to_ms);

// Stops the note corrector process.
int32_t nb_fix_stop(void);

// Returns 1 when the speaker diarization helper is running.
int32_t nb_who_on(void);
