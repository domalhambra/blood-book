// The note text view: loading, reading, appending, Markdown styling, and search highlights.
// Leaves margin drawing to margin.m, highlights to highlights.m, and live voice edits to live.m.
#import <AppKit/AppKit.h>
#include <math.h>
#import "events.h"
#import "highlights.h"
#import "internal.h"
#import "page.h"

static const CGFloat NBBaseFontSize = 16.0;
static const CGFloat NBBaseLineHeight = 25.0;
static const CGFloat NBHeadingMaxSize = 24.0;
static const CGFloat NBHeadingStep = 2.0;
static const CGFloat NBSmallFontSize = 12.0;
static const CGFloat NBTightParagraphSpacing = 14.0;
static const CGFloat NBDefaultUnderRoom = 88.0;
static const CGFloat NBMinTextWidth = 100.0;
static const CGFloat NBScrollSelDelayMs = 30.0;

static NSScrollView *g_scroll;
static NSTextView *g_page;
static bool g_loading;
static bool g_programmatic;
static bool g_mouse_down;
static bool g_scroll_sel_queued;
static CGFloat g_under = NBDefaultUnderRoom;
static NSArray<NSString *> *g_search_words;
static NSRange g_first_audio = { NSNotFound, 0 };

static NSFont *base_font(void) {
    return [NSFont systemFontOfSize:NBBaseFontSize];
}

NSDictionary *nb_page_base_style(void) {
    NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
    p.minimumLineHeight = NBBaseLineHeight;
    return @{
        NSFontAttributeName: base_font(),
        NSForegroundColorAttributeName: nb_ink_color(),
        NSParagraphStyleAttributeName: p,
    };
}

CGFloat nb_page_top_inset(void) {
    return nb_margin_title().length ? NBHeadTop + NBHeadHeight + NBHeadGap : NBHeadTop;
}

CGFloat nb_page_bottom_inset(void) {
    return MAX(NBHeadTop, g_under);
}

NSTextView *nb_page_view(void) { return g_page; }
NSScrollView *nb_scroll_view(void) { return g_scroll; }
NSRange nb_page_first_audio_range(void) { return g_first_audio; }
bool nb_page_is_mouse_down(void) { return g_mouse_down; }
void nb_page_set_loading(bool loading) { g_loading = loading; }

static NSRange first_audio_in(NSString *t) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:NBPatternAudio
                                                                        options:NSRegularExpressionAnchorsMatchLines
                                                                          error:nil];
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

NSUInteger nb_page_prefix_len_at(NSString *t, NSUInteger paraLoc) {
    if (paraLoc >= t.length) return 0;
    NSRange line = [t paragraphRangeForRange:NSMakeRange(paraLoc, 0)];
    NSRegularExpression *reLabel = [NSRegularExpression regularExpressionWithPattern:NBPatternLabel options:0 error:nil];
    NSTextCheckingResult *m = [reLabel firstMatchInString:t options:0 range:line];
    if (m) return m.range.length;
    NSRegularExpression *reTime = [NSRegularExpression regularExpressionWithPattern:NBPatternTimeOnly options:0 error:nil];
    m = [reTime firstMatchInString:t options:0 range:line];
    return m ? m.range.length : 0;
}

NSUInteger nb_page_first_visible_pos(NSString *t) {
    NSRange fa = first_audio_in(t);
    NSUInteger pos = (fa.location == 0) ? NSMaxRange(fa) : 0;
    if (pos < t.length) pos += nb_page_prefix_len_at(t, pos);
    return MIN(pos, t.length);
}

