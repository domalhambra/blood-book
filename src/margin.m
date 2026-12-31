// The note heading, margin speaker names and times, hover pill, and speaker-renaming popover.
// Leaves text storage and styling to page.m and highlight popovers to highlights.m.
#import <AppKit/AppKit.h>
#include <math.h>
#import "events.h"
#import "highlights.h"
#import "internal.h"
#import "margin.h"

static const CGFloat NBMarginBufferPx = 400.0;
static const CGFloat NBMarginNameFontSize = 13.0;
static const CGFloat NBMarginTimeFontSize = 12.0;
static const CGFloat NBHeadTitleFontSize = 20.0;
static const CGFloat NBHeadMetaFontSize = 12.0;
static const CGFloat NBNamingFieldWidth = 250.0;

@implementation NBHoverButton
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
    _track = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                          options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                            owner:self userInfo:nil];
    [self addTrackingArea:_track];
}
- (void)refreshTint:(BOOL)animate {
    NSColor *c = _hovered ? nb_hover_color() : NSColor.clearColor;
    if (animate && nb_hover_speed() > 0) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = nb_hover_speed();
            self.layer.backgroundColor = c.CGColor;
        }];
    } else {
        self.layer.backgroundColor = c.CGColor;
    }
}
- (void)mouseEntered:(NSEvent *)e { (void)e; _hovered = YES; [self refreshTint:YES]; }
- (void)mouseExited:(NSEvent *)e { (void)e; _hovered = NO; [self refreshTint:YES]; }
@end

@implementation NBMarginItem
@end

static NSArray<NBMarginItem *> *g_margins;
static NSString *g_title = @"";
static NSString *g_meta = @"";
static NSString *g_hint = @"";
static NSInteger g_hov_idx = -1;
static int g_hov_kind; // 0 none, 1 name, 2 time

// A non-interactive overlay view that lets clicks pass through to the text view below.
@interface NBPassView : NSView
@end
@implementation NBPassView
- (NSView *)hitTest:(NSPoint)p { (void)p; return nil; }
@end
static NBPassView *g_margin_hov;

// The note's heading inside the text view, scrolling with the text.
@interface NBPageHead : NSView
@property NBHoverButton *titleBtn;
@property NSTextField *metaLabel;
@property NBHoverButton *lightsBtn;
@property NSView *swatch;
@property NSTextField *lightsLabel;
@property NBHoverButton *moreBtn;
@end
@implementation NBPageHead
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithFrame:(NSRect)f {
    self = [super initWithFrame:f];
    _titleBtn = [[NBHoverButton alloc] initWithFrame:NSZeroRect];
    _titleBtn.alignment = NSTextAlignmentLeft;
    _titleBtn.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleBtn.target = self;
    _titleBtn.action = @selector(onRename:);
    _titleBtn.accessibilityLabel = @"Rename note";
    [self addSubview:_titleBtn];

    _metaLabel = [NSTextField labelWithString:@""];
    _metaLabel.font = [NSFont systemFontOfSize:NBHeadMetaFontSize];
    _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_metaLabel];

    _lightsBtn = [[NBHoverButton alloc] initWithFrame:NSZeroRect];
    _lightsBtn.title = @"";
    _lightsBtn.target = self;
    _lightsBtn.action = @selector(onLights:);
    _lightsBtn.accessibilityLabel = @"Highlights";
    _swatch = [[NSView alloc] initWithFrame:NSMakeRect(6, 8, 8, 8)];
    _swatch.wantsLayer = YES;
    _swatch.layer.cornerRadius = 2.0;
    _swatch.layer.backgroundColor = nb_swatch_color().CGColor;
    [_lightsBtn addSubview:_swatch];
    _lightsLabel = [NSTextField labelWithString:@""];
    _lightsLabel.font = [NSFont systemFontOfSize:NBHeadMetaFontSize];
    [_lightsBtn addSubview:_lightsLabel];
    [self addSubview:_lightsBtn];

    _moreBtn = [[NBHoverButton alloc] initWithFrame:NSZeroRect];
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
    NSFont *tf = [NSFont systemFontOfSize:NBHeadTitleFontSize weight:NSFontWeightBold];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleBtn.attributedTitle = [[NSAttributedString alloc] initWithString:g_title ?: @""
                                                                attributes:@{ NSFontAttributeName: tf, NSForegroundColorAttributeName: nb_ink_color(), NSParagraphStyleAttributeName: ps }];
    _metaLabel.textColor = nb_mute_color();
    _lightsLabel.textColor = nb_mute_color();
    _moreBtn.contentTintColor = nb_mute_color();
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
static NBPageHead *g_head;

