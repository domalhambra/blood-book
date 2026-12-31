// Highlights (`==words==`), selection bar position, quote extraction, clipboard copy, and the highlights popover.
// Leaves text storage to page.m and Notion sending to notion.m.
#import <AppKit/AppKit.h>
#include <math.h>
#import "events.h"
#import "highlights.h"
#import "internal.h"

static const CGFloat NBPopoverWidth = 480.0;
static const CGFloat NBPopoverTextWidth = 376.0;
static const CGFloat NBPopoverMaxHeight = 420.0;
static const CGFloat NBActionBtnWidth = 32.0;
static const CGFloat NBActionBtnHeight = 28.0;
static const CGFloat NBSelBarGapBelow = 6.0;
static const CGFloat NBSelBarBottomMargin = 90.0;
static const CGFloat NBSelBarAboveOffset = 42.0;

static int32_t g_last_sel;
static int32_t g_last_sel_x = -1;
static int32_t g_last_sel_y = -1;
static NSString *g_parts;
static NSPopover *g_lights_popover;

int32_t nb_highlights_last_sel(void) { return g_last_sel; }
void nb_highlights_close_popover(void) { [g_lights_popover close]; }

// Where a paragraph's own words begin: after a time, a name, a heading mark, or a bullet.
static NSRange body_of(NSString *t, NSRange para) {
    NSRegularExpression *lead = [NSRegularExpression regularExpressionWithPattern:@"^(?:\\[(?:\\d+:)?\\d+:\\d\\d\\] ?(?:\\*\\*[^*:\\n]+:\\*\\* ?)?|#{1,6}[ \\t]+|>[ \\t]*|[-*+][ \\t]+|\\d+\\.[ \\t]+)" options:0 error:nil];
    NSString *line = [t substringWithRange:para];
    NSUInteger n = [line stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet].length;
    if ([line hasPrefix:@"[Audio"] || [line hasPrefix:@"(Audio deleted)"]) return NSMakeRange(para.location, 0);
    NSUInteger skip = [lead firstMatchInString:line options:0 range:NSMakeRange(0, n)].range.length;
    return NSMakeRange(para.location + skip, n - skip);
}

// The highlighted word ranges inside `in`, excluding their `==` delimiters.
static NSArray<NSValue *> *highlight_spans(NSString *t, NSRange in) {
    NSMutableArray *a = [NSMutableArray new];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:NBPatternHighlight options:0 error:nil];
    [re enumerateMatchesInString:t options:0 range:in usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
        (void)f; (void)stop;
        [a addObject:[NSValue valueWithRange:[m rangeAtIndex:1]]];
    }];
    return a;
}

static NSRange trimmed_range(NSString *t, NSRange r) {
    NSCharacterSet *w = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    while (r.length && [w characterIsMember:[t characterAtIndex:r.location]]) { r.location++; r.length--; }
    while (r.length && [w characterIsMember:[t characterAtIndex:NSMaxRange(r) - 1]]) r.length--;
    return r;
}

// Applies mark edits back-to-front. By hand they are undoable; from the floating box they keep the cursor still.
static void put_marks(NSTextStorage *ts, NSArray<NSArray *> *edits, bool byHand) {
    NSArray *order = [edits sortedArrayUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        NSRange x = [a[0] rangeValue], y = [b[0] rangeValue];
        if (x.location != y.location) return x.location > y.location ? NSOrderedAscending : NSOrderedDescending;
        return x.length > y.length ? NSOrderedAscending : x.length < y.length ? NSOrderedDescending : NSOrderedSame;
    }];
    for (NSArray *e in order) {
        if (byHand) nb_page_swap([e[0] rangeValue], e[1]);
        else if (ts == nb_live_storage()) nb_live_change([e[0] rangeValue], [[NSAttributedString alloc] initWithString:e[1] attributes:nb_page_base_style()]);
    }
}