static void style_markdown_runs(NSTextStorage *ts, NSString *t, NSColor *mute, NSRange firstAudio) {
    nb_each_match(@"^(#{1,6})[ \\t]+(.*)$", t, ^(NSTextCheckingResult *m) {
        CGFloat size = MAX(NBBaseFontSize, NBHeadingMaxSize - NBHeadingStep * (CGFloat)[m rangeAtIndex:1].length);
        [ts addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:size weight:NSFontWeightSemibold] range:m.range];
        [ts addAttribute:NSForegroundColorAttributeName value:mute range:[m rangeAtIndex:1]];
    });
    nb_each_match(@"\\*\\*[^*\\n]+\\*\\*", t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:NBBaseFontSize weight:NSFontWeightSemibold] range:m.range];
    });
    nb_each_match(@"^>.*$", t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:NSForegroundColorAttributeName value:mute range:m.range];
    });
    nb_each_match(NBPatternHighlight, t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:NBAttrHide value:@1 range:NSMakeRange(m.range.location, 2)];
        [ts addAttribute:NBAttrHide value:@1 range:NSMakeRange(NSMaxRange(m.range) - 2, 2)];
        [ts addAttribute:NSBackgroundColorAttributeName value:nb_mark_color() range:[m rangeAtIndex:1]];
    });
    NSFont *small = [NSFont systemFontOfSize:NBSmallFontSize weight:NSFontWeightRegular];
    // First audio link is hidden and takes no room; later ones show only their quiet middle.
    __block bool sawAudio = false;
    nb_each_match(@"^(\\[Audio(?: from |, )?)([^\\]\\n]+)(\\]\\([^)\\n]+\\))", t, ^(NSTextCheckingResult *m) {
        if (!sawAudio) {
            sawAudio = true;
            [ts addAttribute:NSLinkAttributeName value:@"0" range:m.range];
            if (firstAudio.location != NSNotFound) {
                for (NSUInteger i = firstAudio.location; i < NSMaxRange(firstAudio); i++) {
                    NSNumber *v = [t characterAtIndex:i] == '\n' ? @2 : @1;
                    [ts addAttribute:NBAttrHide value:v range:NSMakeRange(i, 1)];
                }
            }
        } else {
            [ts addAttribute:NBAttrHide value:@1 range:[m rangeAtIndex:1]];
            [ts addAttribute:NBAttrHide value:@1 range:[m rangeAtIndex:3]];
            [ts addAttributes:@{ NSLinkAttributeName: @"0", NSFontAttributeName: small, NSForegroundColorAttributeName: mute } range:[m rangeAtIndex:2]];
        }
    });
    nb_each_match(@"^\\(Audio deleted\\)$", t, ^(NSTextCheckingResult *m) {
        [ts addAttributes:@{ NSFontAttributeName: small, NSForegroundColorAttributeName: mute } range:m.range];
    });
}

static NSArray<NBMarginItem *> *style_margin_prefixes(NSTextStorage *ts, NSString *t) {
    NSMutableArray<NBMarginItem *> *items = [NSMutableArray new];
    NSMutableIndexSet *labeled = [NSMutableIndexSet new];
    NSMutableParagraphStyle *tight = [nb_page_base_style()[NSParagraphStyleAttributeName] mutableCopy];
    tight.paragraphSpacing = NBTightParagraphSpacing;
    nb_each_match(NBPatternLabel, t, ^(NSTextCheckingResult *m) {
        NSRange tr = [m rangeAtIndex:1], nr = [m rangeAtIndex:3];
        NSString *tsStr = [t substringWithRange:NSMakeRange(tr.location + 1, tr.length - 2)];
        NSArray<NSString *> *p = [tsStr componentsSeparatedByString:@":"];
        int s = p.count == 3 ? p[0].intValue * 3600 + p[1].intValue * 60 + p[2].intValue
                             : p[0].intValue * 60 + p[1].intValue;
        NSString *sec = [NSString stringWithFormat:@"%d", s];
        [ts addAttribute:NBAttrHide value:@1 range:m.range];
        [ts addAttribute:NSLinkAttributeName value:sec range:tr];
        [ts addAttribute:NSLinkAttributeName value:@"who" range:nr];
        NSRange para = [t paragraphRangeForRange:m.range];
        if (NSMaxRange(para) < t.length && [t characterAtIndex:NSMaxRange(para)] != '\n')
            [ts addAttribute:NSParagraphStyleAttributeName value:tight range:para];
        [labeled addIndex:m.range.location];
        NBMarginItem *it = [NBMarginItem new];
        it.prefixRange = m.range; it.nameRange = nr; it.timeRange = tr;
        it.name = [t substringWithRange:nr]; it.timeText = tsStr; it.seconds = sec;
        [items addObject:it];
    });
    nb_each_match(NBPatternTimeOnly, t, ^(NSTextCheckingResult *m) {
        if ([labeled containsIndex:m.range.location]) return;
        NSRange tr = [m rangeAtIndex:1], h = [m rangeAtIndex:2];
        int s = (h.length ? [t substringWithRange:h].intValue * 3600 : 0)
              + [t substringWithRange:[m rangeAtIndex:3]].intValue * 60
              + [t substringWithRange:[m rangeAtIndex:4]].intValue;
        NSString *sec = [NSString stringWithFormat:@"%d", s];
        [ts addAttribute:NBAttrHide value:@1 range:m.range];
        [ts addAttribute:NSLinkAttributeName value:sec range:tr];
        NBMarginItem *it = [NBMarginItem new];
        it.prefixRange = m.range; it.nameRange = NSMakeRange(NSNotFound, 0); it.timeRange = tr;
        it.name = @""; it.timeText = [t substringWithRange:NSMakeRange(tr.location + 1, tr.length - 2)]; it.seconds = sec;
        [items addObject:it];
    });
    return items;
}

