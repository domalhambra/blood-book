// Floating box geometry, screen bounds, cursor shapes, remembered box state, and capsule dragging.
// Leaves window attachment to window.m and menus to desk.m.
#import <AppKit/AppKit.h>
#include <math.h>
#include <objc/runtime.h>
#import "events.h"
#import "floating.h"
#import "internal.h"

static const CGFloat NBBoxCornerRadius = 24.0;
static const CGFloat NBCapsuleBottomMargin = 20.0;
static const CGFloat NBCapsuleHeight = 48.0;
static const CGFloat NBDragThresholdPx = 6.0;
static const CGFloat NBGripEdgeInset = 8.0;
static const CGFloat NBOffscreenCancelCoord = -9999.0;
static const CGFloat NBDefaultBoxFallbackX = 100.0;
static const CGFloat NBDefaultBoxFallbackY = 60.0;
static const CGFloat NBDefaultBoxBottomInset = 32.0;
static const CGFloat NBFallbackScreenTop = 900.0;

// Draggable strip for the in-window capsule (index 0) and floating box (index 1).
typedef struct {
    CGFloat width;
    CGFloat skipFrom;
    CGFloat skipTo;
} NBGrabRegion;

static NBGrabRegion g_grab[2];
static NSWindow *g_held_window;
static NSPoint g_press_screen;
static NSPoint g_grip_offset;
static bool g_carrying;

int32_t nb_grab(uint32_t box, float w, float skip_from, float skip_to) {
    if (box > 1) return -1;
    g_grab[box].width = w;
    g_grab[box].skipFrom = skip_from;
    g_grab[box].skipTo = skip_to;
    if (box) {
        // The floating panel is a clear rectangle; clip its content view and refresh its shadow on resize.
        static NSSize lastSize;
        NSWindow *bw = nb_box_window();
        NSView *v = bw.contentView;
        if (v && (v.layer.cornerRadius != NBBoxCornerRadius || !NSEqualSizes(lastSize, v.bounds.size))) {
            lastSize = v.bounds.size;
            v.wantsLayer = YES;
            v.layer.cornerRadius = NBBoxCornerRadius;
            v.layer.masksToBounds = YES;
            bw.hasShadow = YES;
            [bw invalidateShadow];
        }
    }
    return 0;
}

// Handles drags starting on the capsule or floating box so one press can tear out and carry across windows.
static NSEvent *carry_drag_event(NSEvent *e) {
    NSPoint screenPt = [e.window convertPointToScreen:e.locationInWindow];
    if (e.type == NSEventTypeLeftMouseDown) {
        g_held_window = nil;
        g_carrying = false;
        NSWindow *mainWin = nb_main_window();
        int isBox = e.window && e.window == nb_box_window();
        if (!isBox && e.window != mainWin) return e;
        CGFloat width = g_grab[isBox].width;
        CGFloat left = isBox ? 0.0 : (mainWin.contentView.bounds.size.width - width) / 2.0;
        CGFloat x = e.locationInWindow.x - left;
        CGFloat y = e.locationInWindow.y - (isBox ? 0.0 : NBCapsuleBottomMargin);
        bool inSkip = g_grab[isBox].skipTo > x && x > g_grab[isBox].skipFrom && y < NBCapsuleHeight;
        if (width <= 0 || x < 0 || x > width || y < 0 || (!isBox && y > NBCapsuleHeight) || inSkip) return e;
        g_held_window = e.window;
        g_press_screen = screenPt;
        g_grip_offset = NSMakePoint(MIN(x, MAX(NBGripEdgeInset, g_grab[1].width - NBGripEdgeInset)), y);
        return e;
    }
    if (!g_held_window) return e;
    if (e.type == NSEventTypeLeftMouseUp) {
        bool wasCarrying = g_carrying;
        g_held_window = nil;
        g_carrying = false;
        if (!wasCarrying) return e;
        [NSCursor.arrowCursor set];
        nb_post(@"dropped");
        return nil;
    }
    bool firstMove = !g_carrying;
    if (firstMove && hypot(screenPt.x - g_press_screen.x, screenPt.y - g_press_screen.y) <= NBDragThresholdPx) return nil;
    g_carrying = true;
    if (firstMove && g_held_window == nb_main_window()) nb_post(@"torn");
    [NSCursor.closedHandCursor set];
    [nb_box_window() setFrameOrigin:NSMakePoint(screenPt.x - g_grip_offset.x, screenPt.y - g_grip_offset.y)];
    nb_post(@"carried");
    // Release any button under the original press far offscreen so the click does not fire after a drag.
    if (firstMove) {
        return [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                  location:NSMakePoint(NBOffscreenCancelCoord, NBOffscreenCancelCoord)
                             modifierFlags:0
                                 timestamp:e.timestamp
                              windowNumber:g_held_window.windowNumber
                                   context:nil
                               eventNumber:0
                                clickCount:1
                                  pressure:0];
    }
    return nil;
}