void nb_highlights_light_up(NSTextStorage *ts, NSRange sel, bool byHand) {
    NSString *t = [ts.string copy];
    NSMutableArray *edits = [NSMutableArray new];
    [t enumerateSubstringsInRange:[t paragraphRangeForRange:sel] options:NSStringEnumerationByParagraphs
                       usingBlock:^(NSString *line, NSRange para, NSRange e, BOOL *stop) {
        (void)line; (void)e; (void)stop;
        NSRange r = trimmed_range(t, NSIntersectionRange(sel, body_of(t, para)));
        if (!r.length) return;
        // Join with highlights it touches, or that only a space separates.
        for (NSValue *v in highlight_spans(t, para)) {
            NSRange old = v.rangeValue;
            NSUInteger a = old.location - 2, z = NSMaxRange(old) + 2;
            NSUInteger lo = MIN(r.location, a), hi = MAX(NSMaxRange(r), z);
            bool apart = z < r.location
                       ? trimmed_range(t, NSMakeRange(z, r.location - z)).length > 0
                       : NSMaxRange(r) < a && trimmed_range(t, NSMakeRange(NSMaxRange(r), a - NSMaxRange(r))).length > 0;
            if (apart) continue;
            NSUInteger from = lo == a ? old.location : r.location, to = hi == z ? NSMaxRange(old) : NSMaxRange(r);
            r = NSMakeRange(from, to - from);
            [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(a, 2)], @"" ]];
            [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(z - 2, 2)], @"" ]];
        }
        [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(r.location, 0)], @"==" ]];
        [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(NSMaxRange(r), 0)], @"==" ]];
    }];
    put_marks(ts, edits, byHand);
}

// Highlights in reading order. One that runs on into the next paragraph counts once.
static NSArray<NSValue *> *highlight_groups(NSString *t) {
    NSMutableArray *out = [NSMutableArray new];
    NSRegularExpression *join = [NSRegularExpression regularExpressionWithPattern:@"^==\\s*\\n\\s*(?:\\[(?:\\d+:)?\\d+:\\d\\d\\] ?(?:\\*\\*[^*:\\n]+:\\*\\* ?)?)?==$" options:0 error:nil];
    for (NSValue *v in highlight_spans(t, NSMakeRange(0, t.length))) {
        NSRange r = v.rangeValue, last = [out.lastObject rangeValue];
        if (out.count) {
            NSString *gap = [t substringWithRange:NSMakeRange(NSMaxRange(last), r.location - NSMaxRange(last))];
            if ([join firstMatchInString:gap options:0 range:NSMakeRange(0, gap.length)]) {
                out[out.count - 1] = [NSValue valueWithRange:NSUnionRange(last, r)];
                continue;
            }
        }
        [out addObject:v];
    }
    return out;
}

// Returns the index of the highlight under the cursor or touched by the selection, or -1.
static NSInteger light_at(NSRange sel) {
    NSTextView *page = nb_page_view();
    NSArray *g = highlight_groups(page.string ?: @"");
    for (NSUInteger i = 0; i < g.count; i++) {
        NSRange r = [g[i] rangeValue];
        if (sel.location <= NSMaxRange(r) + 2 && NSMaxRange(sel) + 2 >= r.location) return (NSInteger)i;
    }
    return -1;
}

int32_t nb_sel(void) {
    NSTextView *page = nb_page_view();
    if (!page || !page.editable) return 0;
    NSRange r = page.selectedRange;
    if (light_at(r) >= 0) return 2;
    return r.length > 0;
}

int32_t nb_light(uint32_t on) {
    NSTextView *page = nb_page_view();
    if (!page) return -1;
    NSRange sel = page.selectedRange;
    if (on) {
        if (!sel.length) return -1;
        nb_highlights_light_up(page.textStorage, sel, true);
        page.selectedRange = NSMakeRange(MIN(NSMaxRange(sel), page.string.length), 0);
        return 0;
    }
    NSInteger i = light_at(sel);
    if (i < 0) return -1;
    NSRange groupRange = [highlight_groups(page.string)[(NSUInteger)i] rangeValue];
    NSMutableArray *edits = [NSMutableArray new];
    for (NSValue *v in highlight_spans(page.string, [page.string paragraphRangeForRange:groupRange])) {
        NSRange r = v.rangeValue;
        if (!NSIntersectionRange(r, groupRange).length) continue;
        [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(r.location - 2, 2)], @"" ]];
        [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(NSMaxRange(r), 2)], @"" ]];
    }
    put_marks(page.textStorage, edits, true);
    return 0;
}