// Light Markdown styling. It changes how the text looks, never the underlying characters.
void nb_page_style_storage(NSTextStorage *ts) {
    NSString *t = ts.string;
    NSRange all = NSMakeRange(0, ts.length);
    NSColor *mute = nb_mute_color();
    NSRange firstAudio = first_audio_in(t);
    [ts beginEditing];
    [ts removeAttribute:NSLinkAttributeName range:all];
    [ts removeAttribute:NBAttrHide range:all];
    [ts removeAttribute:NSBackgroundColorAttributeName range:all];
    [ts addAttributes:nb_page_base_style() range:all];
    style_markdown_runs(ts, t, mute, firstAudio);
    NSArray<NBMarginItem *> *items = style_margin_prefixes(ts, t);
    [ts enumerateAttribute:NBAttrSoft inRange:all options:0 usingBlock:^(id v, NSRange r, BOOL *stop) {
        (void)stop;
        if (v) [ts addAttribute:NSForegroundColorAttributeName value:mute range:r];
    }];
    [ts endEditing];
    if (g_page && ts == g_page.textStorage) {
        g_first_audio = firstAudio;
        nb_margin_set_items(items);
        nb_margin_update_head_lights();
        [g_page setNeedsDisplay:YES];
    }
}

void nb_page_style(void) {
    nb_page_style_storage(g_page.textStorage);
    g_page.typingAttributes = nb_page_base_style();
}

