// The live note being written by voice while recording, kept separate even when viewing another note.
// Leaves regular note editing to page.m and audio recording to sound.m.
#import <AppKit/AppKit.h>
#import "internal.h"
#import "live.h"

static const CGFloat NBFollowSlackPx = 40.0;

static NSTextStorage *g_live;
static NSUInteger g_insert_at;

NSTextStorage *nb_live_storage(void) { return g_live; }

void nb_live_did_edit(NSTextStorage *ts, NSTextStorageEditActions actions, NSRange range, NSInteger delta) {
    // Keep the voice's place when text before it changes.
    if (ts == g_live && (actions & NSTextStorageEditedCharacters) && range.location < g_insert_at) {
        g_insert_at = (NSUInteger)MAX((NSInteger)range.location, (NSInteger)g_insert_at + delta);
    }
}

// Updates the live note without moving the user's cursor or selection.
void nb_live_change(NSRange range, NSAttributedString *replacement) {
    NSTextView *page = nb_page_view();
    bool shown = page.textStorage == g_live;
    NSRange sel = page.selectedRange;
    NSUInteger end = range.location + replacement.length;
    [g_live replaceCharactersInRange:range withAttributedString:replacement];
    g_insert_at = MAX(g_insert_at, end);
    if (!shown) return;
    NSInteger grow = (NSInteger)replacement.length - (NSInteger)range.length;
    if (range.length && sel.location >= NSMaxRange(range)) {
        sel.location = (NSUInteger)((NSInteger)sel.location + grow);
    } else if (sel.location > range.location) {
        sel.location = range.length ? MIN(sel.location, end) : (NSUInteger)((NSInteger)sel.location + grow);
    }
    if (NSMaxRange(sel) <= g_live.length) page.selectedRange = sel;
}

static NSRange word_range(uint64_t wordId) {
    // Live words are near the end of what was written, so scan backwards.
    NSRange hit = NSMakeRange(NSNotFound, 0);
    NSUInteger i = g_live.length;
    while (wordId && i > 0) {
        NSRange r;
        NSNumber *v = [g_live attribute:NBAttrWord atIndex:i - 1 longestEffectiveRange:&r inRange:NSMakeRange(0, g_live.length)];
        if (v && v.unsignedLongLongValue == wordId) hit = hit.location == NSNotFound ? r : NSUnionRange(hit, r);
        i = r.location;
    }
    return hit;
}

static NSAttributedString *styled_word(NSString *t, uint64_t wordId, bool soft) {
    NSMutableDictionary *attrs = [nb_page_base_style() mutableCopy];
    attrs[NBAttrWord] = @(wordId);
    if (soft) {
        attrs[NBAttrSoft] = @YES;
        attrs[NSForegroundColorAttributeName] = NSColor.secondaryLabelColor;
    }
    return [[NSAttributedString alloc] initWithString:t attributes:attrs];
}

static void insert_word(uint64_t after, uint64_t before, NSString *text, uint64_t wordId, bool soft) {
    NSRange r = word_range(after);
    NSRange next = r.location == NSNotFound ? word_range(before) : r;
    NSUInteger at = r.location != NSNotFound ? NSMaxRange(r) : next.location != NSNotFound ? next.location : MIN(g_insert_at, g_live.length);
    if (soft && at > 0 && ![NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[g_live.string characterAtIndex:at - 1]]) {
        text = [@" " stringByAppendingString:text];
    }
    NSTextView *page = nb_page_view();
    // Follow along only when the end of the note is already in view (including room under it).
    bool follow = page.textStorage == g_live && NSMaxY(page.visibleRect) >= NSMaxY(page.bounds) - (nb_page_bottom_inset() + NBFollowSlackPx);
    nb_live_change(NSMakeRange(at, 0), styled_word(text, wordId, soft));
    if (follow) {
        [page.layoutManager ensureLayoutForTextContainer:page.textContainer];
        [page scrollRectToVisible:NSMakeRect(0, MAX(0, NSMaxY(page.bounds) - 1.0), 1.0, 1.0)];
    }
}

int32_t nb_live_begin(uint32_t at_cursor) {
    NSTextView *page = nb_page_view();
    if (!page) return -1;
    g_live = page.textStorage;
    g_live.delegate = nb_page_delegate();
    NSRange sel = page.selectedRange;
    g_insert_at = at_cursor && (sel.location > 0 || g_live.length == 0) ? NSMaxRange(sel) : g_live.length;
    return 0;
}

