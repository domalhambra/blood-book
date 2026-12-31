// Scripted input and diagnostic probes used only by the app's self-tests.
// Leaves normal user interaction to window.m, page.m, margin.m, and floating.m.
#import <AppKit/AppKit.h>
#include <stdlib.h>
#import "events.h"
#import "internal.h"
#import "selftest.h"

static void post_key(NSString *chars, unsigned short code, NSEventModifierFlags mods) {
    NSPopover *naming = nb_margin_naming_popover();
    NSWindow *target = naming.shown ? naming.contentViewController.view.window : nb_main_window();
    for (int up = 0; up < 2; up++) {
        NSEvent *e = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown
                                      location:NSZeroPoint
                                 modifierFlags:mods
                                     timestamp:NSProcessInfo.processInfo.systemUptime
                                  windowNumber:target.windowNumber
                                       context:nil
                                    characters:chars
                   charactersIgnoringModifiers:chars
                                     isARepeat:NO
                                       keyCode:code];
        [NSApp postEvent:e atStart:NO];
    }
}

static void post_mouse(NSWindow *win, NSEventType type, NSPoint topLeftPt) {
    if (!win || !win.contentView) return;
    NSPoint pt = NSMakePoint(topLeftPt.x, win.contentView.bounds.size.height - topLeftPt.y);
    float pressure = (type == NSEventTypeLeftMouseUp || type == NSEventTypeMouseMoved) ? 0.0f : 1.0f;
    NSEvent *e = [NSEvent mouseEventWithType:type
                                    location:pt
                               modifierFlags:0
                                   timestamp:NSProcessInfo.processInfo.systemUptime
                                windowNumber:win.windowNumber
                                     context:nil
                                 eventNumber:0
                                  clickCount:1
                                    pressure:pressure];
    [NSApp postEvent:e atStart:NO];
}

static int32_t probe_keyboard(NSString *what, NSString *arg) {
    if ([what isEqualToString:@"type"]) {
        NSPopover *naming = nb_margin_naming_popover();
        if (naming) {
            fprintf(stderr, "typing: shown=%d key=%d field=%s\n",
                    naming.shown,
                    naming.contentViewController.view.window.isKeyWindow,
                    nb_margin_naming_field().stringValue.UTF8String);
        }
        [arg enumerateSubstringsInRange:NSMakeRange(0, arg.length)
                                options:NSStringEnumerationByComposedCharacterSequences
                             usingBlock:^(NSString *ch, NSRange r, NSRange e, BOOL *stop) {
            (void)r; (void)e; (void)stop;
            post_key(ch, 0, 0);
        }];
        return 0;
    }
    if ([what isEqualToString:@"key"]) {
        NSDictionary *codes = @{ @"return": @36, @"escape": @53, @"up": @126, @"down": @125, @"delete": @51 };
        NSDictionary *chars = @{ @"return": @"\r", @"escape": @"\x1b", @"up": @"\uF700", @"down": @"\uF701", @"delete": @"\x7f" };
        NSEventModifierFlags mods = ([arg isEqual:@"up"] || [arg isEqual:@"down"])
                                  ? (NSEventModifierFlagFunction | NSEventModifierFlagNumericPad) : 0;
        post_key(chars[arg], [codes[arg] unsignedShortValue], mods);
        return 0;
    }
    if ([what isEqualToString:@"command"]) {
        NSDictionary *codes = @{ @"\x7f": @51, @"j": @38, @"k": @40, @"l": @37, @"r": @15 };
        post_key(arg, [codes[arg] unsignedShortValue], NSEventModifierFlagCommand);
        return 0;
    }
    return 1;
}

static int32_t probe_mouse(NSString *what, NSString *arg) {
    if ([what isEqualToString:@"click"]) {
        NSArray *p = [arg componentsSeparatedByString:@","];
        if (p.count < 2) return -1;
        NSPoint pt = NSMakePoint([p[0] doubleValue], [p[1] doubleValue]);
        post_mouse(nb_main_window(), NSEventTypeLeftMouseDown, pt);
        post_mouse(nb_main_window(), NSEventTypeLeftMouseUp, pt);
        return 0;
    }
    if ([what isEqualToString:@"mouse"] || [what isEqualToString:@"mouse-on-box"]) {
        NSWindow *win = [what isEqualToString:@"mouse-on-box"] ? nb_box_window() : nb_main_window();
        if (!win || !win.contentView) return -1;
        NSArray *parts = [arg componentsSeparatedByString:@" "];
        if (parts.count < 2) return -1;
        NSArray *p = [parts[1] componentsSeparatedByString:@","];
        if (p.count < 2) return -1;
        NSEventType type = [parts[0] isEqualToString:@"down"] ? NSEventTypeLeftMouseDown
                         : [parts[0] isEqualToString:@"move"] ? NSEventTypeLeftMouseDragged
                         : [parts[0] isEqualToString:@"over"] ? NSEventTypeMouseMoved
                         : NSEventTypeLeftMouseUp;
        post_mouse(win, type, NSMakePoint([p[0] doubleValue], [p[1] doubleValue]));
        return 0;
    }
    return 1;
}

