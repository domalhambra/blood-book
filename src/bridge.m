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
static NSString *const kWord = @"notebook.word", *const kSoft = @"notebook.soft";
// How a character of a speaker label is drawn: 1 not at all, 2 as the gap that lines up the words.
static NSString *const kHide = @"notebook.hide";
static const CGFloat MARGIN = 150;
// `==text==`, on one line.
static NSString *const kLight = @"==(?=[^=\\s])([^\\n]+?)(?<=[^=\\s])==(?!=)";
static NSString *const kLabel = @"^(\\[(?:\\d+:)?\\d+:\\d\\d\\]) (\\*\\*)([^*:\\n]+)(:\\*\\*)( ?)";
static NSTextStorage *g_live;   // the note being written by voice
static NSUInteger g_at;         // where its next word goes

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
    p.lineHeightMultiple = 1.25;
    return @{ NSFontAttributeName: base_font(), NSForegroundColorAttributeName: NSColor.labelColor, NSParagraphStyleAttributeName: p };
}

static void each(NSString *pattern, NSString *text, void (^use)(NSTextCheckingResult *)) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionAnchorsMatchLines error:nil];
    [re enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) { (void)f; (void)stop; use(m); }];
}

// Light Markdown styling. It changes how the text looks, never the text.
static void style(NSTextStorage *ts) {
    NSString *t = ts.string;
    NSRange all = NSMakeRange(0, ts.length);
    [ts beginEditing];
    [ts removeAttribute:NSLinkAttributeName range:all];
    [ts removeAttribute:kHide range:all];
    [ts removeAttribute:NSBackgroundColorAttributeName range:all];
    [ts addAttributes:base_style() range:all];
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
    each(kLight, t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:kHide value:@1 range:NSMakeRange(m.range.location, 2)];
        [ts addAttribute:kHide value:@1 range:NSMakeRange(NSMaxRange(m.range) - 2, 2)];
        [ts addAttribute:NSBackgroundColorAttributeName value:[NSColor.systemYellowColor colorWithAlphaComponent:0.32] range:[m rangeAtIndex:1]];
    });
    // `[12:04]` at the start of a paragraph plays that moment. `[Audio, ...](file)` plays from the start.
    NSFont *small = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    each(@"^\\[(?:(\\d+):)?(\\d+):(\\d\\d)\\]", t, ^(NSTextCheckingResult *m) {
        NSRange h = [m rangeAtIndex:1];
        int s = (h.length ? [t substringWithRange:h].intValue * 3600 : 0) + [t substringWithRange:[m rangeAtIndex:2]].intValue * 60 + [t substringWithRange:[m rangeAtIndex:3]].intValue;
        [ts addAttributes:@{ NSLinkAttributeName: [NSString stringWithFormat:@"%d", s], NSFontAttributeName: small, NSForegroundColorAttributeName: NSColor.controlAccentColor } range:m.range];
    });
    each(@"^\\[Audio[^\\]\\n]*\\]\\([^)\\n]+\\)", t, ^(NSTextCheckingResult *m) {
        [ts addAttributes:@{ NSLinkAttributeName: @"0", NSFontAttributeName: small, NSForegroundColorAttributeName: NSColor.controlAccentColor } range:m.range];
    });
    // A speaker's name sits in the margin beside what they said.
    NSMutableParagraphStyle *side = [base_style()[NSParagraphStyleAttributeName] mutableCopy];
    side.headIndent = MARGIN;
    each(kLabel, t, ^(NSTextCheckingResult *m) {
        [ts addAttribute:NSParagraphStyleAttributeName value:side range:[t paragraphRangeForRange:m.range]];
        [ts addAttribute:kHide value:@1 range:[m rangeAtIndex:2]];
        [ts addAttribute:kHide value:@1 range:[m rangeAtIndex:4]];
        if ([m rangeAtIndex:5].length) [ts addAttribute:kHide value:@2 range:[m rangeAtIndex:5]];
        [ts addAttributes:@{ NSLinkAttributeName: @"who", NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold], NSForegroundColorAttributeName: NSColor.secondaryLabelColor } range:[m rangeAtIndex:3]];
    });
    [ts enumerateAttribute:kSoft inRange:all options:0 usingBlock:^(id v, NSRange r, BOOL *stop) {
        (void)stop;
        if (v) [ts addAttribute:NSForegroundColorAttributeName value:NSColor.secondaryLabelColor range:r];
    }];
    [ts endEditing];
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

// Copying gives other apps the clean text. Pasting back into a note keeps times and names.
static NSPasteboardType const kRaw = @"local.voice-notebook.text";
@interface NotebookText : NSTextView
@end
@implementation NotebookText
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

