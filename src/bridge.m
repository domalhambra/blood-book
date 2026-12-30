// The only file that calls Apple's code: the page (NSTextView), a few shortcuts and the Trash.
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <signal.h>
#include <unistd.h>
#include "bridge.h"

static int g_pipe[2] = {-1, -1};
static NSMutableArray<NSString *> *g_events;
static NSWindow *g_win;
static NSScrollView *g_scroll;
static NSTextView *g_page;
static bool g_loading, g_dark;
static float g_top;
static NSArray<NSString *> *g_words;

static void post(NSString *name) {
    [g_events addObject:name];
    (void)!write(g_pipe[1], "x", 1);
}

int32_t nb_wake_fd(void) {
    if (g_pipe[0] < 0) {
        g_events = [NSMutableArray new];
        if (pipe(g_pipe)) return -1;
        fcntl(g_pipe[0], F_SETFL, O_NONBLOCK);
        fcntl(g_pipe[1], F_SETFL, O_NONBLOCK);
    }
    return g_pipe[0];
}

static int64_t give(NSString *s, uint8_t *buf, size_t len) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (d.length > len) return -2;
    memcpy(buf, d.bytes, d.length);
    return (int64_t)d.length;
}

static NSString *take(const uint8_t *s, size_t n) {
    return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @"";
}

int64_t nb_next_event(uint8_t *buf, size_t len) {
    char c[256];
    while (read(g_pipe[0], c, sizeof c) > 0) {}
    NSString *e = g_events.firstObject;
    if (!e) return -1;
    [g_events removeObjectAtIndex:0];
    return give(e, buf, len);
}

static NSFont *base_font(void) { return [NSFont systemFontOfSize:16]; }

static NSDictionary *base_style(void) {
    NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
    p.lineHeightMultiple = 1.25;
    return @{ NSFontAttributeName: base_font(), NSForegroundColorAttributeName: NSColor.labelColor, NSParagraphStyleAttributeName: p };
}

static void each(NSString *pattern, NSString *text, void (^use)(NSTextCheckingResult *)) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionAnchorsMatchLines error:nil];
    [re enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) { (void)f; (void)stop; use(m); }];
}

// Light Markdown styling. It changes how the text looks, never the text.
static void style_page(void) {
    NSTextStorage *ts = g_page.textStorage;
    NSString *t = ts.string;
    [ts beginEditing];
    [ts setAttributes:base_style() range:NSMakeRange(0, ts.length)];
    each(@"^(#{1,6})[ \\t]+(.*)$", t, ^(NSTextCheckingResult *m) {
        CGFloat size = MAX(16, 24 - 2 * (CGFloat)[m rangeAtIndex:1].length);
        [ts addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:size weight:NSFontWeightSemibold] range:m.range];
        [ts addAttribute:NSForegroundColorAttributeName value:NSColor.tertiaryLabelColor range:[m rangeAtIndex:1]];
    });
    each(@"\\*\\*[^*\\n]+\\*\\*", t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:16 weight:NSFontWeightSemibold] range:m.range];
    });
    each(@"^>.*$", t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:NSForegroundColorAttributeName value:NSColor.secondaryLabelColor range:m.range];
    });
    [ts endEditing];
    g_page.typingAttributes = base_style();
}

static void show_marks(void) {
    NSLayoutManager *lm = g_page.layoutManager;
    NSString *t = g_page.string;
    [lm removeTemporaryAttribute:NSBackgroundColorAttributeName forCharacterRange:NSMakeRange(0, t.length)];
    for (NSString *w in g_words) {
        NSRange from = NSMakeRange(0, t.length);
        while (from.length) {
            NSRange r = [t rangeOfString:w options:NSCaseInsensitiveSearch range:from];
            if (r.location == NSNotFound) break;
            [lm addTemporaryAttribute:NSBackgroundColorAttributeName value:[NSColor.systemYellowColor colorWithAlphaComponent:0.35] forCharacterRange:r];
            from = NSMakeRange(NSMaxRange(r), t.length - NSMaxRange(r));
        }
    }
}

@interface NotebookPage : NSObject <NSTextViewDelegate>
@end
@implementation NotebookPage
- (void)textDidChange:(NSNotification *)n {
    (void)n;
    if (g_loading) return;
    if (!g_page.hasMarkedText) { style_page(); show_marks(); }
    post(@"edit");
}
- (BOOL)textView:(NSTextView *)v doCommandBySelector:(SEL)c {
    (void)v;
    if (c == @selector(cancelOperation:)) { post(@"find"); return YES; }
    return NO;
}
@end
static NotebookPage *g_delegate;

