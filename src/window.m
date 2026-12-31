// Main window attachment, layout, focus, theme, activation, and keyboard shortcuts.
// Leaves text editing to page.m and floating-box dragging to floating.m.
#import <AppKit/AppKit.h>
#include <objc/runtime.h>
#import "desk.h"
#import "events.h"
#import "internal.h"
#import "window.h"

static const unsigned short NBKeyCodeDelete = 51;
static const double NBHoverDurationSeconds = 0.08;

static bool g_dark;
static float g_top_inset;

static NSWindow *window_with_title(NSString *title) {
    for (NSWindow *w in NSApp.windows) {
        if ([w.title isEqualToString:title]) return w;
    }
    return nil;
}

NSWindow *nb_main_window(void) { return window_with_title(NBWindowTitle); }
NSWindow *nb_box_window(void) { return window_with_title(NBBoxWindowTitle); }
bool nb_is_dark(void) { return g_dark; }

NSColor *nb_ink_color(void) {
    return g_dark ? [NSColor colorWithSRGBRed:0xf3 / 255.0 green:0xf3 / 255.0 blue:0xf4 / 255.0 alpha:1.0]
                  : [NSColor colorWithSRGBRed:0x1c / 255.0 green:0x1c / 255.0 blue:0x1e / 255.0 alpha:1.0];
}

NSColor *nb_mute_color(void) {
    return g_dark ? [NSColor colorWithSRGBRed:0xa6 / 255.0 green:0xa6 / 255.0 blue:0xac / 255.0 alpha:1.0]
                  : [NSColor colorWithSRGBRed:0x63 / 255.0 green:0x63 / 255.0 blue:0x68 / 255.0 alpha:1.0];
}

NSColor *nb_hover_color(void) {
    return g_dark ? [NSColor colorWithWhite:1.0 alpha:0.06] : [NSColor colorWithWhite:0.0 alpha:0.045];
}

NSColor *nb_mark_color(void) {
    return [NSColor colorWithSRGBRed:1.0 green:205.0 / 255.0 blue:40.0 / 255.0 alpha:g_dark ? 0.30 : 0.45];
}

NSColor *nb_swatch_color(void) {
    return [NSColor colorWithSRGBRed:0xf0 / 255.0 green:0xc0 / 255.0 blue:0x2c / 255.0 alpha:1.0];
}

double nb_hover_speed(void) {
    return nb_reduce() ? 0.0 : NBHoverDurationSeconds;
}

static NSEvent *handle_shortcut(NSEvent *e) {
    NSEventModifierFlags mods = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift
                                                   | NSEventModifierFlagOption | NSEventModifierFlagControl);
    NSString *key = e.charactersIgnoringModifiers.lowercaseString;
    if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagShift) && ([key isEqual:@"h"] || [key isEqual:@"c"])) {
        nb_post([key isEqual:@"h"] ? @"light" : @"take-copy -1");
        return nil;
    }
    if (mods != NSEventModifierFlagCommand) return e;
    NSString *event = [key isEqual:@"l"] ? @"find"
                    : [key isEqual:@"r"] ? @"rename"
                    : [key isEqual:@"j"] ? @"next"
                    : [key isEqual:@"k"] ? @"back"
                    : e.keyCode == NBKeyCodeDelete ? @"trash"
                    : nil;
    if (!event) return e;
    nb_post(event);
    return nil;
}

