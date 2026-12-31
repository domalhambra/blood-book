// Event queue, wake pipe, clocks, and process exit for the Blood event loop.
// Leaves all window, text, and audio behavior to the other bridge modules.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Returns a non-blocking file descriptor that becomes readable when an event is queued.
int32_t nb_wake_fd(void);

// Pops the next queued event name as UTF-8, or returns -1 when the queue is empty.
int64_t nb_next_event(uint8_t *buf, size_t len);

// Returns the current wall-clock time in seconds since 1970.
int64_t nb_now(void);

// Returns monotonic system uptime in milliseconds.
int64_t nb_now_ms(void);

// Runs the main run loop for `ms` milliseconds so pending AppKit events can arrive.
int32_t nb_wait(uint32_t ms);

// Ends the process immediately after flushing stderr, without waiting on reader threads.
int32_t nb_leave(void);

#ifdef __OBJC__
#import <Foundation/Foundation.h>

// Enqueues an event name and wakes the Blood event loop. Must be called on the main thread.
void nb_post(NSString *name);

// Dispatches `nb_post` to the main thread so background threads can safely emit events.
void nb_post_async(NSString *name);
#endif