void nb_page_show_marks(void) {
    NSLayoutManager *lm = g_page.layoutManager;
    NSString *t = g_page.string;
    [lm removeTemporaryAttribute:NSBackgroundColorAttributeName forCharacterRange:NSMakeRange(0, t.length)];
    for (NSString *w in g_search_words) {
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
NSString *nb_page_plain(NSString *t, NSRange r) {
    NSMutableString *s = [[t substringWithRange:r] mutableCopy];
    NSRange around = [t paragraphRangeForRange:r];
    NSMutableArray *marks = [NSMutableArray new];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:NBPatternHighlight options:0 error:nil];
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
NSString *nb_page_clean(NSString *t, NSRange sel) {
    NSRegularExpression *label = [NSRegularExpression regularExpressionWithPattern:NBPatternLabel options:0 error:nil];
    NSRegularExpression *time = [NSRegularExpression regularExpressionWithPattern:@"^\\[(?:\\d+:)?\\d+:\\d\\d\\] ?" options:0 error:nil];
    NSMutableArray<NSArray *> *parts = [NSMutableArray new];
    NSMutableSet *names = [NSMutableSet new];
    __block bool spoken = false;
    [t enumerateSubstringsInRange:[t paragraphRangeForRange:sel] options:NSStringEnumerationByParagraphs
                       usingBlock:^(NSString *line, NSRange r, NSRange e, BOOL *stop) {
        (void)e; (void)stop;
        NSRange whole = NSMakeRange(0, line.length);
        NSTextCheckingResult *m = [label firstMatchInString:line options:0 range:whole]
                               ?: [time firstMatchInString:line options:0 range:whole];
        NSString *name = m.numberOfRanges > 3 ? [line substringWithRange:[m rangeAtIndex:3]] : @"";
        if (m) spoken = true;
        NSUInteger from = MAX(r.location + m.range.length, sel.location), to = MIN(NSMaxRange(r), NSMaxRange(sel));
        if (to <= from) return;
        NSString *said = [nb_page_plain(t, NSMakeRange(from, to - from)) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!said.length || [said hasPrefix:@"[Audio"]) return;
        if (name.length) [names addObject:name];
        [parts addObject:@[ name, said ]];
    }];
    if (!spoken) return nb_page_plain(t, sel);
    NSMutableArray *out = [NSMutableArray new];
    NSString *last = @"";
    for (NSArray *p in parts) {
        [out addObject:names.count > 1 && [p[0] length] && ![p[0] isEqual:last]
            ? [NSString stringWithFormat:@"**%@:** %@", p[0], p[1]] : p[1]];
        last = p[0];
    }
    return [out componentsJoinedByString:@"\n\n"];
}

void nb_page_layout_insets(void) {
    if (!g_page) return;
    CGFloat top = nb_page_top_inset(), bot = nb_page_bottom_inset();
    g_page.textContainerInset = NSMakeSize(0, (top + bot) / 2.0);
    CGFloat width = g_page.bounds.size.width;
    CGFloat contentWidth = MAX(NBMinTextWidth, width - NBPageColLeft - NBPageColRight);
    g_page.textContainer.containerSize = NSMakeSize(contentWidth, CGFLOAT_MAX);
    nb_margin_layout_head(contentWidth);
    [g_page.layoutManager ensureLayoutForTextContainer:g_page.textContainer];
    nb_margin_place(true);
    [g_page setNeedsDisplay:YES];
}

// Replaces text as if typed, so the change participates in Undo.
void nb_page_swap(NSRange range, NSString *replacement) {
    g_programmatic = true;
    bool ok = [g_page shouldChangeTextInRange:range replacementString:replacement];
    g_programmatic = false;
    if (!ok) return;
    [g_page.textStorage replaceCharactersInRange:range withString:replacement];
    [g_page didChangeText];
}

// Text view with a left speaker/time margin and clean Markdown copy/paste.
@interface NBPageText : NSTextView
@property (nonatomic) NSTrackingArea *marginTrack;
@end
@implementation NBPageText
- (NSPoint)textContainerOrigin { return NSMakePoint(NBPageColLeft, nb_page_top_inset()); }
- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    CGFloat cw = MAX(NBMinTextWidth, newSize.width - NBPageColLeft - NBPageColRight);
    if (fabs(self.textContainer.containerSize.width - cw) > 0.5)
        self.textContainer.containerSize = NSMakeSize(cw, CGFLOAT_MAX);
    nb_margin_layout_head(cw);
    nb_margin_place(true);
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_marginTrack) [self removeTrackingArea:_marginTrack];
    _marginTrack = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                                  owner:self userInfo:nil];
    [self addTrackingArea:_marginTrack];
}
- (void)mouseMoved:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (nb_margin_handle_mouse_moved(self, p)) return;
    [super mouseMoved:e];
}
- (void)mouseExited:(NSEvent *)e {
    nb_margin_clear_hover();
    [super mouseExited:e];
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (nb_margin_handle_mouse_down(self, p)) return;
    if (p.x < NBPageColLeft && p.y >= nb_page_top_inset()) {
        NSUInteger idx = [self characterIndexForInsertionAtPoint:NSMakePoint(NBPageColLeft + 1.0, p.y)];
        if (idx <= self.string.length) {
            NSRange para = [self.string paragraphRangeForRange:NSMakeRange(MIN(idx, self.string.length), 0)];
            NSUInteger body = para.location + nb_page_prefix_len_at(self.string, para.location);
            if (g_first_audio.location == 0 && body < NSMaxRange(g_first_audio)) body = nb_page_first_visible_pos(self.string);
            [self.window makeFirstResponder:self];
            self.selectedRange = NSMakeRange(MIN(body, self.string.length), 0);
            nb_highlights_post_sel_if_changed();
            return;
        }
    }
    g_mouse_down = true;
    [super mouseDown:e];
    g_mouse_down = false;
    nb_highlights_post_sel_if_changed();
}
// Copying gives other apps clean text; pasting back into a note keeps times and speaker names.
- (void)copy:(id)sender {
    (void)sender;
    NSRange r = self.selectedRange;
    if (!r.length) return;
    NSPasteboard *p = NSPasteboard.generalPasteboard;
    [p clearContents];
    [p setString:nb_page_clean(self.string, r) forType:NSPasteboardTypeString];
    [p setString:[self.string substringWithRange:r] forType:NBPasteboardRawType];
}
- (void)cut:(id)sender {
    if (!self.selectedRange.length) return;
    [self copy:sender];
    [self insertText:@"" replacementRange:self.selectedRange];
}
- (void)paste:(id)sender {
    NSString *raw = [NSPasteboard.generalPasteboard stringForType:NBPasteboardRawType];
    if (raw) [self insertText:raw replacementRange:self.selectedRange];
    else [super paste:sender];
}
@end

