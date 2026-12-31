// The only file that calls Apple's code: the page (NSTextView), a few shortcuts and the Trash.
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <objc/runtime.h>
#include <signal.h>
#include <unistd.h>
#include "bridge.h"

static int g_pipe[2] = {-1, -1};
static NSMutableArray<NSString *> *g_events;
static NSWindow *g_win;
static NSScrollView *g_scroll;
static NSTextView *g_page;
static bool g_loading, g_dark, g_mouse_down, g_programmatic, g_scroll_sel_queued;
static float g_top;
static CGFloat g_under = 88.0;
static NSArray<NSString *> *g_words;
static NSString *const kWord = @"notebook.word", *const kSoft = @"notebook.soft";
// 1 hides glyphs; 2 collapses a newline in the hidden first audio link to zero height.
static NSString *const kHide = @"notebook.hide";
static const CGFloat COL_LEFT = 136.0, COL_RIGHT = 28.0, MARGIN_GAP = 16.0, MARGIN_LEFT = 20.0;
static const CGFloat HEAD_TOP = 20.0, HEAD_H = 52.0, HEAD_GAP = 16.0;
// `==text==`, on one line.
static NSString *const kLight = @"==(?=[^=\\s])([^\\n]+?)(?<=[^=\\s])==(?!=)";
static NSString *const kLabel = @"^(\\[(?:\\d+:)?\\d+:\\d\\d\\]) (\\*\\*)([^*:\\n]+)(:\\*\\*)( ?)";
static NSString *const kTimeOnly = @"^(\\[(?:(\\d+):)?(\\d+):(\\d\\d)\\])( ?)";
static NSString *const kAudio = @"^\\[Audio[^\\]\\n]*\\]\\([^)\\n]+\\)";
static NSTextStorage *g_live;   // the note being written by voice
static NSUInteger g_at;         // where its next word goes
static NSString *g_title = @"", *g_meta = @"", *g_hint = @"";
static NSRange g_first_audio = { NSNotFound, 0 };
static int g_last_sel_x = -1, g_last_sel_y = -1;

static NSColor *ink_color(void) {
    return g_dark ? [NSColor colorWithSRGBRed:0xf3/255.0 green:0xf3/255.0 blue:0xf4/255.0 alpha:1.0]
                  : [NSColor colorWithSRGBRed:0x1c/255.0 green:0x1c/255.0 blue:0x1e/255.0 alpha:1.0];
}
static NSColor *mute_color(void) {
    return g_dark ? [NSColor colorWithSRGBRed:0xa6/255.0 green:0xa6/255.0 blue:0xac/255.0 alpha:1.0]
                  : [NSColor colorWithSRGBRed:0x63/255.0 green:0x63/255.0 blue:0x68/255.0 alpha:1.0];
}
static NSColor *hov_color(void) {
    return g_dark ? [NSColor colorWithWhite:1.0 alpha:0.06] : [NSColor colorWithWhite:0.0 alpha:0.045];
}
static NSColor *mark_color(void) {
    return [NSColor colorWithSRGBRed:1.0 green:205.0/255.0 blue:40.0/255.0 alpha:g_dark ? 0.30 : 0.45];
}
static NSColor *swatch_color(void) {
    return [NSColor colorWithSRGBRed:0xf0/255.0 green:0xc0/255.0 blue:0x2c/255.0 alpha:1.0];
}
static double hover_speed(void) { return nb_reduce() ? 0.0 : 0.08; }
static CGFloat top_inset(void) { return g_title.length ? HEAD_TOP + HEAD_H + HEAD_GAP : HEAD_TOP; }
static CGFloat bottom_inset(void) { return MAX(20.0, g_under); }

@interface MarginItem : NSObject
@property NSRange prefixRange;
@property NSRange nameRange;
@property NSRange timeRange;
@property NSString *name;
@property NSString *timeText;
@property NSString *seconds;
@property NSRect nameRect;
@property NSRect timeRect;
@end
@implementation MarginItem
@end
static NSMutableArray<MarginItem *> *g_margins;

static void update_head_lights(void);
static void layout_page_insets(void);
static void post_sel_if_changed(void);
static NSView *g_margin_view;

void nb_post(NSString *name) {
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
    p.minimumLineHeight = 25.0;
    return @{ NSFontAttributeName: base_font(), NSForegroundColorAttributeName: ink_color(), NSParagraphStyleAttributeName: p };
}

static void each(NSString *pattern, NSString *text, void (^use)(NSTextCheckingResult *)) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionAnchorsMatchLines error:nil];
    [re enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) { (void)f; (void)stop; use(m); }];
}

static NSRange first_audio_in(NSString *t) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:kAudio options:NSRegularExpressionAnchorsMatchLines error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:t options:0 range:NSMakeRange(0, t.length)];
    if (!m) return NSMakeRange(NSNotFound, 0);
    NSUInteger start = m.range.location, end = NSMaxRange(m.range);
    if (start == 0) {
        if (end < t.length && [t characterAtIndex:end] == '\n') end++;
        if (end < t.length && [t characterAtIndex:end] == '\n') end++;
    } else {
        if (end < t.length && [t characterAtIndex:end] == '\n') end++;
        else if (start > 0 && [t characterAtIndex:start - 1] == '\n') {
            start--;
            if (end == t.length && start > 0 && [t characterAtIndex:start - 1] == '\n') start--;
        }
    }
    return NSMakeRange(start, end - start);
}

static NSUInteger prefix_len_at(NSString *t, NSUInteger paraLoc) {
    if (paraLoc >= t.length) return 0;
    NSRange line = [t paragraphRangeForRange:NSMakeRange(paraLoc, 0)];
    NSRegularExpression *reL = [NSRegularExpression regularExpressionWithPattern:kLabel options:0 error:nil];
    NSTextCheckingResult *m = [reL firstMatchInString:t options:0 range:line];
    if (m) return m.range.length;
    NSRegularExpression *reT = [NSRegularExpression regularExpressionWithPattern:kTimeOnly options:0 error:nil];
    m = [reT firstMatchInString:t options:0 range:line];
    return m ? m.range.length : 0;
}

static NSUInteger first_visible_pos(NSString *t) {
    NSRange fa = first_audio_in(t);
    NSUInteger pos = (fa.location == 0) ? NSMaxRange(fa) : 0;
    if (pos < t.length) pos += prefix_len_at(t, pos);
    return MIN(pos, t.length);
}

// Light Markdown styling. It changes how the text looks, never the text.
static void style(NSTextStorage *ts) {
    NSString *t = ts.string;
    NSRange all = NSMakeRange(0, ts.length);
    NSColor *mute = mute_color();
    [ts beginEditing];
    [ts removeAttribute:NSLinkAttributeName range:all];
    [ts removeAttribute:kHide range:all];
    [ts removeAttribute:NSBackgroundColorAttributeName range:all];
    [ts addAttributes:base_style() range:all];
    each(@"^(#{1,6})[ \\t]+(.*)$", t, ^(NSTextCheckingResult *m) {
        CGFloat size = MAX(16, 24 - 2 * (CGFloat)[m rangeAtIndex:1].length);
        [ts addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:size weight:NSFontWeightSemibold] range:m.range];
        [ts addAttribute:NSForegroundColorAttributeName value:mute range:[m rangeAtIndex:1]];
    });
    each(@"\\*\\*[^*\\n]+\\*\\*", t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:16 weight:NSFontWeightSemibold] range:m.range];
    });
    each(@"^>.*$", t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:NSForegroundColorAttributeName value:mute range:m.range];
    });
    each(kLight, t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:kHide value:@1 range:NSMakeRange(m.range.location, 2)];
        [ts addAttribute:kHide value:@1 range:NSMakeRange(NSMaxRange(m.range) - 2, 2)];
        [ts addAttribute:NSBackgroundColorAttributeName value:mark_color() range:[m rangeAtIndex:1]];
    });
    NSFont *small = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
    // First audio link is hidden and takes no room; later ones show only their quiet middle.
    NSRange firstAudio = first_audio_in(t);
    __block bool sawAudio = false;
    each(@"^(\\[Audio(?: from |, )?)([^\\]\\n]+)(\\]\\([^)\\n]+\\))", t, ^(NSTextCheckingResult *m) {
        if (!sawAudio) {
            sawAudio = true;
            [ts addAttribute:NSLinkAttributeName value:@"0" range:m.range];
            if (firstAudio.location != NSNotFound) {
                for (NSUInteger i = firstAudio.location; i < NSMaxRange(firstAudio); i++) {
                    NSNumber *v = [t characterAtIndex:i] == '\n' ? @2 : @1;
                    [ts addAttribute:kHide value:v range:NSMakeRange(i, 1)];
                }
            }
        } else {
            [ts addAttribute:kHide value:@1 range:[m rangeAtIndex:1]];
            [ts addAttribute:kHide value:@1 range:[m rangeAtIndex:3]];
            [ts addAttributes:@{ NSLinkAttributeName: @"0", NSFontAttributeName: small, NSForegroundColorAttributeName: mute } range:[m rangeAtIndex:2]];
        }
    });
    each(@"^\\(Audio deleted\\)$", t, ^(NSTextCheckingResult *m) {
        [ts addAttributes:@{ NSFontAttributeName: small, NSForegroundColorAttributeName: mute } range:m.range];
    });
    // Speaker + time or time-only prefixes are hidden in the text and drawn in the margin.
    NSMutableArray<MarginItem *> *items = [NSMutableArray new];
    NSMutableIndexSet *labeled = [NSMutableIndexSet new];
    NSMutableParagraphStyle *tight = [base_style()[NSParagraphStyleAttributeName] mutableCopy];
    tight.paragraphSpacing = 14.0;
    each(kLabel, t, ^(NSTextCheckingResult *m) {
        NSRange tr = [m rangeAtIndex:1], nr = [m rangeAtIndex:3];
        NSString *tsStr = [t substringWithRange:NSMakeRange(tr.location + 1, tr.length - 2)];
        NSArray<NSString *> *p = [tsStr componentsSeparatedByString:@":"];
        int s = p.count == 3 ? p[0].intValue * 3600 + p[1].intValue * 60 + p[2].intValue : p[0].intValue * 60 + p[1].intValue;
        NSString *sec = [NSString stringWithFormat:@"%d", s];
        [ts addAttribute:kHide value:@1 range:m.range];
        [ts addAttribute:NSLinkAttributeName value:sec range:tr];
        [ts addAttribute:NSLinkAttributeName value:@"who" range:nr];
        NSRange para = [t paragraphRangeForRange:m.range];
        if (NSMaxRange(para) < t.length && [t characterAtIndex:NSMaxRange(para)] != '\n')
            [ts addAttribute:NSParagraphStyleAttributeName value:tight range:para];
        [labeled addIndex:m.range.location];
        MarginItem *it = [MarginItem new];
        it.prefixRange = m.range; it.nameRange = nr; it.timeRange = tr;
        it.name = [t substringWithRange:nr]; it.timeText = tsStr; it.seconds = sec;
        [items addObject:it];
    });
    each(kTimeOnly, t, ^(NSTextCheckingResult *m) {
        if ([labeled containsIndex:m.range.location]) return;
        NSRange tr = [m rangeAtIndex:1], h = [m rangeAtIndex:2];
        int s = (h.length ? [t substringWithRange:h].intValue * 3600 : 0) + [t substringWithRange:[m rangeAtIndex:3]].intValue * 60 + [t substringWithRange:[m rangeAtIndex:4]].intValue;
        NSString *sec = [NSString stringWithFormat:@"%d", s];
        [ts addAttribute:kHide value:@1 range:m.range];
        [ts addAttribute:NSLinkAttributeName value:sec range:tr];
        MarginItem *it = [MarginItem new];
        it.prefixRange = m.range; it.nameRange = NSMakeRange(NSNotFound, 0); it.timeRange = tr;
        it.name = @""; it.timeText = [t substringWithRange:NSMakeRange(tr.location + 1, tr.length - 2)]; it.seconds = sec;
        [items addObject:it];
    });
    [ts enumerateAttribute:kSoft inRange:all options:0 usingBlock:^(id v, NSRange r, BOOL *stop) {
        (void)stop;
        if (v) [ts addAttribute:NSForegroundColorAttributeName value:mute range:r];
    }];
    [ts endEditing];
    if (g_page && ts == g_page.textStorage) {
        g_first_audio = firstAudio;
        g_margins = items;
        update_head_lights();
        [g_margin_view setNeedsDisplay:YES];
        [g_page setNeedsDisplay:YES];
    }
}

