// The Mac around the window: menus, the menu bar icon, and plain facts about files and settings.
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <math.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#import "bridge.h"
#import "dictate.h"

static NSString *str(const uint8_t *s, size_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @""; }
static int64_t give(NSString *t, uint8_t *buf, size_t len) {
    NSData *d = [t dataUsingEncoding:NSUTF8StringEncoding];
    if (d.length > len) return -2;
    memcpy(buf, d.bytes, d.length);
    return (int64_t)d.length;
}

static NSWindow *notebook_window(void) {
    for (NSWindow *w in NSApp.windows) if ([w.title isEqualToString:@"Notebook"]) return w;
    return nil;
}

static int32_t g_test_kind = 2;
static NSStatusItem *g_tray;
static uint32_t g_tray_state = UINT32_MAX;
static int32_t g_tray_kind = -1;
static NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *g_len_cache;

@interface DeskTarget : NSObject <NSMenuDelegate>
@end
@implementation DeskTarget
- (void)post:(NSMenuItem *)item {
    if ([item.representedObject isKindOfClass:NSString.class]) nb_post(item.representedObject);
}
- (void)openNotebook:(id)sender {
    (void)sender;
    [NSApp activate];
    NSWindow *w = notebook_window();
    if (!w) return;
    if (w.miniaturized) [w deminiaturize:nil];
    [w makeKeyAndOrderFront:nil];
}
- (void)dictKey:(NSMenuItem *)item {
    uint32_t k = (uint32_t)item.tag;
    nb_dict_pref_set(0, k);
    nb_key(k);
}
- (void)dictToggle:(NSMenuItem *)item {
    uint32_t what = (uint32_t)item.tag;
    nb_dict_pref_set(what, nb_dict_pref(what) ? 0 : 1);
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (![menu.title isEqualToString:@"Dictation"]) return;
    [menu removeAllItems];
    int32_t key = nb_dict_pref(0);
    struct { uint32_t k; NSString *title; } keys[3] = {
        { 1, @"Hold \u2325 Space" },
        { 2, @"Hold \u2303\u2325 Space" },
        { 0, @"Off" },
    };
    for (int i = 0; i < 3; i++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:keys[i].title action:@selector(dictKey:) keyEquivalent:@""];
        it.target = self;
        it.tag = (NSInteger)keys[i].k;
        it.state = (key == (int32_t)keys[i].k) ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:it];
    }
    if (key == 1 && nb_key_shared() == 1) {
        NSMenuItem *warn = [[NSMenuItem alloc] initWithTitle:@"Handy is open and uses \u2325 Space too" action:nil keyEquivalent:@""];
        warn.enabled = NO;
        [menu addItem:warn];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *tidy = [[NSMenuItem alloc] initWithTitle:@"Tidy up what I say" action:@selector(dictToggle:) keyEquivalent:@""];
    tidy.target = self;
    tidy.tag = 1;
    tidy.state = nb_dict_pref(1) ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:tidy];

    NSMenuItem *copy = [[NSMenuItem alloc] initWithTitle:@"Keep a copy in today\u2019s note" action:@selector(dictToggle:) keyEquivalent:@""];
    copy.target = self;
    copy.tag = 2;
    copy.state = nb_dict_pref(2) ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:copy];
}
@end

static DeskTarget *target(void) {
    static DeskTarget *t;
    if (!t) t = [DeskTarget new];
    return t;
}

static NSMenuItem *menu_item(NSString *title, NSString *event, NSString *key, NSEventModifierFlags mods) {
    NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:title action:@selector(post:) keyEquivalent:key ?: @""];
    it.keyEquivalentModifierMask = mods;
    it.target = target();
    it.representedObject = event;
    return it;
}

static void pop_menu(NSMenu *m, NSWindow *w, NSPoint pt, BOOL upward) {
    NSView *v = w.contentView;
    [m update];
    NSSize sz = m.size;
    if (upward) pt = NSMakePoint(pt.x - sz.width / 2.0, pt.y + sz.height);
    NSScreen *scr = w.screen ?: NSScreen.mainScreen;
    if (scr) {
        NSRect vis = scr.visibleFrame;
        NSPoint sp = [w convertPointToScreen:[v convertPoint:pt toView:nil]];
        CGFloat pad = 8.0;
        sp.x = MIN(MAX(sp.x, NSMinX(vis) + pad), MAX(NSMinX(vis) + pad, NSMaxX(vis) - sz.width - pad));
        sp.y = MIN(MAX(sp.y, NSMinY(vis) + sz.height + pad), NSMaxY(vis) - pad);
        pt = [v convertPoint:[w convertPointFromScreen:sp] fromView:nil];
    }
    [m popUpMenuPositioningItem:nil atLocation:pt inView:v];
}