int32_t nb_light_count(void) {
    return (int32_t)highlight_groups(nb_page_view().string ?: @"").count;
}

static NSArray<NSArray<NSString *> *> *parts_in(NSString *t, NSRange sel) {
    NSMutableArray *a = [NSMutableArray new];
    NSRegularExpression *label = [NSRegularExpression regularExpressionWithPattern:@"^\\[((?:\\d+:)?\\d+:\\d\\d)\\](?: \\*\\*([^*:\\n]+):\\*\\*)?" options:0 error:nil];
    [t enumerateSubstringsInRange:[t paragraphRangeForRange:sel] options:NSStringEnumerationByParagraphs
                       usingBlock:^(NSString *line, NSRange para, NSRange e, BOOL *stop) {
        (void)e; (void)stop;
        NSRange r = NSIntersectionRange(sel, body_of(t, para));
        if (!r.length) return;
        NSString *said = [nb_page_plain(t, r) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!said.length) return;
        NSTextCheckingResult *m = [label firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
        NSString *time = m ? [line substringWithRange:[m rangeAtIndex:1]] : @"";
        NSString *name = m && [m rangeAtIndex:2].length ? [line substringWithRange:[m rangeAtIndex:2]] : @"";
        [a addObject:@[ name, time, said ]];
    }];
    return a;
}

int64_t nb_parts(int32_t which) {
    NSTextView *page = nb_page_view();
    if (!page) return -1;
    NSArray *g = highlight_groups(page.string);
    NSRange r = page.selectedRange;
    if (which < 0 && !r.length) which = (int32_t)light_at(r);
    if (which >= (int32_t)g.count) return -1;
    if (which >= 0) r = [g[(NSUInteger)which] rangeValue];
    if (!r.length) return -1;
    NSMutableString *s = [NSMutableString new];
    for (NSArray *p in parts_in(page.string, r)) [s appendFormat:@"%@\x1f%@\x1f%@\x1e", p[0], p[1], p[2]];
    g_parts = s;
    return (int64_t)[s lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
}

int64_t nb_parts_get(uint8_t *buf, size_t len) {
    return nb_give(g_parts ?: @"", buf, len);
}

int32_t nb_clip(const uint8_t *s, size_t n) {
    NSString *text = nb_str(s, n);
    if (nb_is_testing()) {
        fprintf(stderr, "clipboard: %s\n", [text stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"].UTF8String);
        return 0;
    }
    [NSPasteboard.generalPasteboard clearContents];
    return [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString] ? 0 : -1;
}

int32_t nb_copy_text(const uint8_t *s, size_t n) {
    NSString *text = nb_str(s, n);
    if (nb_is_testing()) {
        fprintf(stderr, "COPIED %s\n", [text stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"].UTF8String);
        return 0;
    }
    [NSPasteboard.generalPasteboard clearContents];
    return [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString] ? 0 : -1;
}

static bool sel_point(int32_t *outX, int32_t *outY) {
    NSTextView *page = nb_page_view();
    NSWindow *win = nb_main_window();
    if (!page || !win || !page.editable || nb_page_is_mouse_down() || (NSEvent.pressedMouseButtons & 1)) return false;
    NSRange r = page.selectedRange;
    if (!r.length) {
        NSInteger hi = light_at(r);
        if (hi < 0) return false;
        r = [highlight_groups(page.string)[(NSUInteger)hi] rangeValue];
    }
    if (!r.length || NSMaxRange(r) > page.string.length) return false;
    NSLayoutManager *lm = page.layoutManager;
    NSRange gr = [lm glyphRangeForCharacterRange:r actualCharacterRange:NULL];
    if (!gr.length) return false;
    __block bool got = false;
    __block NSRect firstR = NSZeroRect, lastR = NSZeroRect;
    NSPoint orig = page.textContainerOrigin;
    [lm enumerateEnclosingRectsForGlyphRange:gr withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0)
                             inTextContainer:page.textContainer
                                  usingBlock:^(NSRect rect, BOOL *stop) {
        (void)stop;
        NSRect moved = NSOffsetRect(rect, orig.x, orig.y);
        if (!got) { firstR = moved; got = true; }
        lastR = moved;
    }];
    if (!got || !NSIntersectsRect(lastR, page.visibleRect)) return false;
    CGFloat winH = win.contentView.bounds.size.height;
    NSRect firstWin = [page convertRect:firstR toView:win.contentView];
    NSRect lastWin = [page convertRect:lastR toView:win.contentView];
    CGFloat firstTop = winH - NSMaxY(firstWin);
    CGFloat lastBottom = winH - NSMinY(lastWin);
    NSRect sf = nb_scroll_view().frame;
    CGFloat scrollTop = winH - NSMaxY(sf), scrollBottom = winH - NSMinY(sf);
    if (lastBottom < scrollTop || firstTop > scrollBottom) return false;
    CGFloat y = lastBottom + NBSelBarGapBelow;
    if (y > winH - NBSelBarBottomMargin) y = firstTop - NBSelBarAboveOffset;
    if (y < 0 || y > winH) return false;
    *outX = (int32_t)llround(lastWin.origin.x);
    *outY = (int32_t)llround(y);
    return true;
}

int32_t nb_sel_x(void) { int32_t x = -1, y = -1; return sel_point(&x, &y) ? x : -1; }
int32_t nb_sel_y(void) { int32_t x = -1, y = -1; return sel_point(&x, &y) ? y : -1; }

void nb_highlights_post_sel_if_changed(void) {
    int32_t now = nb_sel(), x = nb_sel_x(), y = nb_sel_y();
    if (now != g_last_sel || x != g_last_sel_x || y != g_last_sel_y) {
        g_last_sel = now;
        g_last_sel_x = x;
        g_last_sel_y = y;
        nb_post([NSString stringWithFormat:@"sel %d", now]);
    }
}

// One highlight row with a quiet hover tint and two icon actions.
@interface NBLightRow : NSView
@property (nonatomic) BOOL hovered;
@property (nonatomic) NSTrackingArea *track;
@property (nonatomic) NSUInteger index;
@end
@implementation NBLightRow
- (instancetype)initWithFrame:(NSRect)f {
    self = [super initWithFrame:f];
    self.wantsLayer = YES;
    self.layer.cornerRadius = 8.0;
    self.layer.backgroundColor = NSColor.clearColor.CGColor;
    return self;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_track) [self removeTrackingArea:_track];
    _track = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                          options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                            owner:self userInfo:nil];
    [self addTrackingArea:_track];
}
- (void)mouseEntered:(NSEvent *)e {
    (void)e; _hovered = YES;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = nb_hover_speed();
        self.layer.backgroundColor = nb_hover_color().CGColor;
    }];
}
- (void)mouseExited:(NSEvent *)e {
    (void)e; _hovered = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = nb_hover_speed();
        self.layer.backgroundColor = NSColor.clearColor.CGColor;
    }];
}
@end