static void style_page(void) {
    style(g_page.textStorage);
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
            [lm addTemporaryAttribute:NSBackgroundColorAttributeName value:[NSColor.systemOrangeColor colorWithAlphaComponent:0.4] forCharacterRange:r];
            from = NSMakeRange(NSMaxRange(r), t.length - NSMaxRange(r));
        }
    }
}

// The words in a range, without highlight marks.
static NSString *plain(NSString *t, NSRange r) {
    NSMutableString *s = [[t substringWithRange:r] mutableCopy];
    NSRange around = [t paragraphRangeForRange:r];
    NSMutableArray *marks = [NSMutableArray new];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:kLight options:0 error:nil];
    [re enumerateMatchesInString:t options:0 range:around usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
        (void)f; (void)stop;
        [marks addObject:[NSValue valueWithRange:NSMakeRange(m.range.location, 2)]];
        [marks addObject:[NSValue valueWithRange:NSMakeRange(NSMaxRange(m.range) - 2, 2)]];
    }];
    for (NSValue *v in marks.reverseObjectEnumerator) {
        NSRange cut = NSIntersectionRange(v.rangeValue, r);
        if (cut.length) [s deleteCharactersInRange:NSMakeRange(cut.location - r.location, cut.length)];
    }
    return s;
}

// A selection as clean Markdown: no times, and names only when more than one person speaks.
static NSString *clean(NSString *t, NSRange sel) {
    NSRegularExpression *label = [NSRegularExpression regularExpressionWithPattern:kLabel options:0 error:nil];
    NSRegularExpression *time = [NSRegularExpression regularExpressionWithPattern:@"^\\[(?:\\d+:)?\\d+:\\d\\d\\] ?" options:0 error:nil];
    NSMutableArray<NSArray *> *parts = [NSMutableArray new];
    NSMutableSet *names = [NSMutableSet new];
    __block bool spoken = false;
    [t enumerateSubstringsInRange:[t paragraphRangeForRange:sel] options:NSStringEnumerationByParagraphs usingBlock:^(NSString *line, NSRange r, NSRange e, BOOL *stop) {
        (void)e; (void)stop;
        NSRange whole = NSMakeRange(0, line.length);
        NSTextCheckingResult *m = [label firstMatchInString:line options:0 range:whole] ?: [time firstMatchInString:line options:0 range:whole];
        NSString *name = m.numberOfRanges > 3 ? [line substringWithRange:[m rangeAtIndex:3]] : @"";
        if (m) spoken = true;
        NSUInteger from = MAX(r.location + m.range.length, sel.location), to = MIN(NSMaxRange(r), NSMaxRange(sel));
        if (to <= from) return;
        NSString *said = [plain(t, NSMakeRange(from, to - from)) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!said.length || [said hasPrefix:@"[Audio"]) return;
        if (name.length) [names addObject:name];
        [parts addObject:@[ name, said ]];
    }];
    if (!spoken) return plain(t, sel);
    NSMutableArray *out = [NSMutableArray new];
    NSString *last = @"";
    for (NSArray *p in parts) {
        [out addObject:names.count > 1 && [p[0] length] && ![p[0] isEqual:last] ? [NSString stringWithFormat:@"**%@:** %@", p[0], p[1]] : p[1]];
        last = p[0];
    }
    return [out componentsJoinedByString:@"\n\n"];
}

// A quiet borderless button with a 0.08 s hover tint.
@interface HoverButton : NSButton
@property (nonatomic) CGFloat radius;
@property (nonatomic) BOOL hovered;
@property (nonatomic) NSTrackingArea *track;
@end
@implementation HoverButton
- (instancetype)initWithFrame:(NSRect)f {
    self = [super initWithFrame:f];
    self.bordered = NO;
    self.bezelStyle = NSBezelStyleShadowlessSquare;
    self.wantsLayer = YES;
    _radius = 6.0;
    self.layer.cornerRadius = _radius;
    self.layer.backgroundColor = NSColor.clearColor.CGColor;
    return self;
}
- (void)setRadius:(CGFloat)r { _radius = r; self.layer.cornerRadius = r; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_track) [self removeTrackingArea:_track];
    _track = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_track];
}
- (void)refreshTint:(BOOL)animate {
    NSColor *c = _hovered ? hov_color() : NSColor.clearColor;
    if (animate && hover_speed() > 0) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = hover_speed();
            self.layer.backgroundColor = c.CGColor;
        }];
    } else {
        self.layer.backgroundColor = c.CGColor;
    }
}
- (void)mouseEntered:(NSEvent *)e { (void)e; _hovered = YES; [self refreshTint:YES]; }
- (void)mouseExited:(NSEvent *)e { (void)e; _hovered = NO; [self refreshTint:YES]; }
@end

// The note's heading inside the text view, scrolling with the text.
@interface NotebookHead : NSView
@property HoverButton *titleBtn;
@property NSTextField *metaLabel;
@property HoverButton *lightsBtn;
@property NSView *swatch;
@property NSTextField *lightsLabel;
@property HoverButton *moreBtn;
@end
@implementation NotebookHead
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithFrame:(NSRect)f {
    self = [super initWithFrame:f];
    _titleBtn = [[HoverButton alloc] initWithFrame:NSZeroRect];
    _titleBtn.alignment = NSTextAlignmentLeft;
    _titleBtn.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleBtn.target = self;
    _titleBtn.action = @selector(onRename:);
    _titleBtn.accessibilityLabel = @"Rename note";
    [self addSubview:_titleBtn];

    _metaLabel = [NSTextField labelWithString:@""];
    _metaLabel.font = [NSFont systemFontOfSize:12];
    _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_metaLabel];

    _lightsBtn = [[HoverButton alloc] initWithFrame:NSZeroRect];
    _lightsBtn.title = @"";
    _lightsBtn.target = self;
    _lightsBtn.action = @selector(onLights:);
    _lightsBtn.accessibilityLabel = @"Highlights";
    _swatch = [[NSView alloc] initWithFrame:NSMakeRect(6, 8, 8, 8)];
    _swatch.wantsLayer = YES;
    _swatch.layer.cornerRadius = 2.0;
    _swatch.layer.backgroundColor = swatch_color().CGColor;
    [_lightsBtn addSubview:_swatch];
    _lightsLabel = [NSTextField labelWithString:@""];
    _lightsLabel.font = [NSFont systemFontOfSize:12];
    [_lightsBtn addSubview:_lightsLabel];
    [self addSubview:_lightsBtn];

    _moreBtn = [[HoverButton alloc] initWithFrame:NSZeroRect];
    _moreBtn.title = @"";
    _moreBtn.image = [NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:@"More for this note"];
    _moreBtn.imagePosition = NSImageOnly;
    _moreBtn.target = self;
    _moreBtn.action = @selector(onMore:);
    _moreBtn.accessibilityLabel = @"More for this note";
    _moreBtn.toolTip = @"More for this note";
    [self addSubview:_moreBtn];
    [self refreshTheme];
    return self;
}
- (void)refreshTheme {
    NSFont *tf = [NSFont systemFontOfSize:20 weight:NSFontWeightBold];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleBtn.attributedTitle = [[NSAttributedString alloc] initWithString:g_title ?: @"" attributes:@{ NSFontAttributeName: tf, NSForegroundColorAttributeName: ink_color(), NSParagraphStyleAttributeName: ps }];
    _metaLabel.textColor = mute_color();
    _lightsLabel.textColor = mute_color();
    _moreBtn.contentTintColor = mute_color();
    [_titleBtn refreshTint:NO];
    [_lightsBtn refreshTint:NO];
    [_moreBtn refreshTint:NO];
}
- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat moreW = 32.0, moreH = 28.0;
    _moreBtn.frame = NSMakeRect(MAX(0, w - moreW), 0, moreW, moreH);

    CGFloat maxTitleW = MAX(0, w - moreW - 8.0);
    CGFloat tw = MIN(maxTitleW, ceil([_titleBtn.attributedTitle size].width) + 4.0);
    _titleBtn.frame = NSMakeRect(0, 0, tw, 26.0);

    CGFloat metaY = 28.0;
    CGFloat metaW = _metaLabel.stringValue.length ? ceil(_metaLabel.fittingSize.width) : 0.0;
    CGFloat lightsW = 0.0;
    if (!_lightsBtn.hidden) {
        CGFloat lw = ceil([_lightsLabel.stringValue sizeWithAttributes:@{ NSFontAttributeName: _lightsLabel.font }].width) + 2.0;
        lightsW = 6.0 + 8.0 + 5.0 + lw + 6.0;
    }
    CGFloat availMeta = MAX(0, w - (lightsW > 0 ? lightsW + 6.0 : 0.0));
    metaW = MIN(metaW, availMeta);
    _metaLabel.frame = NSMakeRect(0, metaY + 4.0, metaW, 16.0);
    if (!_lightsBtn.hidden) {
        CGFloat lx = metaW > 0 ? metaW + 6.0 : -6.0;
        _lightsBtn.frame = NSMakeRect(lx, metaY, lightsW, 24.0);
        _swatch.frame = NSMakeRect(6.0, 8.0, 8.0, 8.0);
        _lightsLabel.frame = NSMakeRect(19.0, 4.0, lightsW - 25.0, 16.0);
    }
}
- (void)onRename:(id)s { (void)s; nb_post(@"rename"); }
- (void)onLights:(id)s { (void)s; nb_post(@"lights"); }
- (void)onMore:(id)s { (void)s; nb_post(@"more"); }
@end
static NotebookHead *g_head;

@interface PassView : NSView
@end
@implementation PassView
- (NSView *)hitTest:(NSPoint)p { (void)p; return nil; }
@end
static PassView *g_margin_hov;

// Draws speaker names, times in the margin, and the empty-note hint above the layer-backed text view.
@interface MarginOverlay : PassView
@end
static void update_margin_rects(void);
// Covers only what is in view and a bit around it: a layer as tall as a long transcript takes hundreds of megabytes.
static void place_margin(bool force) {
    if (!g_margin_view) return;
    NSRect all = g_page.bounds, see = NSIntersectionRect(g_page.visibleRect, all);
    if (!force && NSContainsRect(g_margin_view.frame, see)) return;
    NSRect f = NSIntersectionRect(NSInsetRect(see, 0, -400), all);
    g_margin_view.frame = f;
    g_margin_view.bounds = f; // so drawing keeps using the page's own points
    [g_margin_view setNeedsDisplay:YES];
}
@implementation MarginOverlay
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    if (!g_page) return;
    if (g_hint.length && g_page.string.length == 0 && g_page.editable) {
        NSMutableDictionary *a = [base_style() mutableCopy];
        a[NSForegroundColorAttributeName] = mute_color();
        NSPoint o = g_page.textContainerOrigin;
        [g_hint drawInRect:NSMakeRect(o.x, o.y, g_page.textContainer.containerSize.width, 30.0) withAttributes:a];
    }
    if (!g_margins.count || !g_page.string.length) return;
    update_margin_rects();
    CGFloat right = COL_LEFT - MARGIN_GAP, maxW = right - MARGIN_LEFT;
    NSMutableParagraphStyle *rp = [NSMutableParagraphStyle new];
    rp.alignment = NSTextAlignmentRight;
    rp.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *nameAttrs = @{ NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSForegroundColorAttributeName: ink_color(), NSParagraphStyleAttributeName: rp };
    NSDictionary *timeAttrs = @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular], NSForegroundColorAttributeName: mute_color(), NSParagraphStyleAttributeName: rp };
    for (MarginItem *it in g_margins) {
        if (NSMaxY(it.timeRect) < NSMinY(dirtyRect) - 4 || NSMinY(it.name.length ? it.nameRect : it.timeRect) > NSMaxY(dirtyRect) + 4) continue;
        if (it.name.length) {
            [it.name drawInRect:NSMakeRect(right - maxW, it.nameRect.origin.y + 1.0, maxW, 18.0) withAttributes:nameAttrs];
            [it.timeText drawInRect:NSMakeRect(right - maxW, it.timeRect.origin.y + 1.0, maxW, 16.0) withAttributes:timeAttrs];
        } else {
            [it.timeText drawInRect:NSMakeRect(right - maxW, it.timeRect.origin.y + 1.0, maxW, 16.0) withAttributes:timeAttrs];
        }
    }
}
@end

