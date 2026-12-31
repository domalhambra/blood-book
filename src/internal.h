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