// Replaces NSApplication's event dequeue method to inspect drags on the capsule and floating box.
// Nothing simpler works: Blood takes mouse events on its overlay layer straight from the queue,
// so an NSEvent monitor never sees them.
void nb_watch_drags(void) {
    SEL nextSel = @selector(nextEventMatchingMask:untilDate:inMode:dequeue:);
    Method method = class_getInstanceMethod(NSApplication.class, nextSel);
    NSEvent *(*orig)(id, SEL, NSEventMask, NSDate *, NSRunLoopMode, BOOL) = (void *)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSEvent *(id app, NSEventMask mask, NSDate *until, NSRunLoopMode mode, BOOL dequeue) {
        NSEvent *e = orig(app, nextSel, mask, until, mode, dequeue);
        bool isDragEvent = dequeue && e && (e.type == NSEventTypeLeftMouseDown
                                            || e.type == NSEventTypeLeftMouseDragged
                                            || e.type == NSEventTypeLeftMouseUp);
        return isDragEvent ? carry_drag_event(e) : e;
    }));
}

int32_t nb_page_open(void) {
    NSWindow *w = nb_main_window();
    return (w && w.isVisible && !w.isMiniaturized) ? 1 : 0;
}

float nb_page_x(void) { NSWindow *w = nb_main_window(); return w ? (float)w.frame.origin.x : 0.0f; }
float nb_page_y(void) { NSWindow *w = nb_main_window(); return w ? (float)w.frame.origin.y : 0.0f; }
float nb_page_w(void) { NSWindow *w = nb_main_window(); return w ? (float)w.frame.size.width : 0.0f; }
float nb_page_h(void) { NSWindow *w = nb_main_window(); return w ? (float)w.frame.size.height : 0.0f; }

float nb_box_x(void) { NSWindow *w = nb_box_window(); return w ? (float)w.frame.origin.x : 0.0f; }
float nb_box_y(void) { NSWindow *w = nb_box_window(); return w ? (float)w.frame.origin.y : 0.0f; }
int32_t nb_box_win_id(void) { NSWindow *w = nb_box_window(); return w ? (int32_t)w.windowNumber : 0; }

int32_t nb_on_screen(float x, float y, float w, float h) {
    NSRect r = NSMakeRect(x, y, MAX(1.0f, w), MAX(1.0f, h));
    for (NSScreen *s in NSScreen.screens) {
        if (!NSIsEmptyRect(NSIntersectionRect(r, s.visibleFrame))) return 1;
    }
    return 0;
}

float nb_default_box_x(float w) {
    NSScreen *s = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    if (!s) return (float)NBDefaultBoxFallbackX;
    return (float)(NSMidX(s.visibleFrame) - w * 0.5);
}

float nb_default_box_y(void) {
    NSScreen *s = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    if (!s) return (float)NBDefaultBoxFallbackY;
    return (float)(NSMinY(s.visibleFrame) + NBDefaultBoxBottomInset);
}

float nb_screen_top(float x, float y) {
    NSPoint p = NSMakePoint(x, y);
    for (NSScreen *s in NSScreen.screens) {
        if (NSPointInRect(p, s.frame)) return (float)NSMaxY(s.visibleFrame);
    }
    NSScreen *s = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    return s ? (float)NSMaxY(s.visibleFrame) : (float)NBFallbackScreenTop;
}

int32_t nb_box_pref_get(void) {
    if (nb_is_testing()) return 0;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    int32_t bits = 0;
    if ([d boolForKey:NBPrefCapsuleOut]) bits |= 1;
    if ([d boolForKey:NBPrefCapsuleWordsPinned]) bits |= 2;
    if ([d boolForKey:NBPrefCapsuleHasPos]) bits |= 4;
    return bits;
}

float nb_box_pref_x(void) {
    if (nb_is_testing()) return 0.0f;
    return (float)[NSUserDefaults.standardUserDefaults doubleForKey:NBPrefCapsuleX];
}

float nb_box_pref_y(void) {
    if (nb_is_testing()) return 0.0f;
    return (float)[NSUserDefaults.standardUserDefaults doubleForKey:NBPrefCapsuleY];
}

int32_t nb_box_pref_set(uint32_t out, uint32_t pinned, uint32_t has_pos, float x, float y) {
    if (nb_is_testing()) return 0;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:(out != 0) forKey:NBPrefCapsuleOut];
    [d setBool:(pinned != 0) forKey:NBPrefCapsuleWordsPinned];
    [d setBool:(has_pos != 0) forKey:NBPrefCapsuleHasPos];
    if (has_pos) {
        [d setDouble:(double)x forKey:NBPrefCapsuleX];
        [d setDouble:(double)y forKey:NBPrefCapsuleY];
    }
    return 0;
}

int32_t nb_cursor(uint32_t kind) {
    if (kind == 1) [NSCursor.openHandCursor set];
    else if (kind == 2) [NSCursor.closedHandCursor set];
    else [NSCursor.arrowCursor set];
    return 0;
}