// Popover controller showing the list of highlights in the current note.
@interface NBLightsController : NSViewController
@property (weak) NSPopover *pop;
@end
@implementation NBLightsController
static NBHoverButton *icon_button(NSString *sym, NSString *tip, NSInteger tag, id target, SEL action) {
    NBHoverButton *b = [[NBHoverButton alloc] initWithFrame:NSMakeRect(0, 0, NBActionBtnWidth, NBActionBtnHeight)];
    b.title = @"";
    b.image = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:tip];
    b.imagePosition = NSImageOnly;
    b.contentTintColor = nb_mute_color();
    b.toolTip = tip;
    b.accessibilityLabel = tip;
    b.tag = tag;
    b.target = target;
    b.action = action;
    [b.widthAnchor constraintEqualToConstant:NBActionBtnWidth].active = YES;
    [b.heightAnchor constraintEqualToConstant:NBActionBtnHeight].active = YES;
    return b;
}
- (NSView *)rowForGroup:(NSRange)range index:(NSUInteger)idx text:(NSString *)text {
    NSArray<NSArray<NSString *> *> *parts = parts_in(text, range);
    NSMutableArray *said = [NSMutableArray new];
    for (NSArray *p in parts) [said addObject:p[2]];
    NSTextField *words = [NSTextField wrappingLabelWithString:[said componentsJoinedByString:@" "]];
    words.font = [NSFont systemFontOfSize:14];
    words.textColor = nb_ink_color();
    words.maximumNumberOfLines = 3;
    words.cell.truncatesLastVisibleLine = YES;
    words.selectable = NO;
    words.preferredMaxLayoutWidth = NBPopoverTextWidth;
    [words.widthAnchor constraintEqualToConstant:NBPopoverTextWidth].active = YES;
    NSString *who = parts.count ? [[@[ parts[0][0], parts[0][1] ] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@", "] : @"";
    NSTextField *by = [NSTextField labelWithString:who.length ? who : @"Your note"];
    by.font = [NSFont systemFontOfSize:12];
    by.textColor = nb_mute_color();

    NSStackView *textCol = [NSStackView stackViewWithViews:@[ words, by ]];
    textCol.orientation = NSUserInterfaceLayoutOrientationVertical;
    textCol.alignment = NSLayoutAttributeLeading;
    textCol.spacing = 2;
    textCol.translatesAutoresizingMaskIntoConstraints = NO;

    NSButton *showBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(showQuote:)];
    showBtn.bordered = NO;
    showBtn.transparent = YES;
    showBtn.tag = (NSInteger)idx;
    showBtn.toolTip = @"Show in the note";
    showBtn.accessibilityLabel = @"Show in the note";
    showBtn.translatesAutoresizingMaskIntoConstraints = NO;

    NSView *textWrap = [NSView new];
    [textWrap addSubview:textCol];
    [textWrap addSubview:showBtn];
    [NSLayoutConstraint activateConstraints:@[
        [textCol.topAnchor constraintEqualToAnchor:textWrap.topAnchor],
        [textCol.bottomAnchor constraintEqualToAnchor:textWrap.bottomAnchor],
        [textCol.leadingAnchor constraintEqualToAnchor:textWrap.leadingAnchor],
        [textCol.trailingAnchor constraintEqualToAnchor:textWrap.trailingAnchor],
        [showBtn.topAnchor constraintEqualToAnchor:textWrap.topAnchor],
        [showBtn.bottomAnchor constraintEqualToAnchor:textWrap.bottomAnchor],
        [showBtn.leadingAnchor constraintEqualToAnchor:textWrap.leadingAnchor],
        [showBtn.trailingAnchor constraintEqualToAnchor:textWrap.trailingAnchor],
    ]];

    NBHoverButton *copyBtn = icon_button(@"doc.on.doc", @"Copy as a quote", (NSInteger)idx, self, @selector(copyQuote:));
    NBHoverButton *sendBtn = icon_button(@"square.and.arrow.up", @"Send to Inspiration", (NSInteger)idx, self, @selector(sendQuote:));
    NSStackView *inner = [NSStackView stackViewWithViews:@[ textWrap, copyBtn, sendBtn ]];
    inner.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    inner.alignment = NSLayoutAttributeTop;
    inner.spacing = 4;
    inner.edgeInsets = NSEdgeInsetsMake(8, 10, 8, 6);
    inner.translatesAutoresizingMaskIntoConstraints = NO;

    NBLightRow *row = [NBLightRow new];
    row.index = idx;
    [row addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:row.topAnchor],
        [inner.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [inner.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [inner.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [row.widthAnchor constraintEqualToConstant:NBPopoverWidth - 12.0],
    ]];
    return row;
}
- (void)loadView {
    NSString *t = nb_page_view().string ?: @"";
    NSMutableArray *rows = [NSMutableArray new];
    NSUInteger idx = 0;
    for (NSValue *v in highlight_groups(t)) [rows addObject:[self rowForGroup:v.rangeValue index:idx++ text:t]];
    if (!rows.count) {
        NSTextField *empty = [NSTextField labelWithString:@"No highlights yet. Select some words, then press ⇧⌘H."];
        empty.font = [NSFont systemFontOfSize:12];
        empty.textColor = nb_mute_color();
        [rows addObject:empty];
    }
    NSStackView *all = [NSStackView stackViewWithViews:rows];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.alignment = NSLayoutAttributeLeading;
    all.spacing = 2;
    all.edgeInsets = NSEdgeInsetsMake(6, 6, 6, 6);
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [all layoutSubtreeIfNeeded];
    CGFloat h = MIN(NBPopoverMaxHeight, all.fittingSize.height);
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, NBPopoverWidth, h)];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = all.fittingSize.height > NBPopoverMaxHeight;
    NSClipView *clip = [NSClipView new];
    clip.drawsBackground = NO;
    scroll.contentView = clip;
    scroll.documentView = all;
    [NSLayoutConstraint activateConstraints:@[
        [all.topAnchor constraintEqualToAnchor:clip.topAnchor],
        [all.leadingAnchor constraintEqualToAnchor:clip.leadingAnchor],
        [all.widthAnchor constraintEqualToConstant:NBPopoverWidth],
    ]];
    self.view = scroll;
    self.preferredContentSize = scroll.frame.size;
}
- (void)viewDidAppear {
    [super viewDidAppear];
    NSScrollView *scroll = (NSScrollView *)self.view;
    NSView *doc = scroll.documentView;
    if (!doc.flipped) [doc scrollPoint:NSMakePoint(0, NSMaxY(doc.bounds))];
}
- (void)showQuote:(NSButton *)b {
    NSTextView *page = nb_page_view();
    NSArray *g = highlight_groups(page.string);
    [_pop close];
    if (b.tag < 0 || b.tag >= (NSInteger)g.count) return;
    NSRange r = [g[(NSUInteger)b.tag] rangeValue];
    [nb_main_window() makeFirstResponder:page];
    page.selectedRange = NSMakeRange(r.location, 0);
    [page scrollRangeToVisible:r];
    [page showFindIndicatorForRange:r];
}
- (void)copyQuote:(NSButton *)b { [_pop close]; nb_post([NSString stringWithFormat:@"take-copy %ld", (long)b.tag]); }
- (void)sendQuote:(NSButton *)b { [_pop close]; nb_post([NSString stringWithFormat:@"take-send %ld", (long)b.tag]); }
@end

int32_t nb_lights_show(void) {
    NBLightsController *ctrl = [NBLightsController new];
    g_lights_popover = [NSPopover new];
    g_lights_popover.behavior = NSPopoverBehaviorTransient;
    g_lights_popover.appearance = [NSAppearance appearanceNamed:nb_is_dark() ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    g_lights_popover.contentViewController = ctrl;
    ctrl.pop = g_lights_popover;
    NSTextView *page = nb_page_view();
    NSView *headBtn = nb_margin_head_lights_button();
    if (headBtn && page) {
        NSRect inPage = [headBtn.superview convertRect:headBtn.frame toView:page];
        if (NSIntersectsRect(inPage, page.visibleRect)) {
            [g_lights_popover showRelativeToRect:headBtn.bounds ofView:headBtn preferredEdge:NSRectEdgeMaxY];
            return 0;
        }
    }
    NSRect scrollFrame = nb_scroll_view().frame;
    [g_lights_popover showRelativeToRect:NSMakeRect(NBPageColLeft + 120.0, NSMaxY(scrollFrame) - 1, 1, 1)
                                  ofView:nb_main_window().contentView
                           preferredEdge:NSRectEdgeMinY];
    return 0;
}
