// The Mac around the window: menus, the menu bar icon, and plain facts about files and settings.
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import "bridge.h"

static NSString *str(const uint8_t *s, size_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @""; }
static int64_t give(NSString *t, uint8_t *buf, size_t len) {
    NSData *d = [t dataUsingEncoding:NSUTF8StringEncoding];
    if (d.length > len) return -2;
    memcpy(buf, d.bytes, d.length);
    return (int64_t)d.length;
}

int32_t nb_menu_record(float x, float y, uint32_t kind, const uint8_t *lists, size_t n) { (void)x; (void)y; (void)kind; (void)lists; (void)n; (void)str; return 0; }
int32_t nb_menu_more(float x, float y, uint32_t audio) { (void)x; (void)y; (void)audio; return 0; }
int32_t nb_tray(uint32_t state) { (void)state; return 0; }
int64_t nb_heard(const uint8_t *path, size_t n, uint8_t *buf, size_t len) { (void)path; (void)n; return give(@"", buf, len); }
int64_t nb_edited(int64_t at, uint8_t *buf, size_t len) { (void)at; return give(@"", buf, len); }
int32_t nb_sound_len(const uint8_t *path, size_t n) { (void)path; (void)n; return -1; }
int32_t nb_reduce(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }
int32_t nb_kind_get(void) { return 2; }
int32_t nb_kind_set(uint32_t kind) { (void)kind; return 0; }