// Layout manager that rounds highlight corners and gives them vertical breathing room.
@interface NBPageLayout : NSLayoutManager
@end
@implementation NBPageLayout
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

// Coordinates glyph hiding, protected prefixes, link clicks, and edit notifications.
@interface NBPageDelegate : NSObject <NSTextViewDelegate, NSTextStorageDelegate, NSLayoutManagerDelegate>
@end
@implementation NBPageDelegate
- (NSUInteger)layoutManager:(NSLayoutManager *)lm shouldGenerateGlyphs:(const CGGlyph *)g properties:(const NSGlyphProperty *)p characterIndexes:(const NSUInteger *)c font:(NSFont *)f forGlyphRange:(NSRange)r {
    NSGlyphProperty *q = malloc(r.length * sizeof *q);
    bool any = false;
    for (NSUInteger i = 0; i < r.length; i++) {
        int how = c[i] < lm.textStorage.length ? [[lm.textStorage attribute:NBAttrHide atIndex:c[i] effectiveRange:NULL] intValue] : 0;
        q[i] = how == 1 ? NSGlyphPropertyNull : how == 2 ? NSGlyphPropertyControlCharacter : p[i];
        any |= how != 0;
    }
    if (any) [lm setGlyphs:g properties:q characterIndexes:c font:f forGlyphRange:r];
    free(q);
    return any ? r.length : 0;
}
- (NSControlCharacterAction)layoutManager:(NSLayoutManager *)lm shouldUseAction:(NSControlCharacterAction)a forControlCharacterAtIndex:(NSUInteger)i {
    return [[lm.textStorage attribute:NBAttrHide atIndex:i effectiveRange:NULL] intValue] == 2 ? NSControlCharacterActionZeroAdvancement : a;
}
- (void)textStorage:(NSTextStorage *)ts didProcessEditing:(NSTextStorageEditActions)did range:(NSRange)r changeInLength:(NSInteger)by {
    nb_live_did_edit(ts, did, r, by);
}
- (BOOL)textView:(NSTextView *)v clickedOnLink:(id)link atIndex:(NSUInteger)at {
    if ([link isEqual:@"who"]) { nb_margin_ask_name(at); return YES; }
    // The audio is the nearest link above the time, or the first one below it.
    NSString *t = v.string;
    __block NSString *file = nil;
    nb_each_match(@"^\\[Audio[^\\]\\n]*\\]\\(([^)\\n]+)\\)", t, ^(NSTextCheckingResult *m) {
        if (!file || m.range.location <= at) file = [t substringWithRange:[m rangeAtIndex:1]];
    });
    nb_post(file ? [NSString stringWithFormat:@"hear %@ %@", link, file] : @"E The audio for this was deleted.");
    return YES;
}
- (NSRange)textView:(NSTextView *)v willChangeSelectionFromCharacterRange:(NSRange)oldSel toCharacterRange:(NSRange)newSel {
    if (g_loading || newSel.length > 0) return newSel;
    NSString *t = v.string;
    NSUInteger loc = newSel.location;
    if (g_first_audio.location != NSNotFound && loc >= g_first_audio.location && loc < NSMaxRange(g_first_audio)) {
        if (g_first_audio.location == 0) loc = nb_page_first_visible_pos(t);
        else loc = oldSel.location <= g_first_audio.location ? g_first_audio.location : MIN(NSMaxRange(g_first_audio), t.length);
        return NSMakeRange(MIN(loc, t.length), 0);
    }
    if (loc < t.length) {
        NSRange para = [t paragraphRangeForRange:NSMakeRange(loc, 0)];
        NSUInteger pre = nb_page_prefix_len_at(t, para.location);
        if (pre > 0 && loc >= para.location && loc < para.location + pre) {
            NSUInteger body = para.location + pre;
            if (oldSel.length == 0 && oldSel.location == body && loc < body && para.location > 0) {
                NSUInteger prev = para.location - 1;
                if (g_first_audio.location == 0 && prev < NSMaxRange(g_first_audio)) return NSMakeRange(body, 0);
                return NSMakeRange(prev, 0);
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
- (void)textViewDidChangeSelection:(NSNotification *)n { (void)n; nb_highlights_post_sel_if_changed(); }
- (void)textDidChange:(NSNotification *)n {
    (void)n;
    if (g_loading) return;
    if (!g_page.hasMarkedText) { nb_page_style(); nb_page_show_marks(); }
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
            NSUInteger pre = nb_page_prefix_len_at(t, para.location);
            if (pre > 0 && sel.location <= para.location + pre) return YES;
        }
    }
    if (sel.length == 0 && (c == @selector(deleteForward:) || c == @selector(deleteWordForward:))) {
        if (g_first_audio.location != NSNotFound && sel.location == g_first_audio.location) return YES;
        if (sel.location < t.length && [t characterAtIndex:sel.location] == '\n'
            && sel.location + 1 < t.length && nb_page_prefix_len_at(t, sel.location + 1) > 0) return YES;
    }
    return NO;
}
@end
static NBPageDelegate *g_delegate;

id<NSTextViewDelegate, NSTextStorageDelegate, NSLayoutManagerDelegate> nb_page_delegate(void) {
    return g_delegate;
}

void nb_page_attach(NSWindow *win) {
    g_scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    g_scroll.hasVerticalScroller = YES;
    g_scroll.drawsBackground = NO;
    g_scroll.contentView.postsBoundsChangedNotifications = YES;
    NSTextStorage *store = [NSTextStorage new];
    NSLayoutManager *lm = [NBPageLayout new];
    NSTextContainer *box = [[NSTextContainer alloc] initWithSize:NSMakeSize(400, CGFLOAT_MAX)];
    box.widthTracksTextView = NO;
    box.lineFragmentPadding = 0;
    [store addLayoutManager:lm];
    [lm addTextContainer:box];
    g_page = [[NBPageText alloc] initWithFrame:NSMakeRect(0, 0, 400, 100) textContainer:box];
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
    g_delegate = [NBPageDelegate new];
    g_page.delegate = g_delegate;
    lm.delegate = g_delegate;
    g_page.linkTextAttributes = @{ NSCursorAttributeName: NSCursor.pointingHandCursor };
    g_page.typingAttributes = nb_page_base_style();
    nb_margin_attach(g_page);
    g_scroll.documentView = g_page;
    [win.contentView addSubview:g_scroll];
    [NSNotificationCenter.defaultCenter addObserverForName:NSViewBoundsDidChangeNotification object:g_scroll.contentView queue:nil
                                                usingBlock:^(NSNotification *n) {
        (void)n;
        nb_margin_place(false);
        if (!g_scroll_sel_queued && (nb_highlights_last_sel() > 0 || nb_sel() > 0)) {
            g_scroll_sel_queued = true;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NBScrollSelDelayMs * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                g_scroll_sel_queued = false;
                nb_highlights_post_sel_if_changed();
            });
        }
    }];
}