static void update_head_lights(void) {
    if (!g_head) return;
    int n = nb_light_count();
    g_head.lightsBtn.hidden = n <= 0;
    if (n > 0) g_head.lightsLabel.stringValue = n == 1 ? @"1 highlight" : [NSString stringWithFormat:@"%d highlights", n];
    g_head.needsLayout = YES;
}

static void update_margin_rects(void) {
    if (!g_page || !g_margins.count) return;
    NSLayoutManager *lm = g_page.layoutManager;
    NSTextStorage *ts = g_page.textStorage;
    if (!ts.length) return;
    NSPoint orig = g_page.textContainerOrigin;
    CGFloat right = COL_LEFT - MARGIN_GAP;
    CGFloat maxW = right - MARGIN_LEFT;
    NSDictionary *nameAttrs = @{ NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold] };
    NSDictionary *timeAttrs = @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular] };
    for (MarginItem *it in g_margins) {
        NSUInteger idx = NSMaxRange(it.prefixRange);
        while (idx < ts.length && [ts.string characterAtIndex:idx] != '\n' && [[ts attribute:kHide atIndex:idx effectiveRange:NULL] intValue] != 0) idx++;
        NSUInteger g = [lm glyphIndexForCharacterAtIndex:MIN(idx, ts.length - 1)];
        NSRect lr = [lm lineFragmentRectForGlyphAtIndex:g effectiveRange:NULL];
        CGFloat y = orig.y + lr.origin.y;
        CGFloat tw = MIN(maxW, ceil([it.timeText sizeWithAttributes:timeAttrs].width));
        if (it.name.length) {
            CGFloat nw = MIN(maxW, ceil([it.name sizeWithAttributes:nameAttrs].width));
            it.nameRect = NSMakeRect(right - nw - 6.0, y + 5.0, nw + 12.0, 20.0);
            it.timeRect = NSMakeRect(right - tw - 5.0, y + 23.0, tw + 10.0, 18.0);
        } else {
            it.nameRect = NSZeroRect;
            it.timeRect = NSMakeRect(right - tw - 5.0, y + 7.0, tw + 10.0, 18.0);
        }
    }
}

static void layout_page_insets(void) {
    if (!g_page) return;
    CGFloat top = top_inset(), bot = bottom_inset();
    g_page.textContainerInset = NSMakeSize(0, (top + bot) / 2.0);
    CGFloat w = g_page.bounds.size.width;
    g_page.textContainer.containerSize = NSMakeSize(MAX(100.0, w - COL_LEFT - COL_RIGHT), CGFLOAT_MAX);
    if (g_head) {
        g_head.hidden = g_title.length == 0;
        g_head.frame = NSMakeRect(COL_LEFT, HEAD_TOP, MAX(100.0, w - COL_LEFT - COL_RIGHT), HEAD_H);
        g_head.needsLayout = YES;
    }
    [g_page.layoutManager ensureLayoutForTextContainer:g_page.textContainer];
    place_margin(true);
    [g_page setNeedsDisplay:YES];
}

// Copying gives other apps the clean text. Pasting back into a note keeps times and names.
static NSPasteboardType const kRaw = @"local.voice-notebook.text";
@interface NotebookText : NSTextView
@property (nonatomic) NSTrackingArea *marginTrack;
@property (nonatomic) NSInteger hovIdx;
@property (nonatomic) int hovKind; // 0 none, 1 name, 2 time
@end
@implementation NotebookText
- (NSPoint)textContainerOrigin { return NSMakePoint(COL_LEFT, top_inset()); }
- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    CGFloat cw = MAX(100.0, newSize.width - COL_LEFT - COL_RIGHT);
    if (fabs(self.textContainer.containerSize.width - cw) > 0.5)
        self.textContainer.containerSize = NSMakeSize(cw, CGFLOAT_MAX);
    if (g_head) g_head.frame = NSMakeRect(COL_LEFT, HEAD_TOP, cw, HEAD_H);
    place_margin(true);
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_marginTrack) [self removeTrackingArea:_marginTrack];
    _marginTrack = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_marginTrack];
}
- (void)setMarginHover:(NSInteger)idx kind:(int)kind rect:(NSRect)r {
    if (idx == _hovIdx && kind == _hovKind) return;
    _hovIdx = idx; _hovKind = kind;
    if (!g_margin_hov) return;
    if (kind == 0) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = hover_speed();
            g_margin_hov.animator.alphaValue = 0.0;
        }];
    } else {
        g_margin_hov.frame = r;
        g_margin_hov.layer.backgroundColor = hov_color().CGColor;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = hover_speed();
            g_margin_hov.animator.alphaValue = 1.0;
        }];
    }
}
- (void)mouseMoved:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (p.x < COL_LEFT && g_margins.count) {
        update_margin_rects();
        for (NSUInteger i = 0; i < g_margins.count; i++) {
            MarginItem *it = g_margins[i];
            if (it.name.length && NSPointInRect(p, it.nameRect)) {
                [self setMarginHover:(NSInteger)i kind:1 rect:it.nameRect];
                [NSCursor.pointingHandCursor set];
                return;
            }
            if (NSPointInRect(p, it.timeRect)) {
                [self setMarginHover:(NSInteger)i kind:2 rect:it.timeRect];
                [NSCursor.pointingHandCursor set];
                return;
            }
        }
    }
    [self setMarginHover:-1 kind:0 rect:NSZeroRect];
    [super mouseMoved:e];
}
- (void)mouseExited:(NSEvent *)e {
    [self setMarginHover:-1 kind:0 rect:NSZeroRect];
    [super mouseExited:e];
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (p.x < COL_LEFT && g_margins.count) {
        update_margin_rects();
        for (MarginItem *it in g_margins) {
            if (it.name.length && NSPointInRect(p, it.nameRect)) {
                [self.delegate textView:self clickedOnLink:@"who" atIndex:it.nameRange.location];
                return;
            }
            if (NSPointInRect(p, it.timeRect)) {
                [self.delegate textView:self clickedOnLink:it.seconds atIndex:it.timeRange.location];
                return;
            }
        }
    }
    if (p.x < COL_LEFT && p.y >= top_inset()) {
        // Click left of the words puts the cursor at their start.
        NSUInteger idx = [self characterIndexForInsertionAtPoint:NSMakePoint(COL_LEFT + 1.0, p.y)];
        if (idx <= self.string.length) {
            NSRange para = [self.string paragraphRangeForRange:NSMakeRange(MIN(idx, self.string.length), 0)];
            NSUInteger body = para.location + prefix_len_at(self.string, para.location);
            if (g_first_audio.location == 0 && body < NSMaxRange(g_first_audio)) body = first_visible_pos(self.string);
            [self.window makeFirstResponder:self];
            self.selectedRange = NSMakeRange(MIN(body, self.string.length), 0);
            post_sel_if_changed();
            return;
        }
    }
    g_mouse_down = true;
    [super mouseDown:e];
    g_mouse_down = false;
    post_sel_if_changed();
}
- (void)copy:(id)sender {
    (void)sender;
    NSRange r = self.selectedRange;
    if (!r.length) return;
    NSPasteboard *p = NSPasteboard.generalPasteboard;
    [p clearContents];
    [p setString:clean(self.string, r) forType:NSPasteboardTypeString];
    [p setString:[self.string substringWithRange:r] forType:kRaw];
}
- (void)cut:(id)sender {
    if (!self.selectedRange.length) return;
    [self copy:sender];
    [self insertText:@"" replacementRange:self.selectedRange];
}
- (void)paste:(id)sender {
    NSString *raw = [NSPasteboard.generalPasteboard stringForType:kRaw];
    if (raw) [self insertText:raw replacementRange:self.selectedRange]; else [super paste:sender];
}
@end

// Draws highlights with rounded corners and a subtle vertical breathing room.
@interface NotebookLayout : NSLayoutManager
@end
@implementation NotebookLayout
- (void)fillBackgroundRectArray:(const NSRect *)rects count:(NSUInteger)n forCharacterRange:(NSRange)r color:(NSColor *)c {
    (void)r;
    [c setFill];
    for (NSUInteger i = 0; i < n; i++) {
        NSRect q = rects[i];
        if (q.size.width <= 0 || q.size.height <= 0) continue;
        if (q.size.height >= 22.0) { q.origin.y += 4.0; q.size.height -= 4.5; }
        [[NSBezierPath bezierPathWithRoundedRect:q xRadius:3.0 yRadius:3.0] fill];
    }
}
@end

// Changes text as if typed, so it can be undone.
static void swap(NSRange r, NSString *with) {
    g_programmatic = true;
    bool ok = [g_page shouldChangeTextInRange:r replacementString:with];
    g_programmatic = false;
    if (!ok) return;
    [g_page.textStorage replaceCharactersInRange:r withString:with];
    [g_page didChangeText];
}