int32_t nb_attach(void) {
    if (g_page) return 1;
    for (NSWindow *w in NSApp.windows) if ([w.title isEqualToString:@"Notebook"] && w.contentView) g_win = w;
    if (!g_win) return 0;
    g_scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    g_scroll.hasVerticalScroller = YES;
    g_scroll.drawsBackground = NO;
    NSTextStorage *store = [NSTextStorage new];
    NSLayoutManager *lm = [NSLayoutManager new];
    NSTextContainer *box = [[NSTextContainer alloc] initWithSize:NSMakeSize(400, CGFLOAT_MAX)];
    box.widthTracksTextView = YES;
    [store addLayoutManager:lm];
    [lm addTextContainer:box];
    g_page = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 400, 100) textContainer:box];
    g_page.minSize = NSZeroSize;
    g_page.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    g_page.verticallyResizable = YES;
    g_page.autoresizingMask = NSViewWidthSizable;
    g_page.textContainerInset = NSMakeSize(20, 18);
    g_page.allowsUndo = YES;
    g_page.richText = NO;
    g_page.importsGraphics = NO;
    g_page.usesFindBar = YES;
    g_page.drawsBackground = NO;
    g_page.automaticQuoteSubstitutionEnabled = NO;
    g_page.automaticDashSubstitutionEnabled = NO;
    g_page.automaticTextReplacementEnabled = NO;
    g_page.accessibilityLabel = @"Note";
    g_delegate = [NotebookPage new];
    g_page.delegate = g_delegate;
    g_page.typingAttributes = base_style();
    g_scroll.documentView = g_page;
    [g_win.contentView addSubview:g_scroll];
    nb_layout(g_top);
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResizeNotification object:g_win queue:nil usingBlock:^(NSNotification *n) { (void)n; nb_layout(g_top); }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidBecomeKeyNotification object:g_win queue:nil usingBlock:^(NSNotification *n) { (void)n; post(@"front"); }];
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        NSEventModifierFlags f = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl);
        if (f != NSEventModifierFlagCommand) return e;
        NSString *k = e.charactersIgnoringModifiers;
        NSString *name = [k isEqual:@"l"] ? @"find" : [k isEqual:@"r"] ? @"rename" : [k isEqual:@"j"] ? @"next" : [k isEqual:@"k"] ? @"back" : e.keyCode == 51 ? @"trash" : nil;
        if (!name) return e;
        post(name);
        return nil;
    }];
    return 1;
}

int32_t nb_layout(float top) {
    g_top = top;
    if (!g_page) return -1;
    NSRect b = g_win.contentView.bounds;
    CGFloat h = MAX(0, b.size.height - top);
    g_scroll.frame = NSMakeRect(0, 0, b.size.width, h);
    return 0;
}

int32_t nb_set_text(const uint8_t *s, size_t n, uint32_t editable) {
    if (!g_page) return -1;
    g_loading = true;
    g_page.string = take(s, n);
    g_page.editable = editable != 0;
    style_page();
    show_marks();
    [g_page.undoManager removeAllActions];
    g_page.selectedRange = NSMakeRange(0, 0);
    [g_page scrollRangeToVisible:NSMakeRange(0, 0)];
    g_loading = false;
    return 0;
}

int64_t nb_text_len(void) { return (int64_t)[g_page.string lengthOfBytesUsingEncoding:NSUTF8StringEncoding]; }
int64_t nb_get_text(uint8_t *buf, size_t len) { return give(g_page.string ?: @"", buf, len); }

int32_t nb_marks(const uint8_t *s, size_t n) {
    NSMutableArray *w = [NSMutableArray new];
    for (NSString *p in [take(s, n) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) if (p.length > 1) [w addObject:p];
    g_words = w;
    if (g_page) show_marks();
    return 0;
}

int32_t nb_focus(uint32_t page) {
    if (!g_page) return -1;
    if (page) {
        [g_win makeFirstResponder:g_page];
        if (g_page.selectedRange.location == 0) g_page.selectedRange = NSMakeRange(g_page.string.length, 0);
        return 0;
    }
    for (NSView *v in g_win.contentView.subviews) if ([v.className isEqualToString:@"UiMetalView"]) { [g_win makeFirstResponder:v]; return 0; }
    return -1;
}

int32_t nb_dark(void) {
    return [[NSUserDefaults.standardUserDefaults stringForKey:@"AppleInterfaceStyle"] isEqualToString:@"Dark"];
}

int32_t nb_theme(uint32_t dark) {
    g_dark = dark;
    if (g_page) { g_scroll.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua]; style_page(); }
    return 0;
}

int64_t nb_folder(uint8_t *buf, size_t len) {
    NSString *set = NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"];
    return give(set ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Notebook"], buf, len);
}

int32_t nb_trash(const uint8_t *path, size_t n) {
    return [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:take(path, n)] resultingItemURL:nil error:nil] ? 0 : -1;
}

static void press(NSString *chars, unsigned short code, NSEventModifierFlags f) {
    for (int up = 0; up < 2; up++)
        [NSApp postEvent:[NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:f timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:g_win.windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code] atStart:NO];
}

int32_t nb_probe(uint32_t what, const uint8_t *s, size_t n) {
    NSString *t = take(s, n);
    if (what == 0) { // type
        [t enumerateSubstringsInRange:NSMakeRange(0, t.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *c, NSRange r, NSRange e, BOOL *stop) { (void)r; (void)e; (void)stop; press(c, 0, 0); }];
    } else if (what == 1) { // named key
        NSDictionary *k = @{ @"return": @36, @"escape": @53, @"up": @126, @"down": @125, @"delete": @51 };
        NSDictionary *c = @{ @"return": @"\r", @"escape": @"\x1b", @"up": @"\uF700", @"down": @"\uF701", @"delete": @"\x7f" };
        press(c[t], [k[t] unsignedShortValue], [t isEqual:@"up"] || [t isEqual:@"down"] ? NSEventModifierFlagFunction | NSEventModifierFlagNumericPad : 0);
    } else if (what == 2) { // command and a letter
        press(t, [@{ @"\x7f": @51, @"j": @38, @"k": @40, @"l": @37, @"r": @15 }[t] unsignedShortValue], NSEventModifierFlagCommand);
    } else if (what == 3) {
        fprintf(stderr, "%s | id=%ld focus=%s editable=%d page=%s\n", t.UTF8String, (long)g_win.windowNumber, g_win.firstResponder == g_page ? "page" : "search", g_page.editable, [g_page.string stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"].UTF8String);
    }
    return 0;
}

int64_t nb_now(void) { return (int64_t)NSDate.date.timeIntervalSince1970; }