// Blood turns "quit the app" into "close each window". The floating box answers a close by hiding, so the app
// would go on with nothing on screen. These replace what Blood's app delegate does for Command-Q, for Quit in
// the Dock, and for a click on the Dock icon. macOS waits for no answer: the app saves, then ends itself.
static void take_over_quitting(NSWindow *page) {
    Class delegate = [NSApp.delegate class];
    Method quit = class_getInstanceMethod(delegate, NSSelectorFromString(@"cmdQuit:"));
    if (quit) method_setImplementation(quit, imp_implementationWithBlock(^(id app, id sender) { (void)app; (void)sender; nb_post(@"quit"); }));
    Method terminate = class_getInstanceMethod(delegate, @selector(applicationShouldTerminate:));
    if (terminate) method_setImplementation(terminate, imp_implementationWithBlock(^NSApplicationTerminateReply(id app, id sender) {
        (void)app; (void)sender;
        nb_post(@"quit");
        return NSTerminateCancel;
    }));
    Method reopen = class_getInstanceMethod(delegate, @selector(applicationShouldHandleReopen:hasVisibleWindows:));
    if (reopen) method_setImplementation(reopen, imp_implementationWithBlock(^BOOL(id app, id sender, BOOL visible) {
        (void)app; (void)sender; (void)visible;
        nb_front();
        return NO;
    }));
    // Blood shows a window again once its close has been answered, so the page's close never reaches it.
    Method close = class_getInstanceMethod([page.delegate class], @selector(windowShouldClose:));
    if (!close) return;
    BOOL (*was)(id, SEL, NSWindow *) = (void *)method_getImplementation(close);
    method_setImplementation(close, imp_implementationWithBlock(^BOOL(id owner, NSWindow *closing) {
        if (closing != nb_main_window()) return was(owner, @selector(windowShouldClose:), closing);
        nb_post(@"close-page");
        return NO;
    }));
}

int32_t nb_attach(void) {
    if (nb_page_view()) return 1;
    NSWindow *win = nb_main_window();
    if (!win || !win.contentView) return 0;
    nb_page_attach(win);
    nb_layout(g_top_inset);
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResizeNotification object:win queue:nil
                                                usingBlock:^(NSNotification *n) { (void)n; nb_layout(g_top_inset); }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidBecomeKeyNotification object:win queue:nil
                                                usingBlock:^(NSNotification *n) { (void)n; nb_post(@"front"); }];
    for (NSNotificationName name in @[ NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification ]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                                                    usingBlock:^(NSNotification *n) { (void)n; nb_post(@"moved"); }];
    }
    nb_watch_drags();
    take_over_quitting(win);
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        return handle_shortcut(e);
    }];
    return 1;
}

int32_t nb_layout(float top) {
    g_top_inset = top;
    NSTextView *page = nb_page_view();
    NSWindow *win = nb_main_window();
    if (!page || !win) return -1;
    NSRect bounds = win.contentView.bounds;
    CGFloat height = MAX(0, bounds.size.height - top);
    nb_scroll_view().frame = NSMakeRect(0, 0, bounds.size.width, height);
    page.minSize = NSMakeSize(0, height);
    if (page.frame.size.width != bounds.size.width || page.frame.size.height < height) {
        page.frame = NSMakeRect(0, 0, bounds.size.width, MAX(height, page.frame.size.height));
    }
    nb_page_layout_insets();
    return 0;
}

int32_t nb_focus(uint32_t toPage) {
    NSTextView *page = nb_page_view();
    NSWindow *win = nb_main_window();
    if (!page || !win) return -1;
    if (toPage) {
        [win makeFirstResponder:page];
        if (page.selectedRange.location <= nb_page_first_visible_pos(page.string)) {
            NSUInteger end = page.string.length;
            NSRange firstAudio = nb_page_first_audio_range();
            if (firstAudio.location != NSNotFound && NSMaxRange(firstAudio) == end) end = firstAudio.location;
            page.selectedRange = NSMakeRange(end, 0);
        }
        return 0;
    }
    for (NSView *v in win.contentView.subviews) {
        if ([v.className isEqualToString:@"UiMetalView"]) {
            [win makeFirstResponder:v];
            return 0;
        }
    }
    return -1;
}

int32_t nb_dark(void) {
    return [[NSUserDefaults.standardUserDefaults stringForKey:@"AppleInterfaceStyle"] isEqualToString:@"Dark"];
}

int32_t nb_theme(uint32_t dark) {
    g_dark = dark != 0;
    nb_page_refresh_theme(g_dark);
    return 0;
}

int32_t nb_front(void) {
    [NSApp activate];
    NSWindow *win = nb_main_window();
    if (!win) return -1;
    if (win.miniaturized) [win deminiaturize:nil];
    [win makeKeyAndOrderFront:nil];
    return 0;
}

int32_t nb_hide_page(void) {
    [nb_main_window() orderOut:nil];
    return 0;
}

int32_t nb_away(void) {
    return !NSApp.active;
}