static NSString *tidy(NSString *name) {
    NSCharacterSet *no = [NSCharacterSet characterSetWithCharactersInString:@"*:\n\t"];
    return [[[name componentsSeparatedByCharactersInSet:no] componentsJoinedByString:@""] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

static void rename_all(NSString *old, NSString *name) {
    name = tidy(name);
    if (!name.length || [name isEqual:old]) return;
    NSMutableArray *at = [NSMutableArray new];
    each(kLabel, g_page.string, ^(NSTextCheckingResult *m) { if ([[g_page.string substringWithRange:[m rangeAtIndex:3]] isEqual:old]) [at addObject:[NSValue valueWithRange:[m rangeAtIndex:3]]]; });
    for (NSValue *v in at.reverseObjectEnumerator) swap(v.rangeValue, name);
    if (g_page.textStorage == g_live) nb_post([NSString stringWithFormat:@"named %@\t%@", old, name]);
}

static NSArray<NSString *> *speakers(void) {
    NSMutableOrderedSet *s = [NSMutableOrderedSet new];
    each(kLabel, g_page.string, ^(NSTextCheckingResult *m) { [s addObject:[g_page.string substringWithRange:[m rangeAtIndex:3]]]; });
    return s.array;
}

// The label of the paragraph at a position.
static NSRange name_at(NSUInteger at) {
    __block NSRange hit = NSMakeRange(NSNotFound, 0);
    NSRange line = [g_page.string paragraphRangeForRange:NSMakeRange(MIN(at, g_page.string.length), 0)];
    each(kLabel, g_page.string, ^(NSTextCheckingResult *m) { if (NSLocationInRange(m.range.location, line)) hit = [m rangeAtIndex:3]; });
    return hit;
}

static void rename_one(NSUInteger at, NSString *name) {
    NSRange r = name_at(at);
    if (r.location != NSNotFound && tidy(name).length) swap(r, tidy(name));
}

// Opens from a name in the margin.
@interface Naming : NSViewController <NSTextFieldDelegate>
@property NSString *old;
@property NSUInteger at;
@property NSTextField *field;
@property (weak) NSPopover *pop;
@end
@implementation Naming
static NSTextField *small_text(NSString *s) {
    NSTextField *l = [NSTextField labelWithString:s];
    l.font = [NSFont systemFontOfSize:11];
    l.textColor = NSColor.secondaryLabelColor;
    return l;
}
- (void)loadView {
    _field = [NSTextField textFieldWithString:_old];
    _field.target = self;
    _field.action = @selector(all:);
    _field.accessibilityLabel = @"Speaker's name";
    ((NSTextFieldCell *)_field.cell).sendsActionOnEndEditing = NO;
    NSMutableArray *rows = [@[ small_text(@"Name everywhere in this note. Press Return."), _field, small_text(@"Or change only this passage to:") ] mutableCopy];
    NSUInteger n = 1;
    for (NSString *s in speakers()) {
        while ([s isEqual:[NSString stringWithFormat:@"Speaker %lu", (unsigned long)n]]) n++;
        if ([s isEqual:_old]) continue;
        [rows addObject:[NSButton buttonWithTitle:s target:self action:@selector(one:)]];
    }
    while ([speakers() containsObject:[NSString stringWithFormat:@"Speaker %lu", (unsigned long)n]]) n++;
    [rows addObject:[NSButton buttonWithTitle:[NSString stringWithFormat:@"Speaker %lu", (unsigned long)n] target:self action:@selector(one:)]];
    NSStackView *v = [NSStackView stackViewWithViews:rows];
    v.orientation = NSUserInterfaceLayoutOrientationVertical;
    v.alignment = NSLayoutAttributeLeading;
    v.spacing = 7;
    v.edgeInsets = NSEdgeInsetsMake(12, 14, 12, 14);
    [_field.widthAnchor constraintEqualToConstant:250].active = YES;
    self.view = v;
}
- (void)all:(id)s { (void)s; NSString *name = _field.stringValue; [_pop close]; rename_all(_old, name); }
- (void)one:(NSButton *)b { [_pop close]; rename_one(_at, b.title); }
@end

static NSPopover *g_naming;
static void ask_name(NSUInteger at) {
    NSRange r = name_at(at);
    if (r.location == NSNotFound) return;
    Naming *n = [Naming new];
    n.old = [g_page.string substringWithRange:r];
    n.at = at;
    g_naming = [NSPopover new];
    g_naming.behavior = NSPopoverBehaviorSemitransient;
    g_naming.contentViewController = n;
    n.pop = g_naming;
    update_margin_rects();
    NSRect box = NSZeroRect;
    for (MarginItem *it in g_margins) {
        if (it.nameRange.location == r.location) { box = it.nameRect; break; }
    }
    if (NSIsEmptyRect(box)) {
        NSRange g = [g_page.layoutManager glyphRangeForCharacterRange:r actualCharacterRange:NULL];
        box = NSOffsetRect([g_page.layoutManager boundingRectForGlyphRange:g inTextContainer:g_page.textContainer], g_page.textContainerOrigin.x, g_page.textContainerOrigin.y);
    }
    [g_naming showRelativeToRect:box ofView:g_page preferredEdge:NSRectEdgeMaxY];
    [n.field.window makeFirstResponder:n.field];
    [n.field selectText:nil];
}

// ---- Highlights

static void change(NSRange r, NSAttributedString *with);

// Where a paragraph's own words begin: after a time, a name, a heading mark or a bullet.
static NSRange body_of(NSString *t, NSRange para) {
    NSRegularExpression *lead = [NSRegularExpression regularExpressionWithPattern:@"^(?:\\[(?:\\d+:)?\\d+:\\d\\d\\] ?(?:\\*\\*[^*:\\n]+:\\*\\* ?)?|#{1,6}[ \\t]+|>[ \\t]*|[-*+][ \\t]+|\\d+\\.[ \\t]+)" options:0 error:nil];
    NSString *line = [t substringWithRange:para];
    NSUInteger n = [line stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet].length;
    if ([line hasPrefix:@"[Audio"] || [line hasPrefix:@"(Audio deleted)"]) return NSMakeRange(para.location, 0);
    NSUInteger skip = [lead firstMatchInString:line options:0 range:NSMakeRange(0, n)].range.length;
    return NSMakeRange(para.location + skip, n - skip);
}

// The highlighted words in a range, without their marks.
static NSArray<NSValue *> *lights(NSString *t, NSRange in) {
    NSMutableArray *a = [NSMutableArray new];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:kLight options:0 error:nil];
    [re enumerateMatchesInString:t options:0 range:in usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) { (void)f; (void)stop; [a addObject:[NSValue valueWithRange:[m rangeAtIndex:1]]]; }];
    return a;
}

static NSRange trimmed(NSString *t, NSRange r) {
    NSCharacterSet *w = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    while (r.length && [w characterIsMember:[t characterAtIndex:r.location]]) { r.location++; r.length--; }
    while (r.length && [w characterIsMember:[t characterAtIndex:NSMaxRange(r) - 1]]) r.length--;
    return r;
}

// Edits marks. By hand it can be undone; from the floating box it must not move the cursor.
static void put_marks(NSTextStorage *ts, NSArray<NSArray *> *edits, bool by_hand) {
    NSArray *order = [edits sortedArrayUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        NSRange x = [a[0] rangeValue], y = [b[0] rangeValue];
        if (x.location != y.location) return x.location > y.location ? NSOrderedAscending : NSOrderedDescending;
        return x.length > y.length ? NSOrderedAscending : x.length < y.length ? NSOrderedDescending : NSOrderedSame;
    }];
    for (NSArray *e in order) {
        if (by_hand) swap([e[0] rangeValue], e[1]);
        else if (ts == g_live) change([e[0] rangeValue], [[NSAttributedString alloc] initWithString:e[1] attributes:base_style()]);
    }
}

static void light_up(NSTextStorage *ts, NSRange sel, bool by_hand) {
    NSString *t = [ts.string copy];
    NSMutableArray *edits = [NSMutableArray new];
    [t enumerateSubstringsInRange:[t paragraphRangeForRange:sel] options:NSStringEnumerationByParagraphs usingBlock:^(NSString *line, NSRange para, NSRange e, BOOL *stop) {
        (void)line; (void)e; (void)stop;
        NSRange r = trimmed(t, NSIntersectionRange(sel, body_of(t, para)));
        if (!r.length) return;
        // Join with highlights it touches, or that only a space separates.
        for (NSValue *v in lights(t, para)) {
            NSRange old = v.rangeValue;
            NSUInteger a = old.location - 2, z = NSMaxRange(old) + 2;
            NSUInteger lo = MIN(r.location, a), hi = MAX(NSMaxRange(r), z);
            bool apart = z < r.location ? trimmed(t, NSMakeRange(z, r.location - z)).length > 0 : NSMaxRange(r) < a && trimmed(t, NSMakeRange(NSMaxRange(r), a - NSMaxRange(r))).length > 0;
            if (apart) continue;
            NSUInteger from = lo == a ? old.location : r.location, to = hi == z ? NSMaxRange(old) : NSMaxRange(r);
            r = NSMakeRange(from, to - from);
            [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(a, 2)], @"" ]];
            [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(z - 2, 2)], @"" ]];
        }
        [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(r.location, 0)], @"==" ]];
        [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(NSMaxRange(r), 0)], @"==" ]];
    }];
    put_marks(ts, edits, by_hand);
}

// Highlights in reading order. One that runs on into the next paragraph counts once.
static NSArray<NSValue *> *groups(NSString *t) {
    NSMutableArray *out = [NSMutableArray new];
    NSRegularExpression *join = [NSRegularExpression regularExpressionWithPattern:@"^==\\s*\\n\\s*(?:\\[(?:\\d+:)?\\d+:\\d\\d\\] ?(?:\\*\\*[^*:\\n]+:\\*\\* ?)?)?==$" options:0 error:nil];
    for (NSValue *v in lights(t, NSMakeRange(0, t.length))) {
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

// The highlight under the cursor or touched by the selection, or -1.
static NSInteger light_at(NSRange sel) {
    NSArray *g = groups(g_page.string);
    for (NSUInteger i = 0; i < g.count; i++) {
        NSRange r = [g[i] rangeValue];
        if (sel.location <= NSMaxRange(r) + 2 && NSMaxRange(sel) + 2 >= r.location) return (NSInteger)i;
    }
    return -1;
}

static int g_sel;
int32_t nb_sel(void) {
    NSRange r = g_page.selectedRange;
    if (!g_page.editable) return 0;
    if (light_at(r) >= 0) return 2;
    return r.length > 0;
}

int32_t nb_light(uint32_t on) {
    NSRange sel = g_page.selectedRange;
    if (on) {
        if (!sel.length) return -1;
        light_up(g_page.textStorage, sel, true);
        g_page.selectedRange = NSMakeRange(MIN(NSMaxRange(sel), g_page.string.length), 0);
        return 0;
    }
    NSInteger i = light_at(sel);
    if (i < 0) return -1;
    NSMutableArray *edits = [NSMutableArray new];
    for (NSValue *v in lights(g_page.string, [g_page.string paragraphRangeForRange:[groups(g_page.string)[(NSUInteger)i] rangeValue]])) {
        NSRange r = v.rangeValue;
        if (!NSIntersectionRange(r, [groups(g_page.string)[(NSUInteger)i] rangeValue]).length) continue;
        [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(r.location - 2, 2)], @"" ]];
        [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(NSMaxRange(r), 2)], @"" ]];
    }
    put_marks(g_page.textStorage, edits, true);
    return 0;
}
int32_t nb_light_count(void) { return (int32_t)groups(g_page.string ?: @"").count; }

static NSString *g_parts;
static NSArray<NSArray<NSString *> *> *parts_in(NSString *t, NSRange sel) {
    NSMutableArray *a = [NSMutableArray new];
    NSRegularExpression *label = [NSRegularExpression regularExpressionWithPattern:@"^\\[((?:\\d+:)?\\d+:\\d\\d)\\](?: \\*\\*([^*:\\n]+):\\*\\*)?" options:0 error:nil];
    [t enumerateSubstringsInRange:[t paragraphRangeForRange:sel] options:NSStringEnumerationByParagraphs usingBlock:^(NSString *line, NSRange para, NSRange e, BOOL *stop) {
        (void)e; (void)stop;
        NSRange r = NSIntersectionRange(sel, body_of(t, para));
        if (!r.length) return;
        NSString *said = [plain(t, r) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!said.length) return;
        NSTextCheckingResult *m = [label firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
        NSString *time = m ? [line substringWithRange:[m rangeAtIndex:1]] : @"", *name = m && [m rangeAtIndex:2].length ? [line substringWithRange:[m rangeAtIndex:2]] : @"";
        [a addObject:@[ name, time, said ]];
    }];
    return a;
}
int64_t nb_parts(int32_t which) {
    NSArray *g = groups(g_page.string);
    NSRange r = g_page.selectedRange;
    if (which < 0 && !r.length) which = (int32_t)light_at(r);
    if (which >= (int32_t)g.count) return -1;
    if (which >= 0) r = [g[(NSUInteger)which] rangeValue];
    if (!r.length) return -1;
    NSMutableString *s = [NSMutableString new];
    for (NSArray *p in parts_in(g_page.string, r)) [s appendFormat:@"%@\x1f%@\x1f%@\x1e", p[0], p[1], p[2]];
    g_parts = s;
    return (int64_t)[s lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
}
int64_t nb_parts_get(uint8_t *buf, size_t len) { return give(g_parts ?: @"", buf, len); }
int32_t nb_clip(const uint8_t *s, size_t n) {
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) { fprintf(stderr, "clipboard: %s\n", [take(s, n) stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"].UTF8String); return 0; } // a test must not touch the real one
    [NSPasteboard.generalPasteboard clearContents];
    return [NSPasteboard.generalPasteboard setString:take(s, n) forType:NSPasteboardTypeString] ? 0 : -1;
}

// One highlight row with a quiet hover tint and two icon actions.
@interface LightRow : NSView
@property (nonatomic) BOOL hovered;
@property (nonatomic) NSTrackingArea *track;
@property (nonatomic) NSUInteger index;
@property (nonatomic, copy) void (^onShow)(NSUInteger);
@end
@implementation LightRow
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
    _track = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_track];
}
- (void)mouseEntered:(NSEvent *)e {
    (void)e; _hovered = YES;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = hover_speed();
        self.layer.backgroundColor = hov_color().CGColor;
    }];
}
- (void)mouseExited:(NSEvent *)e {
    (void)e; _hovered = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = hover_speed();
        self.layer.backgroundColor = NSColor.clearColor.CGColor;
    }];
}
@end

