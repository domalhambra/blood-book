// Event queue, wake pipe, clocks, and immediate exit for the Blood event loop.
// Leaves window, text, and audio handling to the other bridge modules.
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <unistd.h>
#import "events.h"
#import "internal.h"

static int g_wake_pipe[2] = { -1, -1 };
static NSMutableArray<NSString *> *g_events;

void nb_post(NSString *name) {
    if (!g_events) g_events = [NSMutableArray new];
    [g_events addObject:name];
    if (g_wake_pipe[1] >= 0) (void)!write(g_wake_pipe[1], "x", 1);
}

void nb_post_async(NSString *name) {
    dispatch_async(dispatch_get_main_queue(), ^{ nb_post(name); });
}

int32_t nb_wake_fd(void) {
    if (g_wake_pipe[0] < 0) {
        if (!g_events) g_events = [NSMutableArray new];
        if (pipe(g_wake_pipe)) return -1;
        fcntl(g_wake_pipe[0], F_SETFL, O_NONBLOCK);
        fcntl(g_wake_pipe[1], F_SETFL, O_NONBLOCK);
    }
    return g_wake_pipe[0];
}

int64_t nb_next_event(uint8_t *buf, size_t len) {
    char drain[256];
    if (g_wake_pipe[0] >= 0) {
        while (read(g_wake_pipe[0], drain, sizeof drain) > 0) {}
    }
    NSString *event = g_events.firstObject;
    if (!event) return -1;
    [g_events removeObjectAtIndex:0];
    return nb_give(event, buf, len);
}

int64_t nb_now(void) {
    return (int64_t)NSDate.date.timeIntervalSince1970;
}

int64_t nb_now_ms(void) {
    return (int64_t)(NSProcessInfo.processInfo.systemUptime * 1000.0);
}

int32_t nb_wait(uint32_t ms) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:ms / 1000.0]];
    return 0;
}

// A normal exit waits for detached threads reading from speech subprocesses, which can hang.
int32_t nb_leave(void) {
    fflush(stderr);
    _exit(0);
}