NSMenu *nb_build_menu_record(uint32_t kind, const uint8_t *lists, size_t n) {
    NSMenu *m = [[NSMenu alloc] initWithTitle:@"What to record"];
    struct { uint32_t k; NSString *title; NSString *sub; NSString *sym; } kinds[3] = {
        { 2, @"Listen", @"What this Mac is playing", @"speaker.wave.2" },
        { 1, @"Speak", @"Your voice, typed as you talk", @"mic" },
        { 3, @"Call", @"You and the people you hear", @"phone" },
    };
    for (int i = 0; i < 3; i++) {
        NSMenuItem *it = menu_item(kinds[i].title, [NSString stringWithFormat:@"kind %u", kinds[i].k], nil, 0);
        it.subtitle = kinds[i].sub;
        it.image = [NSImage imageWithSystemSymbolName:kinds[i].sym accessibilityDescription:nil];
        it.state = (kind == kinds[i].k) ? NSControlStateValueOn : NSControlStateValueOff;
        [m addItem:it];
    }
    [m addItem:[NSMenuItem separatorItem]];
    [m addItem:[NSMenuItem sectionHeaderWithTitle:@"Words to listen for"]];

    NSMenuItem *none = menu_item(@"None", @"words", nil, 0);
    [m addItem:none];

    BOOL has_list = NO;
    NSString *raw = str(lists, n);
    for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        BOOL active = [line hasPrefix:@"*"];
        NSString *name = active ? [line substringFromIndex:1] : line;
        if (!name.length) continue;
        NSMenuItem *it = menu_item(name, [NSString stringWithFormat:@"words %@", name], nil, 0);
        if (active) { it.state = NSControlStateValueOn; has_list = YES; }
        [m addItem:it];
    }
    none.state = has_list ? NSControlStateValueOff : NSControlStateValueOn;

    if (has_list) {
        [m addItem:[NSMenuItem separatorItem]];
        [m addItem:menu_item(@"Edit this word list", @"open-list", nil, 0)];
    }
    return m;
}

int32_t nb_menu_record(float x, float y, uint32_t kind, const uint8_t *lists, size_t n) {
    NSWindow *w = notebook_window();
    if (!w || !w.contentView) return -1;
    NSMenu *m = nb_build_menu_record(kind, lists, n);
    NSPoint pt = NSMakePoint(x, w.contentView.bounds.size.height - y);
    pop_menu(m, w, pt, YES);
    return 0;
}

int32_t nb_menu_record_box(float x, float y, uint32_t kind, const uint8_t *lists, size_t n, uint32_t put_back) {
    NSWindow *w = nil;
    for (NSWindow *cand in NSApp.windows) if ([cand.title isEqualToString:@"Notebook box"]) { w = cand; break; }
    if (!w || !w.contentView) return -1;
    NSMenu *m = nb_build_menu_record(kind, lists, n);
    if (put_back) {
        [m addItem:[NSMenuItem separatorItem]];
        [m addItem:menu_item(@"Put back", @"put-back", nil, 0)];
    }
    NSPoint pt = NSMakePoint(x, w.contentView.bounds.size.height - y);
    pop_menu(m, w, pt, YES);
    return 0;
}

NSMenu *nb_build_menu_more(uint32_t audio) {
    NSMenu *m = [[NSMenu alloc] initWithTitle:@""];
    [m addItem:menu_item(@"Rename", @"rename", @"r", NSEventModifierFlagCommand)];
    if (audio == 1) [m addItem:menu_item(@"Delete audio, keep the text", @"drop-audio", nil, 0)];
    [m addItem:[NSMenuItem separatorItem]];
    [m addItem:menu_item(@"Move to Trash", @"trash", @"\x08", NSEventModifierFlagCommand)];
    return m;
}