// Draws speaker names, times in the margin, and the empty-note hint above the layer-backed text view.
@interface NBMarginOverlay : NBPassView
@end
static NBMarginOverlay *g_margin_view;

@implementation NBMarginOverlay
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    NSTextView *page = nb_page_view();
    if (!page) return;
    if (g_hint.length && page.string.length == 0 && page.editable) {
        NSMutableDictionary *a = [nb_page_base_style() mutableCopy];
        a[NSForegroundColorAttributeName] = nb_mute_color();
        NSPoint o = page.textContainerOrigin;
        [g_hint drawInRect:NSMakeRect(o.x, o.y, page.textContainer.containerSize.width, 30.0) withAttributes:a];
    }
    if (!g_margins.count || !page.string.length) return;
    nb_margin_update_rects();
    CGFloat right = NBPageColLeft - NBMarginGap, maxW = right - NBMarginLeft;
    NSMutableParagraphStyle *rp = [NSMutableParagraphStyle new];
    rp.alignment = NSTextAlignmentRight;
    rp.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *nameAttrs = @{ NSFontAttributeName: [NSFont systemFontOfSize:NBMarginNameFontSize weight:NSFontWeightSemibold],
                                 NSForegroundColorAttributeName: nb_ink_color(), NSParagraphStyleAttributeName: rp };
    NSDictionary *timeAttrs = @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:NBMarginTimeFontSize weight:NSFontWeightRegular],
                                 NSForegroundColorAttributeName: nb_mute_color(), NSParagraphStyleAttributeName: rp };
    for (NBMarginItem *it in g_margins) {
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

void nb_margin_attach(NSTextView *page) {
    g_margin_hov = [[NBPassView alloc] initWithFrame:NSZeroRect];
    g_margin_hov.wantsLayer = YES;
    g_margin_hov.layer.cornerRadius = 5.0;
    g_margin_hov.alphaValue = 0.0;
    [page addSubview:g_margin_hov];
    g_margin_view = [[NBMarginOverlay alloc] initWithFrame:page.bounds];
    [page addSubview:g_margin_view];
    g_head = [[NBPageHead alloc] initWithFrame:NSZeroRect];
    g_head.hidden = YES;
    [page addSubview:g_head];
}

void nb_margin_set_items(NSArray<NBMarginItem *> *items) {
    g_margins = items;
    [g_margin_view setNeedsDisplay:YES];
}

void nb_margin_update_rects(void) {
    NSTextView *page = nb_page_view();
    if (!page || !g_margins.count) return;
    NSLayoutManager *lm = page.layoutManager;
    NSTextStorage *ts = page.textStorage;
    if (!ts.length) return;
    NSPoint orig = page.textContainerOrigin;
    CGFloat right = NBPageColLeft - NBMarginGap;
    CGFloat maxW = right - NBMarginLeft;
    NSDictionary *nameAttrs = @{ NSFontAttributeName: [NSFont systemFontOfSize:NBMarginNameFontSize weight:NSFontWeightSemibold] };
    NSDictionary *timeAttrs = @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:NBMarginTimeFontSize weight:NSFontWeightRegular] };
    for (NBMarginItem *it in g_margins) {
        NSUInteger idx = NSMaxRange(it.prefixRange);
        while (idx < ts.length && [ts.string characterAtIndex:idx] != '\n'
               && [[ts attribute:NBAttrHide atIndex:idx effectiveRange:NULL] intValue] != 0) idx++;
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

// Covers only what is in view and a small buffer: a full-height layer on a long transcript uses hundreds of MB.
void nb_margin_place(bool force) {
    NSTextView *page = nb_page_view();
    if (!g_margin_view || !page) return;
    NSRect all = page.bounds, see = NSIntersectionRect(page.visibleRect, all);
    if (!force && NSContainsRect(g_margin_view.frame, see)) return;
    NSRect f = NSIntersectionRect(NSInsetRect(see, 0, -NBMarginBufferPx), all);
    g_margin_view.frame = f;
    g_margin_view.bounds = f; // keeps drawing in page coordinates
    [g_margin_view setNeedsDisplay:YES];
}

void nb_margin_layout_head(CGFloat width) {
    if (!g_head) return;
    g_head.hidden = g_title.length == 0;
    g_head.frame = NSMakeRect(NBPageColLeft, NBHeadTop, width, NBHeadHeight);
    g_head.needsLayout = YES;
}

void nb_margin_refresh_theme(void) {
    [g_head refreshTheme];
    if (g_margin_hov) g_margin_hov.layer.backgroundColor = nb_hover_color().CGColor;
}

void nb_margin_update_head_lights(void) {
    if (!g_head) return;
    int n = nb_light_count();
    g_head.lightsBtn.hidden = n <= 0;
    if (n > 0) g_head.lightsLabel.stringValue = n == 1 ? @"1 highlight" : [NSString stringWithFormat:@"%d highlights", n];
    g_head.needsLayout = YES;
}

NSString *nb_margin_title(void) { return g_title; }

NSView *nb_margin_head_lights_button(void) {
    return (g_head && !g_head.hidden && !g_head.lightsBtn.hidden) ? g_head.lightsBtn : nil;
}

static void set_margin_hover(NSInteger idx, int kind, NSRect rect) {
    if (idx == g_hov_idx && kind == g_hov_kind) return;
    g_hov_idx = idx;
    g_hov_kind = kind;
    if (!g_margin_hov) return;
    if (kind == 0) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = nb_hover_speed();
            g_margin_hov.animator.alphaValue = 0.0;
        }];
    } else {
        g_margin_hov.frame = rect;
        g_margin_hov.layer.backgroundColor = nb_hover_color().CGColor;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
            ctx.duration = nb_hover_speed();
            g_margin_hov.animator.alphaValue = 1.0;
        }];
    }
}