// Keeps a highlight's color out of the margin where the names are.
@interface NotebookLayout : NSLayoutManager
@end
@implementation NotebookLayout
- (void)fillBackgroundRectArray:(const NSRect *)rects count:(NSUInteger)n forCharacterRange:(NSRange)r color:(NSColor *)c {
    NSParagraphStyle *p = r.location < self.textStorage.length ? [self.textStorage attribute:NSParagraphStyleAttributeName atIndex:r.location effectiveRange:NULL] : nil;
    CGFloat left = p.headIndent > 0 && [self.textStorage attribute:NSBackgroundColorAttributeName atIndex:r.location effectiveRange:NULL] ? g_page.textContainerOrigin.x + g_page.textContainer.lineFragmentPadding + p.headIndent : 0;
    NSRect *q = malloc(n * sizeof *q);
    for (NSUInteger i = 0; i < n; i++) {
        q[i] = rects[i];
        if (q[i].origin.x < left) { q[i].size.width = MAX(0, NSMaxX(q[i]) - left); q[i].origin.x = left; }
    }
    [super fillBackgroundRectArray:q count:n forCharacterRange:r color:c];
    free(q);
}
@end

// Changes text as if typed, so it can be undone.
static void swap(NSRange r, NSString *with) {
    if (![g_page shouldChangeTextInRange:r replacementString:with]) return;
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
    NSRange g = [g_page.layoutManager glyphRangeForCharacterRange:r actualCharacterRange:NULL];
    NSRect box = NSOffsetRect([g_page.layoutManager boundingRectForGlyphRange:g inTextContainer:g_page.textContainer], g_page.textContainerOrigin.x, g_page.textContainerOrigin.y);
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

// The list of this note's highlights.
@interface Lights : NSViewController
@property (weak) NSPopover *pop;
@end
static NSPopover *g_lights;
@implementation Lights
- (void)loadView {
    NSString *t = g_page.string;
    NSMutableArray *rows = [NSMutableArray new];
    NSUInteger i = 0;
    for (NSValue *v in groups(t)) {
        NSArray<NSArray<NSString *> *> *parts = parts_in(t, v.rangeValue);
        NSMutableArray *said = [NSMutableArray new];
        for (NSArray *p in parts) [said addObject:p[2]];
        NSTextField *words = [NSTextField wrappingLabelWithString:[said componentsJoinedByString:@" "]];
        words.maximumNumberOfLines = 3;
        words.cell.truncatesLastVisibleLine = YES;
        words.selectable = NO;
        words.preferredMaxLayoutWidth = 340;
        [words.widthAnchor constraintEqualToConstant:340].active = YES;
        NSString *who = parts.count ? [[@[ parts[0][0], parts[0][1] ] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@", "] : @"";
        NSMutableArray *line = [NSMutableArray new];
        if (who.length) [line addObject:small_text(who)];
        for (NSString *title in @[ @"Show", @"Copy quote", @"Inspiration" ]) {
            NSButton *b = [NSButton buttonWithTitle:title target:self action:@selector(act:)];
            b.controlSize = NSControlSizeSmall;
            b.font = [NSFont systemFontOfSize:11];
            b.tag = (NSInteger)i;
            [line addObject:b];
        }
        NSStackView *row = [NSStackView stackViewWithViews:@[ words, [NSStackView stackViewWithViews:line] ]];
        row.orientation = NSUserInterfaceLayoutOrientationVertical;
        row.alignment = NSLayoutAttributeLeading;
        row.spacing = 5;
        [rows addObject:row];
        i++;
    }
    if (!rows.count) [rows addObject:small_text(@"No highlights yet. Select some words, then press ⇧⌘H.")];
    NSStackView *all = [NSStackView stackViewWithViews:rows];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.alignment = NSLayoutAttributeLeading;
    all.spacing = 16;
    all.edgeInsets = NSEdgeInsetsMake(14, 16, 14, 16);
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [all layoutSubtreeIfNeeded];
    NSScrollView *s = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 372, MIN(420, all.fittingSize.height))];
    s.drawsBackground = NO;
    s.hasVerticalScroller = YES;
    NSClipView *clip = [NSClipView new];
    clip.drawsBackground = NO;
    s.contentView = clip;
    s.documentView = all;
    [NSLayoutConstraint activateConstraints:@[ [all.topAnchor constraintEqualToAnchor:clip.topAnchor], [all.leadingAnchor constraintEqualToAnchor:clip.leadingAnchor], [all.widthAnchor constraintEqualToConstant:372] ]];
    self.view = s;
    self.preferredContentSize = s.frame.size;
}
- (void)viewDidAppear {
    [super viewDidAppear];
    NSScrollView *s = (NSScrollView *)self.view;
    NSView *d = s.documentView;
    if (!d.flipped) [d scrollPoint:NSMakePoint(0, NSMaxY(d.bounds))];
}
- (void)act:(NSButton *)b {
    NSArray *g = groups(g_page.string);
    [_pop close];
    if (b.tag >= (NSInteger)g.count) return;
    if ([b.title isEqual:@"Show"]) {
        NSRange r = [g[(NSUInteger)b.tag] rangeValue];
        [g_win makeFirstResponder:g_page];
        g_page.selectedRange = NSMakeRange(r.location, 0);
        [g_page scrollRangeToVisible:r];
        [g_page showFindIndicatorForRange:r];
    } else nb_post([NSString stringWithFormat:@"%@ %ld", [b.title isEqual:@"Copy quote"] ? @"take-copy" : @"take-send", (long)b.tag]);
}
@end
int32_t nb_lights_show(void) {
    Lights *l = [Lights new];
    g_lights = [NSPopover new];
    g_lights.behavior = NSPopoverBehaviorTransient;
    g_lights.contentViewController = l;
    l.pop = g_lights;
    NSRect b = g_scroll.frame;
    [g_lights showRelativeToRect:NSMakeRect(NSMaxX(b) - 215, NSMaxY(b) - 1, 1, 1) ofView:g_win.contentView preferredEdge:NSRectEdgeMinY];
    return 0;
}