int32_t nb_menu_more(float x, float y, uint32_t audio) {
    NSMenu *m = nb_build_menu_more(audio);
    NSWindow *w = notebook_window();
    if (x == 0 && y == 0) {
        NSPoint sp = NSEvent.mouseLocation;
        if (w && w.contentView) {
            NSPoint pt = [w.contentView convertPoint:[w convertPointFromScreen:sp] fromView:nil];
            [m popUpMenuPositioningItem:nil atLocation:pt inView:w.contentView];
        } else {
            [m popUpMenuPositioningItem:nil atLocation:sp inView:nil];
        }
        return 0;
    }
    if (!w || !w.contentView) return -1;
    NSPoint pt = NSMakePoint(x, w.contentView.bounds.size.height - y);
    pop_menu(m, w, pt, NO);
    return 0;
}

static NSMenuItem *dictation_submenu_item(void) {
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"Dictation"];
    sub.autoenablesItems = NO;
    sub.delegate = target();
    [target() menuNeedsUpdate:sub];
    NSMenuItem *root = [[NSMenuItem alloc] initWithTitle:@"Dictation" action:nil keyEquivalent:@""];
    root.submenu = sub;
    return root;
}

NSMenu *nb_build_menu_tray(uint32_t state) {
    NSMenu *m = [[NSMenu alloc] initWithTitle:@"Notebook"];
    NSMenuItem *open = [[NSMenuItem alloc] initWithTitle:@"Open Notebook" action:@selector(openNotebook:) keyEquivalent:@""];
    open.target = target();
    if (state == 0) {
        int32_t k = nb_kind_get();
        NSString *go = k == 1 ? @"Start speaking" : k == 3 ? @"Record a call" : @"Start listening";
        [m addItem:menu_item(go, @"tray-toggle", nil, 0)];
        [m addItem:open];
        [m addItem:[NSMenuItem separatorItem]];
        [m addItem:dictation_submenu_item()];
        [m addItem:[NSMenuItem separatorItem]];
        [m addItem:menu_item(@"Quit Notebook", @"quit", nil, 0)];
    } else {
        [m addItem:menu_item(@"Stop", @"tray-toggle", nil, 0)];
        [m addItem:menu_item(@"Highlight the last few seconds", @"tray-catch", nil, 0)];
        [m addItem:[NSMenuItem separatorItem]];
        [m addItem:open];
        [m addItem:menu_item(state == 2 ? @"Show the floating box" : @"Hide the floating box", @"tray-box", nil, 0)];
        [m addItem:[NSMenuItem separatorItem]];
        [m addItem:dictation_submenu_item()];
        [m addItem:[NSMenuItem separatorItem]];
        [m addItem:menu_item(@"Quit Notebook", @"quit", nil, 0)];
    }
    return m;
}

static NSImage *tray_icon(BOOL recording) {
    if (!recording) {
        NSImage *img = [NSImage imageWithSystemSymbolName:@"waveform" accessibilityDescription:@"Notebook"];
        img.template = YES;
        return img;
    }
    NSImage *img = [NSImage imageWithSize:NSMakeSize(28, 18) flipped:NO drawingHandler:^BOOL(NSRect dst) {
        (void)dst;
        NSImage *sym = [NSImage imageWithSystemSymbolName:@"waveform" accessibilityDescription:nil];
        NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithHierarchicalColor:NSColor.labelColor];
        sym = [sym imageWithSymbolConfiguration:cfg] ?: sym;
        NSSize ss = sym.size;
        [sym drawInRect:NSMakeRect(1, (18.0 - ss.height) / 2.0, ss.width, ss.height)];
        [[NSColor colorWithSRGBRed:1.0 green:0.42 blue:0.38 alpha:1.0] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(20, 5.5, 7, 7)] fill];
        return YES;
    }];
    img.template = NO;
    img.accessibilityDescription = @"Notebook";
    return img;
}

int32_t nb_tray(uint32_t state) {
    if (!g_tray) {
        g_tray = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        g_tray.button.toolTip = @"Notebook";
        g_tray.button.accessibilityLabel = @"Notebook";
    }
    int32_t k = nb_kind_get();
    if (state != g_tray_state || (state == 0 && k != g_tray_kind)) {
        g_tray_state = state;
        g_tray_kind = k;
        g_tray.button.image = tray_icon(state != 0);
        g_tray.menu = nb_build_menu_tray(state);
    }
    return 0;
}

static NSDateFormatter *posix_fmt(NSString *format) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = format;
    return f;
}