bool nb_margin_handle_mouse_moved(NSTextView *page, NSPoint point) {
    (void)page;
    if (point.x < NBPageColLeft && g_margins.count) {
        nb_margin_update_rects();
        for (NSUInteger i = 0; i < g_margins.count; i++) {
            NBMarginItem *it = g_margins[i];
            if (it.name.length && NSPointInRect(point, it.nameRect)) {
                set_margin_hover((NSInteger)i, 1, it.nameRect);
                [NSCursor.pointingHandCursor set];
                return true;
            }
            if (NSPointInRect(point, it.timeRect)) {
                set_margin_hover((NSInteger)i, 2, it.timeRect);
                [NSCursor.pointingHandCursor set];
                return true;
            }
        }
    }
    set_margin_hover(-1, 0, NSZeroRect);
    return false;
}

void nb_margin_clear_hover(void) {
    set_margin_hover(-1, 0, NSZeroRect);
}

bool nb_margin_handle_mouse_down(NSTextView *page, NSPoint point) {
    if (point.x >= NBPageColLeft || !g_margins.count) return false;
    nb_margin_update_rects();
    for (NBMarginItem *it in g_margins) {
        if (it.name.length && NSPointInRect(point, it.nameRect)) {
            [page.delegate textView:page clickedOnLink:@"who" atIndex:it.nameRange.location];
            return true;
        }
        if (NSPointInRect(point, it.timeRect)) {
            [page.delegate textView:page clickedOnLink:it.seconds atIndex:it.timeRange.location];
            return true;
        }
    }
    return false;
}

int32_t nb_head(const uint8_t *title, size_t n, const uint8_t *meta, size_t m, const uint8_t *hint, size_t h) {
    g_title = nb_str(title, n);
    g_meta = nb_str(meta, m);
    g_hint = nb_str(hint, h);
    if (!g_head) return 0;
    g_head.metaLabel.stringValue = g_meta;
    [g_head refreshTheme];
    nb_margin_update_head_lights();
    nb_page_layout_insets();
    return 0;
}

// ---- Speaker renaming