// The list of this note's highlights.
@interface Lights : NSViewController
@property (weak) NSPopover *pop;
@end
static NSPopover *g_lights;
@implementation Lights
static HoverButton *icon_btn(NSString *sym, NSString *tip, NSInteger tag, id target, SEL action) {
    HoverButton *b = [[HoverButton alloc] initWithFrame:NSMakeRect(0, 0, 32, 28)];
    b.title = @"";
    b.image = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:tip];
    b.imagePosition = NSImageOnly;
    b.contentTintColor = mute_color();
    b.toolTip = tip;
    b.accessibilityLabel = tip;
    b.tag = tag;
    b.target = target;
    b.action = action;
    [b.widthAnchor constraintEqualToConstant:32].active = YES;
    [b.heightAnchor constraintEqualToConstant:28].active = YES;
    return b;
}
- (void)loadView {
    NSString *t = g_page.string;
    NSMutableArray *rows = [NSMutableArray new];
    NSUInteger i = 0;
    const CGFloat W = 480.0, textW = 376.0;
    for (NSValue *v in groups(t)) {
        NSArray<NSArray<NSString *> *> *parts = parts_in(t, v.rangeValue);
        NSMutableArray *said = [NSMutableArray new];
        for (NSArray *p in parts) [said addObject:p[2]];
        NSTextField *words = [NSTextField wrappingLabelWithString:[said componentsJoinedByString:@" "]];
        words.font = [NSFont systemFontOfSize:14];
        words.textColor = ink_color();
        words.maximumNumberOfLines = 3;
        words.cell.truncatesLastVisibleLine = YES;
        words.selectable = NO;
        words.preferredMaxLayoutWidth = textW;
        [words.widthAnchor constraintEqualToConstant:textW].active = YES;
        NSString *who = parts.count ? [[@[ parts[0][0], parts[0][1] ] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@", "] : @"";
        NSTextField *by = [NSTextField labelWithString:who.length ? who : @"Your note"];
        by.font = [NSFont systemFontOfSize:12];
        by.textColor = mute_color();

        NSStackView *textCol = [NSStackView stackViewWithViews:@[ words, by ]];
        textCol.orientation = NSUserInterfaceLayoutOrientationVertical;
        textCol.alignment = NSLayoutAttributeLeading;
        textCol.spacing = 2;

        // Invisible accessible button over the quote area so clicking it jumps to the highlight.
        NSButton *showBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(showQuote:)];
        showBtn.bordered = NO;
        showBtn.transparent = YES;
        showBtn.tag = (NSInteger)i;
        showBtn.toolTip = @"Show in the note";
        showBtn.accessibilityLabel = @"Show in the note";
        showBtn.translatesAutoresizingMaskIntoConstraints = NO;
        NSView *textWrap = [NSView new];
        textCol.translatesAutoresizingMaskIntoConstraints = NO;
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
            [showBtn.trailingAnchor constraintEqualToAnchor:textWrap.trailingAnchor]
        ]];

        HoverButton *copyBtn = icon_btn(@"doc.on.doc", @"Copy as a quote", (NSInteger)i, self, @selector(copyQuote:));
        HoverButton *sendBtn = icon_btn(@"square.and.arrow.up", @"Send to Inspiration", (NSInteger)i, self, @selector(sendQuote:));

        NSStackView *inner = [NSStackView stackViewWithViews:@[ textWrap, copyBtn, sendBtn ]];
        inner.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        inner.alignment = NSLayoutAttributeTop;
        inner.spacing = 4;
        inner.edgeInsets = NSEdgeInsetsMake(8, 10, 8, 6);
        inner.translatesAutoresizingMaskIntoConstraints = NO;

        LightRow *row = [LightRow new];
        row.index = i;
        [row addSubview:inner];
        [NSLayoutConstraint activateConstraints:@[
            [inner.topAnchor constraintEqualToAnchor:row.topAnchor],
            [inner.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
            [inner.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
            [inner.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
            [row.widthAnchor constraintEqualToConstant:W - 12.0]
        ]];
        [rows addObject:row];
        i++;
    }
    if (!rows.count) {
        NSTextField *empty = [NSTextField labelWithString:@"No highlights yet. Select some words, then press ⇧⌘H."];
        empty.font = [NSFont systemFontOfSize:12];
        empty.textColor = mute_color();
        [rows addObject:empty];
    }
    NSStackView *all = [NSStackView stackViewWithViews:rows];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.alignment = NSLayoutAttributeLeading;
    all.spacing = 2;
    all.edgeInsets = NSEdgeInsetsMake(6, 6, 6, 6);
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [all layoutSubtreeIfNeeded];
    CGFloat h = MIN(420.0, all.fittingSize.height);
    NSScrollView *s = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, W, h)];
    s.drawsBackground = NO;
    s.hasVerticalScroller = all.fittingSize.height > 420.0;
    NSClipView *clip = [NSClipView new];
    clip.drawsBackground = NO;
    s.contentView = clip;
    s.documentView = all;
    [NSLayoutConstraint activateConstraints:@[ [all.topAnchor constraintEqualToAnchor:clip.topAnchor], [all.leadingAnchor constraintEqualToAnchor:clip.leadingAnchor], [all.widthAnchor constraintEqualToConstant:W] ]];
    self.view = s;
    self.preferredContentSize = s.frame.size;
}
- (void)viewDidAppear {
    [super viewDidAppear];
    NSScrollView *s = (NSScrollView *)self.view;
    NSView *d = s.documentView;
    if (!d.flipped) [d scrollPoint:NSMakePoint(0, NSMaxY(d.bounds))];
}
- (void)showQuote:(NSButton *)b {
    NSArray *g = groups(g_page.string);
    [_pop close];
    if (b.tag < 0 || b.tag >= (NSInteger)g.count) return;
    NSRange r = [g[(NSUInteger)b.tag] rangeValue];
    [g_win makeFirstResponder:g_page];
    g_page.selectedRange = NSMakeRange(r.location, 0);
    [g_page scrollRangeToVisible:r];
    [g_page showFindIndicatorForRange:r];
}
- (void)copyQuote:(NSButton *)b { [_pop close]; nb_post([NSString stringWithFormat:@"take-copy %ld", (long)b.tag]); }
- (void)sendQuote:(NSButton *)b { [_pop close]; nb_post([NSString stringWithFormat:@"take-send %ld", (long)b.tag]); }
@end
int32_t nb_lights_show(void) {
    Lights *l = [Lights new];
    g_lights = [NSPopover new];
    g_lights.behavior = NSPopoverBehaviorTransient;
    g_lights.appearance = [NSAppearance appearanceNamed:g_dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    g_lights.contentViewController = l;
    l.pop = g_lights;
    if (g_head && !g_head.hidden && !g_head.lightsBtn.hidden) {
        NSRect inPage = [g_head convertRect:g_head.lightsBtn.frame toView:g_page];
        if (NSIntersectsRect(inPage, g_page.visibleRect)) {
            [g_lights showRelativeToRect:g_head.lightsBtn.bounds ofView:g_head.lightsBtn preferredEdge:NSRectEdgeMaxY];
            return 0;
        }
    }
    NSRect b = g_scroll.frame;
    [g_lights showRelativeToRect:NSMakeRect(COL_LEFT + 120.0, NSMaxY(b) - 1, 1, 1) ofView:g_win.contentView preferredEdge:NSRectEdgeMinY];
    return 0;
}

int32_t nb_head(const uint8_t *title, size_t n, const uint8_t *meta, size_t m, const uint8_t *hint, size_t h) {
    g_title = take(title, n);
    g_meta = take(meta, m);
    g_hint = take(hint, h);
    if (!g_head) return 0;
    g_head.metaLabel.stringValue = g_meta;
    [g_head refreshTheme];
    update_head_lights();
    layout_page_insets();
    return 0;
}

static bool sel_point(int32_t *outX, int32_t *outY) {
    if (!g_page || !g_win || !g_page.editable || g_mouse_down || (NSEvent.pressedMouseButtons & 1)) return false;
    NSRange r = g_page.selectedRange;
    if (!r.length) {
        NSInteger hi = light_at(r);
        if (hi < 0) return false;
        r = [groups(g_page.string)[(NSUInteger)hi] rangeValue];
    }
    if (!r.length || NSMaxRange(r) > g_page.string.length) return false;
    NSLayoutManager *lm = g_page.layoutManager;
    NSRange gr = [lm glyphRangeForCharacterRange:r actualCharacterRange:NULL];
    if (!gr.length) return false;
    __block bool got = false;
    __block NSRect firstR = NSZeroRect, lastR = NSZeroRect;
    NSPoint orig = g_page.textContainerOrigin;
    [lm enumerateEnclosingRectsForGlyphRange:gr withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0) inTextContainer:g_page.textContainer usingBlock:^(NSRect rect, BOOL *stop) {
        (void)stop;
        NSRect moved = NSOffsetRect(rect, orig.x, orig.y);
        if (!got) { firstR = moved; got = true; }
        lastR = moved;
    }];
    if (!got || !NSIntersectsRect(lastR, g_page.visibleRect)) return false;
    CGFloat winH = g_win.contentView.bounds.size.height;
    NSRect firstWin = [g_page convertRect:firstR toView:g_win.contentView];
    NSRect lastWin = [g_page convertRect:lastR toView:g_win.contentView];
    CGFloat firstTop = winH - NSMaxY(firstWin);
    CGFloat lastBottom = winH - NSMinY(lastWin);
    NSRect sf = g_scroll.frame;
    CGFloat scrollTop = winH - NSMaxY(sf), scrollBottom = winH - NSMinY(sf);
    if (lastBottom < scrollTop || firstTop > scrollBottom) return false;
    CGFloat y = lastBottom + 6.0;
    if (y > winH - 90.0) y = firstTop - 42.0;
    if (y < 0 || y > winH) return false;
    *outX = (int32_t)llround(lastWin.origin.x);
    *outY = (int32_t)llround(y);
    return true;
}

int32_t nb_sel_x(void) { int32_t x = -1, y = -1; return sel_point(&x, &y) ? x : -1; }
int32_t nb_sel_y(void) { int32_t x = -1, y = -1; return sel_point(&x, &y) ? y : -1; }

static void post_sel_if_changed(void) {
    int now = nb_sel(), x = nb_sel_x(), y = nb_sel_y();
    if (now != g_sel || x != g_last_sel_x || y != g_last_sel_y) {
        g_sel = now; g_last_sel_x = x; g_last_sel_y = y;
        nb_post([NSString stringWithFormat:@"sel %d", now]);
    }
}

int32_t nb_under(float points) {
    g_under = MAX(0.0f, points);
    layout_page_insets();
    return 0;
}

int32_t nb_away(void) { return !NSApp.active; }

static NSWindow *box_window(void) {
    for (NSWindow *w in NSApp.windows) if ([w.title isEqualToString:@"Notebook box"]) return w;
    return nil;
}