static int32_t probe_page(NSString *what, NSString *arg) {
    NSTextView *page = nb_page_view();
    if ([what isEqualToString:@"replace-word"]) {
        NSArray *p = [arg componentsSeparatedByString:@">"];
        NSRange r = [page.string rangeOfString:p[0]];
        if (r.location == NSNotFound) return -1;
        page.selectedRange = r;
        for (NSUInteger i = 0; i < [p[1] length]; i++) {
            [page insertText:[p[1] substringWithRange:NSMakeRange(i, 1)] replacementRange:NSMakeRange(NSNotFound, 0)];
        }
        return 0;
    }
    if ([what isEqualToString:@"click-time"]) {
        NSRange r = [page.string rangeOfString:arg options:NSBackwardsSearch];
        id link = r.location == NSNotFound ? nil : [page.textStorage attribute:NSLinkAttributeName atIndex:r.location effectiveRange:NULL];
        if (link) [nb_page_delegate() textView:page clickedOnLink:link atIndex:r.location];
        else fprintf(stderr, "no link at %s\n", arg.UTF8String);
        return 0;
    }
    if ([what isEqualToString:@"cursor-after"]) {
        NSRange r = [page.string rangeOfString:arg];
        if (r.location != NSNotFound) page.selectedRange = NSMakeRange(NSMaxRange(r), 0);
        return 0;
    }
    if ([what isEqualToString:@"select-between"]) {
        NSArray *p = [arg componentsSeparatedByString:@">"];
        NSRange a = [page.string rangeOfString:p[0]], z = [page.string rangeOfString:p[1]];
        if (a.location != NSNotFound && z.location != NSNotFound) page.selectedRange = NSUnionRange(a, z);
        return 0;
    }
    if ([what isEqualToString:@"copy-between"]) {
        NSArray *p = [arg componentsSeparatedByString:@">"];
        NSRange a = [page.string rangeOfString:p[0]], z = [page.string rangeOfString:p[1] options:NSBackwardsSearch];
        if (a.location != NSNotFound && z.location != NSNotFound && NSMaxRange(z) > a.location) {
            NSString *copied = [nb_page_clean(page.string, NSMakeRange(a.location, NSMaxRange(z) - a.location))
                                stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"];
            fprintf(stderr, "copied: %s\n", copied.UTF8String);
        }
        return 0;
    }
    if ([what isEqualToString:@"unselect"]) {
        nb_highlights_close_popover();
        return 0;
    }
    return 1;
}

static int32_t probe_naming(NSString *what, NSString *arg) {
    NSTextView *page = nb_page_view();
    if ([what isEqualToString:@"name-everywhere"]) {
        NSArray *p = [arg componentsSeparatedByString:@">"];
        nb_margin_rename_all(p[0], p[1]);
        return 0;
    }
    if ([what isEqualToString:@"name-passage"]) {
        NSArray *p = [arg componentsSeparatedByString:@">"];
        NSRange r = [page.string rangeOfString:[NSString stringWithFormat:@"**%@:**", p[0]] options:NSBackwardsSearch];
        if (r.location != NSNotFound) nb_margin_rename_one(r.location, p[1]);
        return 0;
    }
    if ([what isEqualToString:@"name-by-typing"]) {
        NSRange r = [page.string rangeOfString:[NSString stringWithFormat:@"**%@:**", arg]];
        if (r.location != NSNotFound) [nb_page_delegate() textView:page clickedOnLink:@"who" atIndex:r.location + 2];
        NSWindow *win = nb_main_window();
        NSPopover *naming = nb_margin_naming_popover();
        NSRect f = win.frame;
        fprintf(stderr, "naming box shown=%d key=%d active=%d window=%.0f,%.0f,%.0f,%.0f\n",
                naming.shown, naming.contentViewController.view.window.isKeyWindow, NSApp.active,
                f.origin.x, NSMaxY(NSScreen.screens[0].frame) - NSMaxY(f), f.size.width, f.size.height);
        return 0;
    }
    return 1;
}

int32_t nb_probe(const uint8_t *what, size_t n, const uint8_t *arg, size_t m) {
    NSString *cmd = nb_str(what, n);
    NSString *val = nb_str(arg, m);
    int32_t r;
    if ((r = probe_keyboard(cmd, val)) <= 0) return r;
    if ((r = probe_mouse(cmd, val)) <= 0) return r;
    if ((r = probe_page(cmd, val)) <= 0) return r;
    if ((r = probe_naming(cmd, val)) <= 0) return r;
    if ([cmd isEqualToString:@"state"]) {
        NSWindow *win = nb_main_window();
        NSTextView *page = nb_page_view();
        fprintf(stderr, "%s | id=%ld focus=%s editable=%d page=%s\n",
                val.UTF8String, (long)win.windowNumber, win.firstResponder == page ? "page" : "search",
                page.editable, [page.string stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"].UTF8String);
    } else if ([cmd isEqualToString:@"photo-box"]) {
        NSWindow *bw = nb_box_window();
        fprintf(stderr, "%s | id=%ld box=%.0f,%.0f,%.0f,%.0f\n",
                val.UTF8String, (long)(bw ? bw.windowNumber : 0),
                bw ? bw.frame.origin.x : 0.0, bw ? bw.frame.origin.y : 0.0,
                bw ? bw.frame.size.width : 0.0, bw ? bw.frame.size.height : 0.0);
    } else if ([cmd isEqualToString:@"say"]) {
        fprintf(stderr, "%s\n", val.UTF8String);
    } else if ([cmd isEqualToString:@"menu"]) {
        nb_probe_menu(val.UTF8String);
    } else if ([cmd isEqualToString:@"close"]) { // the red button
        [nb_main_window() performClose:nil];
    } else if ([cmd isEqualToString:@"dock"]) { // a click on the Dock icon
        [NSApp.delegate applicationShouldHandleReopen:NSApp hasVisibleWindows:NO];
    } else if ([cmd isEqualToString:@"terminate"]) { // Quit in the Dock
        [NSApp terminate:nil];
    } else if ([cmd isEqualToString:@"dictate-into"]) {
        if (val.length) setenv(NBEnvTestTarget.UTF8String, val.UTF8String, 1);
        else unsetenv(NBEnvTestTarget.UTF8String);
    } else if ([cmd isEqualToString:@"event"]) {
        nb_post(val);
    }
    return 0;
}
