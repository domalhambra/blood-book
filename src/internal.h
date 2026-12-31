// Shared constants, paths, keys, string helpers, and internal bridge declarations.
// Public FFI functions live in the subject headers; this file is only for the Objective-C bridge.
#pragma once
#import <AppKit/AppKit.h>
#include <stddef.h>
#include <stdint.h>

// Window titles opened by the Blood side. Every window lookup in the bridge uses these two names.
static NSString *const NBWindowTitle = @"BloodBook";
static NSString *const NBBoxWindowTitle = @"BloodBook box";

// Paths, Keychain service, and preference keys. They still say "Notebook" or "voice-notebook"
// on purpose: renaming them would lose the user's downloaded models, notes, Keychain token,
// and macOS permissions.
static NSString *const NBNotesSubpath = @"Documents/Notebook";
static NSString *const NBModelsSubpath = @"Library/Application Support/Notebook/models";
static NSString *const NBWhisperModelFile = @"ggml-base.en.bin";
static NSString *const NBSpeakersModelFile = @"Sortformer_v2.1.mlmodelc";
static NSString *const NBNotionKeychainService = @"notebook-notion-token";
static NSPasteboardType const NBPasteboardRawType = @"local.voice-notebook.text";

static NSString *const NBPrefWords = @"words";
static NSString *const NBPrefSources = @"sources";
static NSString *const NBPrefKind = @"kind";
static NSString *const NBPrefInspiration = @"inspiration";
static NSString *const NBPrefCapsuleOut = @"capsuleOut";
static NSString *const NBPrefCapsuleWordsPinned = @"capsuleWordsPinned";
static NSString *const NBPrefCapsuleHasPos = @"capsuleHasPos";
static NSString *const NBPrefCapsuleX = @"capsuleX";
static NSString *const NBPrefCapsuleY = @"capsuleY";
static NSString *const NBPrefDictateKey = @"dictateKey";
static NSString *const NBPrefDictateTidy = @"dictateTidy";
static NSString *const NBPrefDictateCopy = @"dictateCopy";

// Environment variables used by self-tests and overrides.
static NSString *const NBEnvTestDir = @"BLOODBOOK_DIR";
static NSString *const NBEnvTestWav = @"BLOODBOOK_TEST_WAV";
static NSString *const NBEnvTestMic = @"BLOODBOOK_TEST_MIC";
static NSString *const NBEnvTestPid = @"BLOODBOOK_TEST_PID";
static NSString *const NBEnvTestTarget = @"BLOODBOOK_TEST_TARGET";
static NSString *const NBEnvTestWords = @"BLOODBOOK_WORDS";
static NSString *const NBEnvNotionURL = @"BLOODBOOK_NOTION_URL";
static NSString *const NBEnvNoFix = @"BLOODBOOK_NO_FIX";

// Shared text attributes and regex patterns used across page, margin, highlights, and live.
static NSString *const NBAttrWord = @"bloodbook.word";
static NSString *const NBAttrSoft = @"bloodbook.soft";
// 1 hides glyphs; 2 collapses a newline in the hidden first audio link to zero height.
static NSString *const NBAttrHide = @"bloodbook.hide";

static NSString *const NBPatternHighlight = @"==(?=[^=\\s])([^\\n]+?)(?<=[^=\\s])==(?!=)";
static NSString *const NBPatternLabel = @"^(\\[(?:\\d+:)?\\d+:\\d\\d\\]) (\\*\\*)([^*:\\n]+)(:\\*\\*)( ?)";
static NSString *const NBPatternTimeOnly = @"^(\\[(?:(\\d+):)?(\\d+):(\\d\\d)\\])( ?)";
static NSString *const NBPatternAudio = @"^\\[Audio[^\\]\\n]*\\]\\([^)\\n]+\\)";

// Shared layout geometry constants for the page column and heading.
static const CGFloat NBPageColLeft = 136.0;
static const CGFloat NBPageColRight = 28.0;
static const CGFloat NBMarginGap = 16.0;
static const CGFloat NBMarginLeft = 20.0;
static const CGFloat NBHeadTop = 20.0;
static const CGFloat NBHeadHeight = 52.0;
static const CGFloat NBHeadGap = 16.0;

// Decodes a UTF-8 byte slice into an NSString, returning an empty string on invalid bytes.
static inline NSString *nb_str(const uint8_t *s, size_t n) {
    return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @"";
}

// Copies an NSString as UTF-8 into a caller-supplied buffer, or returns -2 if it does not fit.
static inline int64_t nb_give(NSString *s, uint8_t *buf, size_t len) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (d.length > len) return -2;
    if (d.length) memcpy(buf, d.bytes, d.length);
    return (int64_t)d.length;
}

// Reads an environment variable for this process, or nil if unset.
static inline NSString *nb_env(NSString *name) {
    return NSProcessInfo.processInfo.environment[name];
}