int32_t nb_live_show(void) {
    NSTextView *page = nb_page_view();
    if (!g_live || !page) return -1;
    nb_page_set_loading(true);
    if (page.textStorage != g_live) [page.layoutManager replaceTextStorage:g_live];
    page.editable = YES;
    nb_page_style();
    nb_page_show_marks();
    [page.undoManager removeAllActions];
    [page scrollRangeToVisible:NSMakeRange(MIN(g_insert_at, g_live.length), 0)];
    nb_page_set_loading(false);
    return 0;
}

int32_t nb_live_end(void) {
    g_live.delegate = nil;
    g_live = nil;
    return 0;
}

int64_t nb_live_len(void) {
    return g_live ? (int64_t)[g_live.string lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : -1;
}

int64_t nb_live_get(uint8_t *buf, size_t len) {
    return g_live ? nb_give(g_live.string, buf, len) : -1;
}

int32_t nb_live_add(const uint8_t *s, size_t n) {
    if (!g_live) return -1;
    // Speaking into the middle of a sentence leaves two spaces where the last word ends.
    if (g_insert_at > 0 && g_insert_at < g_live.length
        && [g_live.string characterAtIndex:g_insert_at] == ' '
        && [g_live.string characterAtIndex:g_insert_at - 1] == ' ') {
        nb_live_change(NSMakeRange(g_insert_at, 1), [NSAttributedString new]);
    }
    NSString *added = nb_str(s, n);
    NSUInteger keep = g_insert_at;
    nb_live_change(NSMakeRange(g_live.length, 0), [[NSAttributedString alloc] initWithString:added attributes:nb_page_base_style()]);
    if (keep < g_live.length - added.length) g_insert_at = keep;
    nb_page_style_storage(g_live);
    return 0;
}

int32_t nb_word_put(uint64_t after, uint64_t before, uint64_t id, const uint8_t *s, size_t n) {
    if (!g_live) return -1;
    insert_word(after, before, [nb_str(s, n) stringByAppendingString:@" "], id, true);
    return 0;
}

int32_t nb_word_mark(uint64_t after, uint64_t id, const uint8_t *s, size_t n) {
    if (!g_live) return -1;
    insert_word(after, 0, nb_str(s, n), id, false);
    nb_page_style_storage(g_live);
    return 0;
}

int32_t nb_word_change(uint64_t id, const uint8_t *s, size_t n) {
    NSRange r = word_range(id);
    if (r.location == NSNotFound) return -1;
    NSString *lead = [g_live.string characterAtIndex:r.location] == ' ' ? @" " : @"";
    nb_live_change(r, styled_word([NSString stringWithFormat:@"%@%@ ", lead, nb_str(s, n)], id, true));
    return 0;
}

int32_t nb_word_drop(uint64_t id) {
    NSRange r = word_range(id);
    if (r.location == NSNotFound) return -1;
    // The first word spoken into a sentence carries the space before it. Leave that behind.
    bool lead = r.length > 1 && [g_live.string characterAtIndex:r.location] == ' ';
    nb_live_change(r, [[NSAttributedString alloc] initWithString:lead ? @" " : @"" attributes:nb_page_base_style()]);
    return 0;
}

int64_t nb_word_text(uint64_t id, uint8_t *buf, size_t len) {
    NSRange r = word_range(id);
    if (r.location == NSNotFound) return -1;
    return nb_give([[g_live.string substringWithRange:r] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet], buf, len);
}

int32_t nb_word_light(uint64_t from, uint64_t to) {
    NSRange a = word_range(from), z = word_range(to);
    if (!g_live || a.location == NSNotFound || z.location == NSNotFound || NSMaxRange(z) < a.location) return -1;
    nb_highlights_light_up(g_live, NSUnionRange(a, z), false);
    return 0;
}

int32_t nb_turn(uint64_t id, const uint8_t *s, size_t n) {
    NSRange r = word_range(id);
    if (!g_live || r.location == NSNotFound) return -1;
    NSUInteger at = r.location;
    NSUInteger space = at > 0 && [g_live.string characterAtIndex:at - 1] == ' ' ? 1 : 0;
    nb_live_change(NSMakeRange(at - space, space), [[NSAttributedString alloc] initWithString:nb_str(s, n) attributes:nb_page_base_style()]);
    return 0;
}

int32_t nb_word_settle(uint64_t id, uint32_t keep) {
    NSRange r = word_range(id);
    if (r.location == NSNotFound) return -1;
    [g_live removeAttribute:NBAttrSoft range:r];
    if (!keep) [g_live removeAttribute:NBAttrWord range:r];
    return 0;
}

int32_t nb_live_style(void) {
    if (!g_live) return -1;
    nb_page_style_storage(g_live);
    if (nb_page_view().textStorage == g_live) nb_page_show_marks();
    return 0;
}