static NSString *tidy_speaker_name(NSString *name) {
    NSCharacterSet *disallowed = [NSCharacterSet characterSetWithCharactersInString:@"*:\n\t"];
    return [[[name componentsSeparatedByCharactersInSet:disallowed] componentsJoinedByString:@""]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

static NSArray<NSString *> *all_speakers(void) {
    NSTextView *page = nb_page_view();
    NSMutableOrderedSet *s = [NSMutableOrderedSet new];
    nb_each_match(NBPatternLabel, page.string, ^(NSTextCheckingResult *m) {
        [s addObject:[page.string substringWithRange:[m rangeAtIndex:3]]];
    });
    return s.array;
}

static NSRange speaker_name_at(NSUInteger at) {
    NSTextView *page = nb_page_view();
    __block NSRange hit = NSMakeRange(NSNotFound, 0);
    NSRange line = [page.string paragraphRangeForRange:NSMakeRange(MIN(at, page.string.length), 0)];
    nb_each_match(NBPatternLabel, page.string, ^(NSTextCheckingResult *m) {
        if (NSLocationInRange(m.range.location, line)) hit = [m rangeAtIndex:3];
    });
    return hit;
}

void nb_margin_rename_all(NSString *oldName, NSString *newName) {
    NSTextView *page = nb_page_view();
    NSString *cleanName = tidy_speaker_name(newName);
    if (!cleanName.length || [cleanName isEqual:oldName]) return;
    NSMutableArray *ranges = [NSMutableArray new];
    nb_each_match(NBPatternLabel, page.string, ^(NSTextCheckingResult *m) {
        if ([[page.string substringWithRange:[m rangeAtIndex:3]] isEqual:oldName])
            [ranges addObject:[NSValue valueWithRange:[m rangeAtIndex:3]]];
    });
    for (NSValue *v in ranges.reverseObjectEnumerator) nb_page_swap(v.rangeValue, cleanName);
    if (page.textStorage == nb_live_storage()) nb_post([NSString stringWithFormat:@"named %@\t%@", oldName, cleanName]);
}

void nb_margin_rename_one(NSUInteger at, NSString *newName) {
    NSRange r = speaker_name_at(at);
    NSString *cleanName = tidy_speaker_name(newName);
    if (r.location != NSNotFound && cleanName.length) nb_page_swap(r, cleanName);
}

// Popover opened from a speaker name in the margin.
@interface NBNamingController : NSViewController <NSTextFieldDelegate>
@property NSString *oldName;
@property NSUInteger at;
@property NSTextField *field;
@property (weak) NSPopover *pop;
@end
@implementation NBNamingController
static NSTextField *small_caption(NSString *s) {
    NSTextField *l = [NSTextField labelWithString:s];
    l.font = [NSFont systemFontOfSize:11];
    l.textColor = NSColor.secondaryLabelColor;
    return l;
}
- (void)loadView {
    _field = [NSTextField textFieldWithString:_oldName];
    _field.target = self;
    _field.action = @selector(renameEverywhere:);
    _field.accessibilityLabel = @"Speaker's name";
    ((NSTextFieldCell *)_field.cell).sendsActionOnEndEditing = NO;
    NSMutableArray *rows = [@[ small_caption(@"Name everywhere in this note. Press Return."), _field, small_caption(@"Or change only this passage to:") ] mutableCopy];
    NSArray<NSString *> *list = all_speakers();
    NSUInteger nextSpeaker = 1;
    for (NSString *s in list) {
        while ([s isEqual:[NSString stringWithFormat:@"Speaker %lu", (unsigned long)nextSpeaker]]) nextSpeaker++;
        if ([s isEqual:_oldName]) continue;
        [rows addObject:[NSButton buttonWithTitle:s target:self action:@selector(renamePassage:)]];
    }
    while ([list containsObject:[NSString stringWithFormat:@"Speaker %lu", (unsigned long)nextSpeaker]]) nextSpeaker++;
    [rows addObject:[NSButton buttonWithTitle:[NSString stringWithFormat:@"Speaker %lu", (unsigned long)nextSpeaker] target:self action:@selector(renamePassage:)]];
    NSStackView *stack = [NSStackView stackViewWithViews:rows];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 7;
    stack.edgeInsets = NSEdgeInsetsMake(12, 14, 12, 14);
    [_field.widthAnchor constraintEqualToConstant:NBNamingFieldWidth].active = YES;
    self.view = stack;
}
- (void)renameEverywhere:(id)s { (void)s; NSString *name = _field.stringValue; [_pop close]; nb_margin_rename_all(_oldName, name); }
- (void)renamePassage:(NSButton *)b { [_pop close]; nb_margin_rename_one(_at, b.title); }
@end

static NSPopover *g_naming;

void nb_margin_ask_name(NSUInteger at) {
    NSTextView *page = nb_page_view();
    NSRange r = speaker_name_at(at);
    if (r.location == NSNotFound) return;
    NBNamingController *ctrl = [NBNamingController new];
    ctrl.oldName = [page.string substringWithRange:r];
    ctrl.at = at;
    g_naming = [NSPopover new];
    g_naming.behavior = NSPopoverBehaviorSemitransient;
    g_naming.contentViewController = ctrl;
    ctrl.pop = g_naming;
    nb_margin_update_rects();
    NSRect box = NSZeroRect;
    for (NBMarginItem *it in g_margins) {
        if (it.nameRange.location == r.location) { box = it.nameRect; break; }
    }
    if (NSIsEmptyRect(box)) {
        NSRange g = [page.layoutManager glyphRangeForCharacterRange:r actualCharacterRange:NULL];
        box = NSOffsetRect([page.layoutManager boundingRectForGlyphRange:g inTextContainer:page.textContainer],
                           page.textContainerOrigin.x, page.textContainerOrigin.y);
    }
    [g_naming showRelativeToRect:box ofView:page preferredEdge:NSRectEdgeMaxY];
    [ctrl.field.window makeFirstResponder:ctrl.field];
    [ctrl.field selectText:nil];
}

NSPopover *nb_margin_naming_popover(void) { return g_naming; }
NSTextField *nb_margin_naming_field(void) {
    return [g_naming.contentViewController isKindOfClass:NBNamingController.class]
         ? ((NBNamingController *)g_naming.contentViewController).field : nil;
}