// A drag that starts on the capsule, or on the floating box, carries it: from a button too, which then is not pressed.
// It is done here, not in Blood, because the same press has to move from one window to the other.
static struct { CGFloat w, from, to; } g_grab[2];
static NSWindow *g_held;      // the window the press began in, while the button is down
static NSPoint g_press, g_grip; // where it began on screen, and the point of the box that is held
static bool g_carry;
int32_t nb_grab(uint32_t box, float w, float skip_from, float skip_to) {
    if (box > 1) return -1;
    g_grab[box].w = w; g_grab[box].from = skip_from; g_grab[box].to = skip_to;
    if (box) {
        // The panel is a clear rectangle. Round what it shows, and have its shadow follow that when it changes size.
        static NSSize last;
        NSWindow *bw = box_window();
        NSView *v = bw.contentView;
        if (v && (v.layer.cornerRadius != 24 || !NSEqualSizes(last, v.bounds.size))) {
            last = v.bounds.size;
            v.wantsLayer = YES;
            v.layer.cornerRadius = 24;
            v.layer.masksToBounds = YES;
            bw.hasShadow = YES;
            [bw invalidateShadow];
        }
    }
    return 0;
}
static NSEvent *carry(NSEvent *e) {
    NSPoint at = [e.window convertPointToScreen:e.locationInWindow];
    if (e.type == NSEventTypeLeftMouseDown) {
        g_held = nil; g_carry = false;
        int box = e.window && e.window == box_window();
        if (!box && e.window != g_win) return e;
        CGFloat w = g_grab[box].w, left = box ? 0 : (g_win.contentView.bounds.size.width - w) / 2, x = e.locationInWindow.x - left, y = e.locationInWindow.y - (box ? 0 : 20);
        if (w <= 0 || x < 0 || x > w || y < 0 || (!box && y > 48) || (g_grab[box].to > x && x > g_grab[box].from && y < 48)) return e;
        g_held = e.window; g_press = at; g_grip = NSMakePoint(MIN(x, MAX(8, g_grab[1].w - 8)), y);
        return e;
    }
    if (!g_held) return e;
    if (e.type == NSEventTypeLeftMouseUp) {
        bool was = g_carry;
        g_held = nil; g_carry = false;
        if (!was) return e;
        [NSCursor.arrowCursor set];
        nb_post(@"dropped");
        return nil;
    }
    bool first = !g_carry;
    if (first && hypot(at.x - g_press.x, at.y - g_press.y) <= 6) return nil;
    g_carry = true;
    if (first && g_held == g_win) nb_post(@"torn");
    [NSCursor.closedHandCursor set];
    [box_window() setFrameOrigin:NSMakePoint(at.x - g_grip.x, at.y - g_grip.y)];
    nb_post(@"carried");
    // Lets go of whatever button is under the press, far away from it, so that it is not pressed.
    if (first) return [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:NSMakePoint(-9999, -9999) modifierFlags:0 timestamp:e.timestamp windowNumber:g_held.windowNumber context:nil eventNumber:0 clickCount:1 pressure:0];
    return nil;
}
// Blood takes clicks on its top layer straight from the queue, so an event monitor never sees them. Look at the queue itself.
static void watch_drags(void) {
    SEL next = @selector(nextEventMatchingMask:untilDate:inMode:dequeue:);
    Method m = class_getInstanceMethod(NSApplication.class, next);
    NSEvent *(*was)(id, SEL, NSEventMask, NSDate *, NSRunLoopMode, BOOL) = (void *)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^NSEvent *(id app, NSEventMask mask, NSDate *until, NSRunLoopMode mode, BOOL take) {
        NSEvent *e = was(app, next, mask, until, mode, take);
        bool ours = take && e && (e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeLeftMouseDragged || e.type == NSEventTypeLeftMouseUp);
        return ours ? carry(e) : e;
    }));
}
int64_t nb_now_ms(void) { return (int64_t)(NSProcessInfo.processInfo.systemUptime * 1000.0); }

int32_t nb_page_open(void) { return (g_win && g_win.isVisible && !g_win.isMiniaturized) ? 1 : 0; }
float nb_page_x(void) { return g_win ? (float)g_win.frame.origin.x : 0.0f; }
float nb_page_y(void) { return g_win ? (float)g_win.frame.origin.y : 0.0f; }
float nb_page_w(void) { return g_win ? (float)g_win.frame.size.width : 0.0f; }
float nb_page_h(void) { return g_win ? (float)g_win.frame.size.height : 0.0f; }

float nb_box_x(void) { NSWindow *w = box_window(); return w ? (float)w.frame.origin.x : 0.0f; }
float nb_box_y(void) { NSWindow *w = box_window(); return w ? (float)w.frame.origin.y : 0.0f; }
int32_t nb_box_win_id(void) { NSWindow *w = box_window(); return w ? (int32_t)w.windowNumber : 0; }

int32_t nb_on_screen(float x, float y, float w, float h) {
    NSRect r = NSMakeRect(x, y, MAX(1.0f, w), MAX(1.0f, h));
    for (NSScreen *s in NSScreen.screens) {
        if (!NSIsEmptyRect(NSIntersectionRect(r, s.visibleFrame))) return 1;
    }
    return 0;
}

float nb_default_box_x(float w) {
    NSScreen *s = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    if (!s) return 100.0f;
    return (float)(NSMidX(s.visibleFrame) - w * 0.5);
}

float nb_default_box_y(void) {
    NSScreen *s = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    if (!s) return 60.0f;
    return (float)(NSMinY(s.visibleFrame) + 32.0);
}

float nb_screen_top(float x, float y) {
    NSPoint p = NSMakePoint(x, y);
    for (NSScreen *s in NSScreen.screens) {
        if (NSPointInRect(p, s.frame)) return (float)NSMaxY(s.visibleFrame);
    }
    NSScreen *s = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    return s ? (float)NSMaxY(s.visibleFrame) : 900.0f;
}

int32_t nb_box_pref_get(void) {
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) return 0;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    int32_t bits = 0;
    if ([d boolForKey:@"capsuleOut"]) bits |= 1;
    if ([d boolForKey:@"capsuleWordsPinned"]) bits |= 2;
    if ([d boolForKey:@"capsuleHasPos"]) bits |= 4;
    return bits;
}

float nb_box_pref_x(void) {
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) return 0.0f;
    return (float)[NSUserDefaults.standardUserDefaults doubleForKey:@"capsuleX"];
}

float nb_box_pref_y(void) {
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) return 0.0f;
    return (float)[NSUserDefaults.standardUserDefaults doubleForKey:@"capsuleY"];
}

int32_t nb_box_pref_set(uint32_t out, uint32_t pinned, uint32_t has_pos, float x, float y) {
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) return 0;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:(out != 0) forKey:@"capsuleOut"];
    [d setBool:(pinned != 0) forKey:@"capsuleWordsPinned"];
    [d setBool:(has_pos != 0) forKey:@"capsuleHasPos"];
    if (has_pos) {
        [d setDouble:(double)x forKey:@"capsuleX"];
        [d setDouble:(double)y forKey:@"capsuleY"];
    }
    return 0;
}

int32_t nb_cursor(uint32_t kind) {
    if (kind == 1) [NSCursor.openHandCursor set];
    else if (kind == 2) [NSCursor.closedHandCursor set];
    else [NSCursor.arrowCursor set];
    return 0;
}

@interface NotebookPage : NSObject <NSTextViewDelegate, NSTextStorageDelegate, NSLayoutManagerDelegate>
@end
@implementation NotebookPage
- (NSUInteger)layoutManager:(NSLayoutManager *)lm shouldGenerateGlyphs:(const CGGlyph *)g properties:(const NSGlyphProperty *)p characterIndexes:(const NSUInteger *)c font:(NSFont *)f forGlyphRange:(NSRange)r {
    NSGlyphProperty *q = malloc(r.length * sizeof *q);
    bool any = false;
    for (NSUInteger i = 0; i < r.length; i++) {
        int how = c[i] < lm.textStorage.length ? [[lm.textStorage attribute:kHide atIndex:c[i] effectiveRange:NULL] intValue] : 0;
        q[i] = how == 1 ? NSGlyphPropertyNull : how == 2 ? NSGlyphPropertyControlCharacter : p[i];
        any |= how != 0;
    }
    if (any) [lm setGlyphs:g properties:q characterIndexes:c font:f forGlyphRange:r];
    free(q);
    return any ? r.length : 0;
}
- (NSControlCharacterAction)layoutManager:(NSLayoutManager *)lm shouldUseAction:(NSControlCharacterAction)a forControlCharacterAtIndex:(NSUInteger)i {
    return [[lm.textStorage attribute:kHide atIndex:i effectiveRange:NULL] intValue] == 2 ? NSControlCharacterActionZeroAdvancement : a;
}
- (void)textStorage:(NSTextStorage *)ts didProcessEditing:(NSTextStorageEditActions)did range:(NSRange)r changeInLength:(NSInteger)by {
    // Keep the voice's place when text before it changes.
    if (ts == g_live && (did & NSTextStorageEditedCharacters) && r.location < g_at) g_at = (NSUInteger)MAX((NSInteger)r.location, (NSInteger)g_at + by);
}
- (BOOL)textView:(NSTextView *)v clickedOnLink:(id)link atIndex:(NSUInteger)at {
    if ([link isEqual:@"who"]) { ask_name(at); return YES; }
    // The audio is the nearest link above the time, or the first one below it.
    NSString *t = v.string;
    __block NSString *file = nil;
    each(@"^\\[Audio[^\\]\\n]*\\]\\(([^)\\n]+)\\)", t, ^(NSTextCheckingResult *m) { if (!file || m.range.location <= at) file = [t substringWithRange:[m rangeAtIndex:1]]; });
    nb_post(file ? [NSString stringWithFormat:@"hear %@ %@", link, file] : @"E The audio for this was deleted.");
    return YES;
}
- (NSRange)textView:(NSTextView *)v willChangeSelectionFromCharacterRange:(NSRange)oldSel toCharacterRange:(NSRange)newSel {
    if (g_loading || newSel.length > 0) return newSel;
    NSString *t = v.string;
    NSUInteger loc = newSel.location;
    if (g_first_audio.location != NSNotFound && loc >= g_first_audio.location && loc < NSMaxRange(g_first_audio)) {
        if (g_first_audio.location == 0) loc = first_visible_pos(t);
        else loc = oldSel.location <= g_first_audio.location ? g_first_audio.location : MIN(NSMaxRange(g_first_audio), t.length);
        return NSMakeRange(MIN(loc, t.length), 0);
    }
    if (loc < t.length) {
        NSRange para = [t paragraphRangeForRange:NSMakeRange(loc, 0)];
        NSUInteger pre = prefix_len_at(t, para.location);
        if (pre > 0 && loc >= para.location && loc < para.location + pre) {
            NSUInteger body = para.location + pre;
            if (oldSel.length == 0 && oldSel.location == body && loc < body) {
                if (para.location > 0) {
                    NSUInteger prev = para.location - 1;
                    if (g_first_audio.location == 0 && prev < NSMaxRange(g_first_audio)) return NSMakeRange(body, 0);
                    return NSMakeRange(prev, 0);
                }
            }
            return NSMakeRange(body, 0);
        }
    }
    return newSel;
}
- (BOOL)textView:(NSTextView *)v shouldChangeTextInRange:(NSRange)r replacementString:(NSString *)s {
    (void)v; (void)s;
    if (g_loading || g_programmatic) return YES;
    if (g_first_audio.location != NSNotFound) {
        if (r.length > 0 && NSIntersectionRange(r, g_first_audio).length > 0) return NO;
        if (r.length == 0 && r.location > g_first_audio.location && r.location < NSMaxRange(g_first_audio)) return NO;
        if (r.length == 0 && g_first_audio.location == 0 && r.location == 0) return NO;
    }
    return YES;
}
- (void)textViewDidChangeSelection:(NSNotification *)n {
    (void)n;
    post_sel_if_changed();
}
- (void)textDidChange:(NSNotification *)n {
    (void)n;
    if (g_loading) return;
    if (!g_page.hasMarkedText) { style_page(); show_marks(); }
    nb_post(@"edit");
}
- (BOOL)textView:(NSTextView *)v doCommandBySelector:(SEL)c {
    if (c == @selector(cancelOperation:)) { nb_post(@"find"); return YES; }
    NSRange sel = v.selectedRange;
    NSString *t = v.string;
    if (sel.length == 0 && (c == @selector(deleteBackward:) || c == @selector(deleteWordBackward:) || c == @selector(deleteToBeginningOfLine:))) {
        if (g_first_audio.location != NSNotFound && sel.location == NSMaxRange(g_first_audio)) return YES;
        if (sel.location <= t.length) {
            NSRange para = [t paragraphRangeForRange:NSMakeRange(MIN(sel.location, t.length), 0)];
            NSUInteger pre = prefix_len_at(t, para.location);
            if (pre > 0 && sel.location <= para.location + pre) return YES;
        }
    }
    if (sel.length == 0 && (c == @selector(deleteForward:) || c == @selector(deleteWordForward:))) {
        if (g_first_audio.location != NSNotFound && sel.location == g_first_audio.location) return YES;
        if (sel.location < t.length && [t characterAtIndex:sel.location] == '\n' && sel.location + 1 < t.length && prefix_len_at(t, sel.location + 1) > 0) return YES;
    }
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
    g_scroll.contentView.postsBoundsChangedNotifications = YES;
    NSTextStorage *store = [NSTextStorage new];
    NSLayoutManager *lm = [NotebookLayout new];
    NSTextContainer *box = [[NSTextContainer alloc] initWithSize:NSMakeSize(400, CGFLOAT_MAX)];
    box.widthTracksTextView = NO;
    box.lineFragmentPadding = 0;
    [store addLayoutManager:lm];
    [lm addTextContainer:box];
    g_page = [[NotebookText alloc] initWithFrame:NSMakeRect(0, 0, 400, 100) textContainer:box];
    g_page.minSize = NSZeroSize;
    g_page.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    g_page.verticallyResizable = YES;
    g_page.autoresizingMask = NSViewWidthSizable;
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
    lm.delegate = g_delegate;
    g_page.linkTextAttributes = @{ NSCursorAttributeName: NSCursor.pointingHandCursor };
    g_page.typingAttributes = base_style();
    g_margin_hov = [[PassView alloc] initWithFrame:NSZeroRect];
    g_margin_hov.wantsLayer = YES;
    g_margin_hov.layer.cornerRadius = 5.0;
    g_margin_hov.alphaValue = 0.0;
    [g_page addSubview:g_margin_hov];
    g_margin_view = [[MarginOverlay alloc] initWithFrame:g_page.bounds];
    [g_page addSubview:g_margin_view];
    g_head = [[NotebookHead alloc] initWithFrame:NSZeroRect];
    g_head.hidden = YES;
    [g_page addSubview:g_head];
    g_scroll.documentView = g_page;
    [g_win.contentView addSubview:g_scroll];
    nb_layout(g_top);
    [NSNotificationCenter.defaultCenter addObserverForName:NSViewBoundsDidChangeNotification object:g_scroll.contentView queue:nil usingBlock:^(NSNotification *n) {
        place_margin(false);
        (void)n;
        if (!g_scroll_sel_queued && (g_sel > 0 || nb_sel() > 0)) {
            g_scroll_sel_queued = true;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                g_scroll_sel_queued = false;
                post_sel_if_changed();
            });
        }
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResizeNotification object:g_win queue:nil usingBlock:^(NSNotification *n) { (void)n; nb_layout(g_top); }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidBecomeKeyNotification object:g_win queue:nil usingBlock:^(NSNotification *n) { (void)n; nb_post(@"front"); }];
    for (NSNotificationName name in @[ NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification ])
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; nb_post(@"moved"); }];
    watch_drags();
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        NSEventModifierFlags f = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl);
        NSString *k = e.charactersIgnoringModifiers.lowercaseString;
        if (f == (NSEventModifierFlagCommand | NSEventModifierFlagShift) && ([k isEqual:@"h"] || [k isEqual:@"c"])) {
            nb_post([k isEqual:@"h"] ? @"light" : @"take-copy -1");
            return nil;
        }
        if (f != NSEventModifierFlagCommand) return e;
        NSString *name = [k isEqual:@"l"] ? @"find" : [k isEqual:@"r"] ? @"rename" : [k isEqual:@"j"] ? @"next" : [k isEqual:@"k"] ? @"back" : e.keyCode == 51 ? @"trash" : nil;
        if (!name) return e;
        nb_post(name);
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
    g_page.minSize = NSMakeSize(0, h);
    if (g_page.frame.size.width != b.size.width || g_page.frame.size.height < h)
        g_page.frame = NSMakeRect(0, 0, b.size.width, MAX(h, g_page.frame.size.height));
    layout_page_insets();
    return 0;
}