void nb_page_refresh_theme(bool dark) {
    if (!g_page) return;
    g_scroll.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    g_page.insertionPointColor = nb_ink_color();
    nb_margin_refresh_theme();
    nb_page_style();
}

int32_t nb_set_text(const uint8_t *s, size_t n, uint32_t editable) {
    if (!g_page) return -1;
    g_loading = true;
    [g_page.layoutManager replaceTextStorage:[[NSTextStorage alloc] initWithString:nb_str(s, n)]];
    g_page.editable = editable != 0;
    nb_page_style();
    nb_page_show_marks();
    [g_page.undoManager removeAllActions];
    g_page.selectedRange = NSMakeRange(nb_page_first_visible_pos(g_page.string), 0);
    [g_page scrollPoint:NSZeroPoint];
    g_loading = false;
    nb_highlights_post_sel_if_changed();
    return 0;
}

int64_t nb_text_len(void) {
    return (int64_t)[g_page.string lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
}

int64_t nb_get_text(uint8_t *buf, size_t len) {
    return nb_give(g_page.string ?: @"", buf, len);
}

int32_t nb_marks(const uint8_t *s, size_t n) {
    NSMutableArray *words = [NSMutableArray new];
    for (NSString *part in [nb_str(s, n) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) {
        if (part.length > 1) [words addObject:part];
    }
    g_search_words = words;
    if (g_page) nb_page_show_marks();
    return 0;
}

int32_t nb_page_append(const uint8_t *s, size_t n) {
    if (!g_page) return -1;
    NSString *add = nb_str(s, n);
    if (!add.length) return 0;
    NSRange sel = g_page.selectedRange;
    NSPoint scroll = g_page.enclosingScrollView ? g_page.enclosingScrollView.contentView.bounds.origin : NSZeroPoint;
    NSRange at = NSMakeRange(g_page.string.length, 0);
    if ([g_page shouldChangeTextInRange:at replacementString:add]) {
        [g_page.textStorage replaceCharactersInRange:at withAttributedString:[[NSAttributedString alloc] initWithString:add attributes:nb_page_base_style()]];
        [g_page didChangeText];
    }
    nb_page_style();
    nb_page_show_marks();
    if (NSMaxRange(sel) <= g_page.string.length) g_page.selectedRange = sel;
    if (g_page.enclosingScrollView) [g_page.enclosingScrollView.contentView scrollToPoint:scroll];
    return 0;
}

int32_t nb_audio_gone(const uint8_t *path, size_t n) {
    NSTextStorage *ts = g_page.textStorage;
    NSString *tail = [NSString stringWithFormat:@"](%@)", nb_str(path, n)];
    NSRange r = [ts.string rangeOfString:tail];
    if (r.location == NSNotFound) return -1;
    NSRange line = [ts.string lineRangeForRange:r];
    NSUInteger from = [ts.string rangeOfString:@"[" options:0 range:line].location;
    [ts replaceCharactersInRange:NSMakeRange(from, NSMaxRange(r) - from) withString:@"(Audio deleted)"];
    nb_page_style();
    nb_post(@"edit");
    return 0;
}

int32_t nb_under(float points) {
    g_under = MAX(0.0f, points);
    nb_page_layout_insets();
    return 0;
}