// Returns true when running under a self-test directory.
static inline bool nb_is_testing(void) {
    return nb_env(NBEnvTestDir) != nil;
}

// Returns the full path to a model file inside the models directory.
static inline NSString *nb_model_path(NSString *filename) {
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:NBModelsSubpath];
    return [dir stringByAppendingPathComponent:filename];
}

// Runs a regex match callback across every line of text.
static inline void nb_each_match(NSString *pattern, NSString *text, void (^use)(NSTextCheckingResult *)) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                        options:NSRegularExpressionAnchorsMatchLines
                                                                          error:nil];
    [re enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length)
                      usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
        (void)f;
        (void)stop;
        use(m);
    }];
}

// ---- Shared UI classes owned by margin.m

// A quiet borderless button with a 0.08 s hover tint.
@interface NBHoverButton : NSButton
@property (nonatomic) CGFloat radius;
@property (nonatomic) BOOL hovered;
@property (nonatomic) NSTrackingArea *track;
- (void)refreshTint:(BOOL)animate;
@end

// One speaker-and-time entry drawn in the left margin of the page.
@interface NBMarginItem : NSObject
@property NSRange prefixRange;
@property NSRange nameRange;
@property NSRange timeRange;
@property NSString *name;
@property NSString *timeText;
@property NSString *seconds;
@property NSRect nameRect;
@property NSRect timeRect;
@end

// ---- Internal cross-file functions (state stays static in its owning file)

// Owned by window.m: window lookup and theme colors.
NSWindow *nb_main_window(void);
NSWindow *nb_box_window(void);
bool nb_is_dark(void);
NSColor *nb_ink_color(void);
NSColor *nb_mute_color(void);
NSColor *nb_hover_color(void);
NSColor *nb_mark_color(void);
NSColor *nb_swatch_color(void);
double nb_hover_speed(void);

// Owned by page.m: text view, styling, and text helpers.
void nb_page_attach(NSWindow *win);
NSTextView *nb_page_view(void);
NSScrollView *nb_scroll_view(void);
id<NSTextViewDelegate, NSTextStorageDelegate, NSLayoutManagerDelegate> nb_page_delegate(void);
NSDictionary *nb_page_base_style(void);
void nb_page_style_storage(NSTextStorage *ts);
void nb_page_style(void);
void nb_page_show_marks(void);
void nb_page_swap(NSRange range, NSString *replacement);
NSString *nb_page_plain(NSString *text, NSRange range);
NSString *nb_page_clean(NSString *text, NSRange sel);
NSUInteger nb_page_prefix_len_at(NSString *text, NSUInteger paraLoc);
NSUInteger nb_page_first_visible_pos(NSString *text);
NSRange nb_page_first_audio_range(void);
CGFloat nb_page_top_inset(void);
CGFloat nb_page_bottom_inset(void);
void nb_page_layout_insets(void);
bool nb_page_is_mouse_down(void);
void nb_page_set_loading(bool loading);
void nb_page_refresh_theme(bool dark);

// Owned by margin.m: heading, margin overlay, hover pill, and speaker naming popover.
void nb_margin_attach(NSTextView *page);
void nb_margin_set_items(NSArray<NBMarginItem *> *items);
void nb_margin_update_rects(void);
void nb_margin_place(bool force);
void nb_margin_layout_head(CGFloat width);
void nb_margin_refresh_theme(void);
void nb_margin_update_head_lights(void);
NSString *nb_margin_title(void);
NSView *nb_margin_head_lights_button(void);
bool nb_margin_handle_mouse_moved(NSTextView *page, NSPoint point);
void nb_margin_clear_hover(void);
bool nb_margin_handle_mouse_down(NSTextView *page, NSPoint point);
void nb_margin_ask_name(NSUInteger at);
void nb_margin_rename_all(NSString *oldName, NSString *newName);
void nb_margin_rename_one(NSUInteger at, NSString *newName);
NSPopover *nb_margin_naming_popover(void);
NSTextField *nb_margin_naming_field(void);

// Owned by highlights.m: selection tracking, highlight marks, and popover.
void nb_highlights_post_sel_if_changed(void);
void nb_highlights_light_up(NSTextStorage *ts, NSRange sel, bool byHand);
int32_t nb_highlights_last_sel(void);
void nb_highlights_close_popover(void);

// Owned by live.m: live voice transcript storage.
NSTextStorage *nb_live_storage(void);
void nb_live_change(NSRange range, NSAttributedString *replacement);
void nb_live_did_edit(NSTextStorage *ts, NSTextStorageEditActions actions, NSRange range, NSInteger delta);

// Owned by floating.m: mouse drag interception for the capsule and floating box.
void nb_watch_drags(void);

// Owned by desk.m: self-test menu inspection and triggering.
void nb_probe_menu(const char *title);