int32_t nb_set_text(const uint8_t *s, size_t n, uint32_t editable) {
    if (!g_page) return -1;
    g_loading = true;
    [g_page.layoutManager replaceTextStorage:[[NSTextStorage alloc] initWithString:take(s, n)]];
    g_page.editable = editable != 0;
    style_page();
    show_marks();
    [g_page.undoManager removeAllActions];
    g_page.selectedRange = NSMakeRange(first_visible_pos(g_page.string), 0);
    [g_page scrollPoint:NSZeroPoint];
    g_loading = false;
    post_sel_if_changed();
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
        if (g_page.selectedRange.location <= first_visible_pos(g_page.string)) {
            NSUInteger end = g_page.string.length;
            if (g_first_audio.location != NSNotFound && NSMaxRange(g_first_audio) == end) end = g_first_audio.location;
            g_page.selectedRange = NSMakeRange(end, 0);
        }
        return 0;
    }
    for (NSView *v in g_win.contentView.subviews) if ([v.className isEqualToString:@"UiMetalView"]) { [g_win makeFirstResponder:v]; return 0; }
    return -1;
}

int64_t nb_stamp(uint32_t form, uint8_t *buf, size_t len) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = form == 2 ? @"MMM d" : form ? @"MMM d 'at' h.mm a" : @"yyyy-MM-dd-HHmmss";
    return give([f stringFromDate:NSDate.date], buf, len);
}

int32_t nb_page_append(const uint8_t *s, size_t n) {
    if (!g_page) return -1;
    NSString *add = take(s, n);
    if (!add.length) return 0;
    NSRange sel = g_page.selectedRange;
    NSPoint scroll = g_page.enclosingScrollView ? g_page.enclosingScrollView.contentView.bounds.origin : NSZeroPoint;
    NSRange at = NSMakeRange(g_page.string.length, 0);
    if ([g_page shouldChangeTextInRange:at replacementString:add]) {
        [g_page.textStorage replaceCharactersInRange:at withAttributedString:[[NSAttributedString alloc] initWithString:add attributes:base_style()]];
        [g_page didChangeText];
    }
    style_page();
    show_marks();
    if (NSMaxRange(sel) <= g_page.string.length) g_page.selectedRange = sel;
    if (g_page.enclosingScrollView) [g_page.enclosingScrollView.contentView scrollToPoint:scroll];
    return 0;
}

int32_t nb_front(void) {
    [NSApp activate];
    if (!g_win) return -1;
    if (g_win.miniaturized) [g_win deminiaturize:nil];
    [g_win makeKeyAndOrderFront:nil];
    return 0;
}

int32_t nb_wait(uint32_t ms) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:ms / 1000.0]];
    return 0;
}

// Changes the live note without moving the person's cursor or selection.
static void change(NSRange r, NSAttributedString *with) {
    bool shown = g_page.textStorage == g_live;
    NSRange sel = g_page.selectedRange;
    NSUInteger end = r.location + with.length;
    [g_live replaceCharactersInRange:r withAttributedString:with];
    g_at = MAX(g_at, end);
    if (!shown) return;
    NSInteger grow = (NSInteger)with.length - (NSInteger)r.length;
    if (r.length && sel.location >= NSMaxRange(r)) sel.location = (NSUInteger)((NSInteger)sel.location + grow);
    else if (sel.location > r.location) sel.location = r.length ? MIN(sel.location, end) : (NSUInteger)((NSInteger)sel.location + grow);
    if (NSMaxRange(sel) <= g_live.length) g_page.selectedRange = sel;
}

static NSRange word_range(uint64_t id) {
    // Live words are near the end of what was written, so look backwards.
    NSRange hit = NSMakeRange(NSNotFound, 0);
    NSUInteger i = g_live.length;
    while (id && i > 0) {
        NSRange r;
        NSNumber *v = [g_live attribute:kWord atIndex:i - 1 longestEffectiveRange:&r inRange:NSMakeRange(0, g_live.length)];
        if (v && v.unsignedLongLongValue == id) hit = hit.location == NSNotFound ? r : NSUnionRange(hit, r);
        i = r.location;
    }
    return hit;
}

static NSAttributedString *word(NSString *t, uint64_t id, bool soft) {
    NSMutableDictionary *a = [base_style() mutableCopy];
    a[kWord] = @(id);
    if (soft) { a[kSoft] = @YES; a[NSForegroundColorAttributeName] = NSColor.secondaryLabelColor; }
    return [[NSAttributedString alloc] initWithString:t attributes:a];
}

static void put(uint64_t after, uint64_t before, NSString *t, uint64_t id, bool soft) {
    NSRange r = word_range(after);
    NSRange next = r.location == NSNotFound ? word_range(before) : r;
    NSUInteger at = r.location != NSNotFound ? NSMaxRange(r) : next.location != NSNotFound ? next.location : MIN(g_at, g_live.length);
    if (soft && at > 0 && ![NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[g_live.string characterAtIndex:at - 1]]) t = [@" " stringByAppendingString:t];
    // Follow along only when the end of the note is already in view (including room under it).
    bool follow = g_page.textStorage == g_live && NSMaxY(g_page.visibleRect) >= NSMaxY(g_page.bounds) - (bottom_inset() + 40.0);
    change(NSMakeRange(at, 0), word(t, id, soft)); // moves g_at along
    if (follow) {
        [g_page.layoutManager ensureLayoutForTextContainer:g_page.textContainer];
        [g_page scrollRectToVisible:NSMakeRect(0, MAX(0, NSMaxY(g_page.bounds) - 1.0), 1.0, 1.0)];
    }
}

int32_t nb_live_begin(uint32_t at_cursor) {
    if (!g_page) return -1;
    g_live = g_page.textStorage;
    g_live.delegate = g_delegate;
    NSRange sel = g_page.selectedRange;
    g_at = at_cursor && (sel.location > 0 || g_live.length == 0) ? NSMaxRange(sel) : g_live.length;
    return 0;
}
int32_t nb_live_show(void) {
    if (!g_live) return -1;
    g_loading = true;
    if (g_page.textStorage != g_live) [g_page.layoutManager replaceTextStorage:g_live];
    g_page.editable = YES;
    style_page();
    show_marks();
    [g_page.undoManager removeAllActions];
    [g_page scrollRangeToVisible:NSMakeRange(MIN(g_at, g_live.length), 0)];
    g_loading = false;
    return 0;
}
int32_t nb_live_end(void) { g_live.delegate = nil; g_live = nil; return 0; }
int64_t nb_live_len(void) { return g_live ? (int64_t)[g_live.string lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : -1; }
int64_t nb_live_get(uint8_t *buf, size_t len) { return g_live ? give(g_live.string, buf, len) : -1; }
int32_t nb_live_add(const uint8_t *s, size_t n) {
    if (!g_live) return -1;
    // Speaking into the middle of a sentence leaves two spaces where the last word ends.
    if (g_at > 0 && g_at < g_live.length && [g_live.string characterAtIndex:g_at] == ' ' && [g_live.string characterAtIndex:g_at - 1] == ' ') change(NSMakeRange(g_at, 1), [NSAttributedString new]);
    NSUInteger keep = g_at;
    change(NSMakeRange(g_live.length, 0), [[NSAttributedString alloc] initWithString:take(s, n) attributes:base_style()]);
    if (keep < g_live.length - take(s, n).length) g_at = keep;
    style(g_live);
    return 0;
}
int32_t nb_word_put(uint64_t after, uint64_t before, uint64_t id, const uint8_t *s, size_t n) { if (!g_live) return -1; put(after, before, [take(s, n) stringByAppendingString:@" "], id, true); return 0; }
int32_t nb_word_mark(uint64_t after, uint64_t id, const uint8_t *s, size_t n) { if (!g_live) return -1; put(after, 0, take(s, n), id, false); style(g_live); return 0; }
int32_t nb_word_change(uint64_t id, const uint8_t *s, size_t n) {
    NSRange r = word_range(id);
    if (r.location == NSNotFound) return -1;
    NSString *lead = [g_live.string characterAtIndex:r.location] == ' ' ? @" " : @"";
    change(r, word([NSString stringWithFormat:@"%@%@ ", lead, take(s, n)], id, true));
    return 0;
}
int32_t nb_word_drop(uint64_t id) {
    NSRange r = word_range(id);
    if (r.location == NSNotFound) return -1;
    // The first word spoken into a sentence carries the space before it. Leave that behind.
    bool lead = r.length > 1 && [g_live.string characterAtIndex:r.location] == ' ';
    change(r, [[NSAttributedString alloc] initWithString:lead ? @" " : @"" attributes:base_style()]);
    return 0;
}
int64_t nb_word_text(uint64_t id, uint8_t *buf, size_t len) {
    NSRange r = word_range(id);
    if (r.location == NSNotFound) return -1;
    return give([[g_live.string substringWithRange:r] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet], buf, len);
}
// Highlights from one word to another in the live note.
int32_t nb_word_light(uint64_t from, uint64_t to) {
    NSRange a = word_range(from), z = word_range(to);
    if (!g_live || a.location == NSNotFound || z.location == NSNotFound || NSMaxRange(z) < a.location) return -1;
    light_up(g_live, NSUnionRange(a, z), false);
    return 0;
}

// Starts a new paragraph just before a word.
int32_t nb_turn(uint64_t id, const uint8_t *s, size_t n) {
    NSRange r = word_range(id);
    if (!g_live || r.location == NSNotFound) return -1;
    NSUInteger at = r.location, space = at > 0 && [g_live.string characterAtIndex:at - 1] == ' ' ? 1 : 0;
    change(NSMakeRange(at - space, space), [[NSAttributedString alloc] initWithString:take(s, n) attributes:base_style()]);
    return 0;
}
int32_t nb_word_settle(uint64_t id, uint32_t keep) {
    NSRange r = word_range(id);
    if (r.location == NSNotFound) return -1;
    [g_live removeAttribute:kSoft range:r];
    if (!keep) [g_live removeAttribute:kWord range:r];
    return 0;
}
int32_t nb_live_style(void) {
    if (!g_live) return -1;
    style(g_live);
    if (g_page.textStorage == g_live) show_marks();
    return 0;
}

// Tests use their own folder and never touch the real setting.
int64_t nb_pref_get(uint8_t *buf, size_t len) {
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) return give(NSProcessInfo.processInfo.environment[@"NOTEBOOK_WORDS"] ?: @"", buf, len);
    return give([NSUserDefaults.standardUserDefaults stringForKey:@"words"] ?: @"", buf, len);
}
int32_t nb_pref_set(const uint8_t *s, size_t n) {
    if (!NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) [NSUserDefaults.standardUserDefaults setObject:take(s, n) forKey:@"words"];
    return 0;
}