static int32_t adts_seconds(const uint8_t *p, size_t len) {
    static const int rates[16] = {
        96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
        16000, 12000, 11025, 8000, 7350, 0, 0, 0
    };
    if (len < 7 || p[0] != 0xFF || (p[1] & 0xF6) != 0xF0) return -1;
    size_t off = 0;
    double secs = 0.0;
    uint64_t frames = 0;
    while (off + 7 <= len) {
        if (p[off] != 0xFF || (p[off + 1] & 0xF6) != 0xF0) break;
        int sr = rates[(p[off + 2] >> 2) & 0x0F];
        if (sr == 0) break;
        size_t flen = ((size_t)(p[off + 3] & 0x03) << 11) | ((size_t)p[off + 4] << 3) | ((size_t)(p[off + 5] >> 5) & 0x07);
        size_t hdr = (p[off + 1] & 0x01) ? 7 : 9;
        if (flen < hdr || off + flen > len) break;
        int blocks = (p[off + 6] & 0x03) + 1;
        secs += (double)(blocks * 1024) / (double)sr;
        frames++;
        off += flen;
    }
    return frames > 0 ? (int32_t)llround(secs) : -1;
}

int32_t nb_sound_len(const uint8_t *path, size_t n) {
    NSString *p = str(path, n);
    if (!p.length) return -1;
    struct stat st;
    if (stat(p.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) return -1;
    if (!g_len_cache) g_len_cache = [NSMutableDictionary new];
    NSArray<NSNumber *> *hit = g_len_cache[p];
    if (hit && hit[0].longLongValue == st.st_size && hit[1].longLongValue == st.st_mtimespec.tv_sec && hit[2].longLongValue == st.st_mtimespec.tv_nsec) {
        return hit[3].intValue;
    }
    int32_t secs = -1;
    int fd = open(p.fileSystemRepresentation, O_RDONLY);
    if (fd >= 0) {
        size_t sz = (size_t)st.st_size;
        void *map = mmap(NULL, sz, PROT_READ, MAP_PRIVATE, fd, 0);
        if (map != MAP_FAILED) {
            secs = adts_seconds((const uint8_t *)map, sz);
            munmap(map, sz);
        }
        close(fd);
    }
    if (secs < 0) {
        AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:p] error:nil];
        if (f && f.fileFormat.sampleRate > 0) secs = (int32_t)llround((double)f.length / f.fileFormat.sampleRate);
    }
    g_len_cache[p] = @[ @(st.st_size), @(st.st_mtimespec.tv_sec), @(st.st_mtimespec.tv_nsec), @(secs) ];
    return secs;
}

NSString *nb_format_heard(NSString *path, int32_t secs, NSDate *now) {
    NSString *base = path.lastPathComponent;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^(\\d{4})-(\\d{2})-(\\d{2})-(\\d{2})(\\d{2})(\\d{2})(?:-([A-Za-z]+))?" options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:base options:0 range:NSMakeRange(0, base.length)];
    NSCalendar *cal = NSCalendar.currentCalendar;
    NSDate *d = nil;
    NSString *kind = @"";
    if (m) {
        NSDateComponents *c = [NSDateComponents new];
        c.year = [base substringWithRange:[m rangeAtIndex:1]].integerValue;
        c.month = [base substringWithRange:[m rangeAtIndex:2]].integerValue;
        c.day = [base substringWithRange:[m rangeAtIndex:3]].integerValue;
        c.hour = [base substringWithRange:[m rangeAtIndex:4]].integerValue;
        c.minute = [base substringWithRange:[m rangeAtIndex:5]].integerValue;
        c.second = [base substringWithRange:[m rangeAtIndex:6]].integerValue;
        d = [cal dateFromComponents:c];
        if ([m rangeAtIndex:7].location != NSNotFound) kind = [base substringWithRange:[m rangeAtIndex:7]].lowercaseString;
    } else {
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
        d = attrs[NSFileModificationDate];
    }
    if (!d) return @"";

    NSString *verb = [kind isEqualToString:@"listen"] ? @"Heard"
                   : [kind isEqualToString:@"speak"]  ? @"Spoken"
                   : [kind isEqualToString:@"call"]   ? @"Call"
                   : @"Recorded";

    NSDate *d0 = [cal startOfDayForDate:d];
    NSDate *n0 = [cal startOfDayForDate:now];
    NSInteger days = [cal components:NSCalendarUnitDay fromDate:d0 toDate:n0 options:0].day;
    NSString *dayStr;
    if (days == 0) dayStr = @"today";
    else if (days == 1) dayStr = @"yesterday";
    else if (days >= 2 && days <= 6) dayStr = [NSString stringWithFormat:@"on %@", [posix_fmt(@"EEEE") stringFromDate:d]];
    else {
        BOOL sameYear = [cal component:NSCalendarUnitYear fromDate:d] == [cal component:NSCalendarUnitYear fromDate:now];
        dayStr = [NSString stringWithFormat:@"on %@", [posix_fmt(sameYear ? @"MMM d" : @"MMM d, yyyy") stringFromDate:d]];
    }

    NSString *timeStr = [posix_fmt(@"h:mm a") stringFromDate:d];
    NSString *durStr = @"";
    if (secs >= 0 && secs < 60) {
        durStr = secs == 1 ? @", 1 second" : [NSString stringWithFormat:@", %d seconds", secs];
    } else if (secs >= 60) {
        int mins = (secs + 30) / 60;
        durStr = mins == 1 ? @", 1 minute" : [NSString stringWithFormat:@", %d minutes", mins];
    }
    return [NSString stringWithFormat:@"%@ %@ at %@%@", verb, dayStr, timeStr, durStr];
}