int32_t nb_head(const uint8_t *title, size_t n, const uint8_t *meta, size_t m, const uint8_t *hint, size_t h) { (void)title; (void)n; (void)meta; (void)m; (void)hint; (void)h; return 0; }
int32_t nb_sel_x(void) { return -1; }
int32_t nb_sel_y(void) { return -1; }
int32_t nb_under(float points) { (void)points; return 0; }

int32_t nb_away(void) { return !NSApp.active; }
// Moves the floating box with the mouse button that is down now.
int32_t nb_drag_box(void) {
    for (NSWindow *w in NSApp.windows) if ([w.title isEqualToString:@"Notebook box"] && NSEvent.pressedMouseButtons & 1) {
        NSPoint at = NSEvent.mouseLocation;
        NSEvent *e = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:[w convertPointFromScreen:at] modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
        [w performWindowDragWithEvent:e];
    }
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
    return [[lm.textStorage attribute:kHide atIndex:i effectiveRange:NULL] intValue] == 2 ? NSControlCharacterActionWhitespace : a;
}
- (NSRect)layoutManager:(NSLayoutManager *)lm boundingBoxForControlGlyphAtIndex:(NSUInteger)g forTextContainer:(NSTextContainer *)box proposedLineFragment:(NSRect)line glyphPosition:(NSPoint)at characterIndex:(NSUInteger)i {
    (void)lm; (void)g; (void)i; (void)box;
    return NSMakeRect(at.x, at.y, MAX(8, MARGIN - at.x), line.size.height);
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
- (void)textViewDidChangeSelection:(NSNotification *)n {
    (void)n;
    int now = nb_sel();
    if (now != g_sel) { g_sel = now; nb_post([NSString stringWithFormat:@"sel %d", now]); }
}
- (void)textDidChange:(NSNotification *)n {
    (void)n;
    if (g_loading) return;
    if (!g_page.hasMarkedText) { style_page(); show_marks(); }
    nb_post(@"edit");
}
- (BOOL)textView:(NSTextView *)v doCommandBySelector:(SEL)c {
    (void)v;
    if (c == @selector(cancelOperation:)) { nb_post(@"find"); return YES; }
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
    NSLayoutManager *lm = [NotebookLayout new];
    NSTextContainer *box = [[NSTextContainer alloc] initWithSize:NSMakeSize(400, CGFLOAT_MAX)];
    box.widthTracksTextView = YES;
    [store addLayoutManager:lm];
    [lm addTextContainer:box];
    g_page = [[NotebookText alloc] initWithFrame:NSMakeRect(0, 0, 400, 100) textContainer:box];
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
    lm.delegate = g_delegate;
    g_page.linkTextAttributes = @{ NSCursorAttributeName: NSCursor.pointingHandCursor };
    g_page.typingAttributes = base_style();
    g_scroll.documentView = g_page;
    [g_win.contentView addSubview:g_scroll];
    nb_layout(g_top);
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResizeNotification object:g_win queue:nil usingBlock:^(NSNotification *n) { (void)n; nb_layout(g_top); }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidBecomeKeyNotification object:g_win queue:nil usingBlock:^(NSNotification *n) { (void)n; nb_post(@"front"); }];
    for (NSNotificationName name in @[ NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification ])
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; nb_post(@"moved"); }];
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

int64_t nb_stamp(uint32_t form, uint8_t *buf, size_t len) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = form ? @"MMM d 'at' h.mm a" : @"yyyy-MM-dd-HHmmss";
    return give([f stringFromDate:NSDate.date], buf, len);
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
    // Follow along only when the end of the note is already in view.
    bool follow = g_page.textStorage == g_live && NSMaxY(g_page.visibleRect) >= NSMaxY(g_page.bounds) - 40;
    change(NSMakeRange(at, 0), word(t, id, soft)); // moves g_at along
    if (follow) [g_page scrollRangeToVisible:NSMakeRange(g_at, 0)];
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