// The Inspiration source a note's quotes last went to.
int64_t nb_source_get(const uint8_t *note, size_t n, uint8_t *buf, size_t len) {
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) return give(@"", buf, len);
    return give([NSUserDefaults.standardUserDefaults dictionaryForKey:@"sources"][take(note, n)] ?: @"", buf, len);
}
int32_t nb_source_set(const uint8_t *note, size_t n, const uint8_t *s, size_t m) {
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_DIR"]) return 0;
    NSMutableDictionary *d = [[NSUserDefaults.standardUserDefaults dictionaryForKey:@"sources"] mutableCopy] ?: [NSMutableDictionary new];
    d[take(note, n)] = take(s, m);
    [NSUserDefaults.standardUserDefaults setObject:d forKey:@"sources"];
    return 0;
}

int32_t nb_audio_gone(const uint8_t *path, size_t n) {
    NSTextStorage *ts = g_page.textStorage;
    NSString *tail = [NSString stringWithFormat:@"](%@)", take(path, n)];
    NSRange r = [ts.string rangeOfString:tail];
    if (r.location == NSNotFound) return -1;
    NSRange line = [ts.string lineRangeForRange:r];
    NSUInteger from = [ts.string rangeOfString:@"[" options:0 range:line].location;
    [ts replaceCharactersInRange:NSMakeRange(from, NSMaxRange(r) - from) withString:@"(Audio deleted)"];
    style_page();
    nb_post(@"edit");
    return 0;
}

int32_t nb_dark(void) {
    return [[NSUserDefaults.standardUserDefaults stringForKey:@"AppleInterfaceStyle"] isEqualToString:@"Dark"];
}

int32_t nb_theme(uint32_t dark) {
    g_dark = dark;
    if (g_page) {
        g_scroll.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        g_page.insertionPointColor = ink_color();
        [g_head refreshTheme];
        if (g_margin_hov) g_margin_hov.layer.backgroundColor = hov_color().CGColor;
        style_page();
    }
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
        [NSApp postEvent:[NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:f timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:(g_naming.shown ? g_naming.contentViewController.view.window : g_win).windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code] atStart:NO];
}

int32_t nb_probe(uint32_t what, const uint8_t *s, size_t n) {
    NSString *t = take(s, n);
    if (what == 0) { // type
        if (g_naming) fprintf(stderr, "typing: shown=%d key=%d field=%s\n", g_naming.shown, g_naming.contentViewController.view.window.isKeyWindow, ((Naming *)g_naming.contentViewController).field.stringValue.UTF8String);
        [t enumerateSubstringsInRange:NSMakeRange(0, t.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *c, NSRange r, NSRange e, BOOL *stop) { (void)r; (void)e; (void)stop; press(c, 0, 0); }];
    } else if (what == 1) { // named key
        NSDictionary *k = @{ @"return": @36, @"escape": @53, @"up": @126, @"down": @125, @"delete": @51 };
        NSDictionary *c = @{ @"return": @"\r", @"escape": @"\x1b", @"up": @"\uF700", @"down": @"\uF701", @"delete": @"\x7f" };
        press(c[t], [k[t] unsignedShortValue], [t isEqual:@"up"] || [t isEqual:@"down"] ? NSEventModifierFlagFunction | NSEventModifierFlagNumericPad : 0);
    } else if (what == 2) { // command and a letter
        press(t, [@{ @"\x7f": @51, @"j": @38, @"k": @40, @"l": @37, @"r": @15 }[t] unsignedShortValue], NSEventModifierFlagCommand);
    } else if (what == 4) { // select a word on the page and type another, as `old>new`
        NSArray *p = [t componentsSeparatedByString:@">"];
        NSRange r = [g_page.string rangeOfString:p[0]];
        if (r.location == NSNotFound) return -1;
        g_page.selectedRange = r;
        for (NSUInteger i = 0; i < [p[1] length]; i++) [g_page insertText:[p[1] substringWithRange:NSMakeRange(i, 1)] replacementRange:NSMakeRange(NSNotFound, 0)];
    } else if (what == 5) { // click a time mark
        NSRange r = [g_page.string rangeOfString:t options:NSBackwardsSearch];
        id link = r.location == NSNotFound ? nil : [g_page.textStorage attribute:NSLinkAttributeName atIndex:r.location effectiveRange:NULL];
        if (link) [g_delegate textView:g_page clickedOnLink:link atIndex:r.location];
        else fprintf(stderr, "no link at %s\n", t.UTF8String);
    } else if (what == 11) { // select from one bit of text to another
        NSArray *p = [t componentsSeparatedByString:@">"];
        NSRange a = [g_page.string rangeOfString:p[0]], z = [g_page.string rangeOfString:p[1]];
        if (a.location != NSNotFound && z.location != NSNotFound) g_page.selectedRange = NSUnionRange(a, z);
    } else if (what == 13) { // click a point of the window, as `x,y` from its top left
        NSArray *p = [t componentsSeparatedByString:@","];
        NSPoint at = NSMakePoint([p[0] doubleValue], g_win.contentView.bounds.size.height - [p[1] doubleValue]);
        for (int up = 0; up < 2; up++)
            [NSApp postEvent:[NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:g_win.windowNumber context:nil eventNumber:0 clickCount:1 pressure:up ? 0 : 1] atStart:NO];
    } else if (what == 14) { // post a mouse event on the floating box: `down|move|up x,y` from top left
        NSWindow *bw = box_window();
        if (!bw || !bw.contentView) return -1;
        NSArray *parts = [t componentsSeparatedByString:@" "];
        if (parts.count < 2) return -1;
        NSArray *p = [parts[1] componentsSeparatedByString:@","];
        if (p.count < 2) return -1;
        NSPoint at = NSMakePoint([p[0] doubleValue], bw.contentView.bounds.size.height - [p[1] doubleValue]);
        NSEventType ty = [parts[0] isEqualToString:@"down"] ? NSEventTypeLeftMouseDown
                       : [parts[0] isEqualToString:@"move"] ? NSEventTypeLeftMouseDragged
                       : [parts[0] isEqualToString:@"over"] ? NSEventTypeMouseMoved
                       : NSEventTypeLeftMouseUp;
        [NSApp postEvent:[NSEvent mouseEventWithType:ty location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:bw.windowNumber context:nil eventNumber:0 clickCount:1 pressure:(ty == NSEventTypeLeftMouseUp ? 0 : 1)] atStart:NO];
    } else if (what == 18) { // press a line of the ... menu or the menu bar's, by its title; with none, list them
        nb_probe_menu(t.UTF8String);
    } else if (what == 19) { // set NOTEBOOK_TEST_TARGET for dictate self-test
        if (t.length) setenv("NOTEBOOK_TEST_TARGET", t.UTF8String, 1);
        else unsetenv("NOTEBOOK_TEST_TARGET");
    } else if (what == 20) { // post a synthetic event name directly into the event queue
        nb_post(t);
    } else if (what == 17) { // the same on the main window
        NSArray *q = [t componentsSeparatedByString:@" "], *p = [q[1] componentsSeparatedByString:@","];
        bool down = [q[0] isEqual:@"down"], move = [q[0] isEqual:@"move"];
        [NSApp postEvent:[NSEvent mouseEventWithType:down ? NSEventTypeLeftMouseDown : move ? NSEventTypeLeftMouseDragged : NSEventTypeLeftMouseUp location:NSMakePoint([p[0] doubleValue], g_win.contentView.bounds.size.height - [p[1] doubleValue]) modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:g_win.windowNumber context:nil eventNumber:0 clickCount:1 pressure:down || move] atStart:NO];
    } else if (what == 15) { // photograph the floating box window
        NSWindow *bw = box_window();
        fprintf(stderr, "%s | id=%ld box=%.0f,%.0f,%.0f,%.0f\n", t.UTF8String, (long)(bw ? bw.windowNumber : 0), bw ? bw.frame.origin.x : 0.0, bw ? bw.frame.origin.y : 0.0, bw ? bw.frame.size.width : 0.0, bw ? bw.frame.size.height : 0.0);
    } else if (what == 16) { // plain diagnostic line for self-tests
        fprintf(stderr, "%s\n", t.UTF8String);
    } else if (what == 12) {
        [g_lights close];
    } else if (what == 7) { // name a speaker everywhere, as `old>new`
        NSArray *p = [t componentsSeparatedByString:@">"];
        rename_all(p[0], p[1]);
    } else if (what == 8) { // change the last passage of a speaker, as `old>new`
        NSArray *p = [t componentsSeparatedByString:@">"];
        NSRange r = [g_page.string rangeOfString:[NSString stringWithFormat:@"**%@:**", p[0]] options:NSBackwardsSearch];
        if (r.location != NSNotFound) rename_one(r.location, p[1]);
    } else if (what == 9) { // click a name for real, then type a new one and press Return
        NSRange r = [g_page.string rangeOfString:[NSString stringWithFormat:@"**%@:**", t]];
        if (r.location != NSNotFound) [g_delegate textView:g_page clickedOnLink:@"who" atIndex:r.location + 2];
        NSRect f = g_win.frame;
        fprintf(stderr, "naming box shown=%d key=%d active=%d window=%.0f,%.0f,%.0f,%.0f\n", g_naming.shown, g_naming.contentViewController.view.window.isKeyWindow, NSApp.active, f.origin.x, NSMaxY(NSScreen.screens[0].frame) - NSMaxY(f), f.size.width, f.size.height);
    } else if (what == 10) { // what copying would give, between two bits of text, as `from>to`
        NSArray *p = [t componentsSeparatedByString:@">"];
        NSRange a = [g_page.string rangeOfString:p[0]], z = [g_page.string rangeOfString:p[1] options:NSBackwardsSearch];
        if (a.location != NSNotFound && z.location != NSNotFound && NSMaxRange(z) > a.location)
            fprintf(stderr, "copied: %s\n", [clean(g_page.string, NSMakeRange(a.location, NSMaxRange(z) - a.location)) stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"].UTF8String);
    } else if (what == 6) { // put the cursor after a word
        NSRange r = [g_page.string rangeOfString:t];
        if (r.location != NSNotFound) g_page.selectedRange = NSMakeRange(NSMaxRange(r), 0);
    } else if (what == 3) {
        fprintf(stderr, "%s | id=%ld focus=%s editable=%d page=%s\n", t.UTF8String, (long)g_win.windowNumber, g_win.firstResponder == g_page ? "page" : "search", g_page.editable, [g_page.string stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"].UTF8String);
    }
    return 0;
}

int64_t nb_now(void) { return (int64_t)NSDate.date.timeIntervalSince1970; }

// Ends at once. A normal exit waits for the threads that still read from the speech helpers, and can wait forever.
int32_t nb_leave(void) { fflush(stderr); _exit(0); }