int64_t nb_heard(const uint8_t *path, size_t n, uint8_t *buf, size_t len) {
    NSString *p = str(path, n);
    int32_t secs = nb_sound_len(path, n);
    return give(nb_format_heard(p, secs, NSDate.date), buf, len);
}

NSString *nb_format_edited(int64_t at, NSDate *now) {
    if (at <= 0) return @"";
    NSDate *d = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)at];
    int64_t diff = (int64_t)now.timeIntervalSince1970 - at;
    if (diff >= 0 && diff < 60) return @"Edited just now";
    if (diff >= 60 && diff < 3600) {
        int mins = (int)(diff / 60);
        return mins == 1 ? @"Edited 1 minute ago" : [NSString stringWithFormat:@"Edited %d minutes ago", mins];
    }
    NSCalendar *cal = NSCalendar.currentCalendar;
    if (diff >= 3600 && diff < 86400 && [cal isDate:d inSameDayAsDate:now]) {
        int hrs = (int)(diff / 3600);
        return hrs == 1 ? @"Edited 1 hour ago" : [NSString stringWithFormat:@"Edited %d hours ago", hrs];
    }
    NSInteger days = [cal components:NSCalendarUnitDay fromDate:[cal startOfDayForDate:d] toDate:[cal startOfDayForDate:now] options:0].day;
    if (days == 1) return @"Edited yesterday";
    BOOL sameYear = [cal component:NSCalendarUnitYear fromDate:d] == [cal component:NSCalendarUnitYear fromDate:now];
    return [NSString stringWithFormat:@"Edited on %@", [posix_fmt(sameYear ? @"MMM d" : @"MMM d, yyyy") stringFromDate:d]];
}

int64_t nb_edited(int64_t at, uint8_t *buf, size_t len) {
    return give(nb_format_edited(at, NSDate.date), buf, len);
}

int32_t nb_reduce(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

int32_t nb_kind_get(void) {
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) return g_test_kind;
    NSInteger v = [NSUserDefaults.standardUserDefaults integerForKey:@"kind"];
    return (v == 1 || v == 2 || v == 3) ? (int32_t)v : 2;
}

int32_t nb_kind_set(uint32_t kind) {
    int32_t k = (kind == 1 || kind == 2 || kind == 3) ? (int32_t)kind : 2;
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) g_test_kind = k;
    else [NSUserDefaults.standardUserDefaults setInteger:k forKey:@"kind"];
    if (g_tray && g_tray_state == 0 && k != g_tray_kind) {
        g_tray_kind = k;
        g_tray.menu = nb_build_menu_tray(0);
    }
    return 0;
}

void nb_probe_menu(const char *title) {
    NSString *want = @(title);
    for (NSMenu *m in @[nb_build_menu_more(1), g_tray.menu ?: [NSMenu new]]) {
        [m update];
        if (!want.length) fprintf(stderr, "MENU %s\n", [[m.itemArray valueForKey:@"title"] componentsJoinedByString:@" | "].UTF8String);
        else for (NSMenuItem *i in m.itemArray) if ([i.title hasPrefix:want]) { [m performActionForItemAtIndex:[m indexOfItem:i]]; return; }
    }
    if (!want.length) fprintf(stderr, "MENU BAR icon=%d wide=%.0f\n", g_tray.button.image != nil, g_tray.button.frame.size.width);
}
