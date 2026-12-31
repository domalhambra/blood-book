// Dictating into any app: the held key, a recorder of its own, and typing at the cursor.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#include <math.h>
#include <signal.h>
#include "bridge.h"
#include "dictate.h"
#import "source.h"

static NSString *env(NSString *k) { return NSProcessInfo.processInfo.environment[k]; }
// With BLOODBOOK_DIR set this is a self-test. It never takes a key, and never types into an app unless given one by
// its process number in BLOODBOOK_TEST_PID.
static bool testing(void) { return env(@"BLOODBOOK_DIR") && !env(@"BLOODBOOK_TEST_PID"); }

// ---- The key

enum { HOLD = 1, ESC = 2 };
static EventHotKeyRef g_key, g_esc[2];
static UInt32 g_mods;

static OSStatus pressed(EventHandlerCallRef next, EventRef e, void *_) {
    (void)next; (void)_;
    EventHotKeyID id;
    GetEventParameter(e, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof id, NULL, &id);
    bool down = GetEventKind(e) == kEventHotKeyPressed;
    if (id.id == HOLD) nb_post(down ? @"key down" : @"key up");
    else if (down) nb_post(@"key esc");
    return noErr;
}
int32_t nb_key(uint32_t which) {
    static bool ready;
    if (!ready) {
        ready = true;
        EventTypeSpec t[] = { { kEventClassKeyboard, kEventHotKeyPressed }, { kEventClassKeyboard, kEventHotKeyReleased } };
        InstallEventHandler(GetEventDispatcherTarget(), pressed, 2, t, NULL, NULL);
    }
    if (g_key) { UnregisterEventHotKey(g_key); g_key = NULL; }
    if (!which || env(@"BLOODBOOK_DIR")) return 0;
    g_mods = which == 2 ? controlKey | optionKey : optionKey;
    return RegisterEventHotKey(kVK_Space, g_mods, (EventHotKeyID){ 'nbdk', HOLD }, GetEventDispatcherTarget(), 0, &g_key) ? -1 : 0;
}
// Esc is taken from other apps only while a dictation is on, with and without the held keys.
static void esc(bool on) {
    for (int i = 0; i < 2; i++) {
        if (g_esc[i]) { UnregisterEventHotKey(g_esc[i]); g_esc[i] = NULL; }
        if (on) RegisterEventHotKey(kVK_Escape, i ? g_mods : 0, (EventHotKeyID){ 'nbdk', ESC }, GetEventDispatcherTarget(), 0, &g_esc[i]);
    }
}
int32_t nb_key_shared(void) { return [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.pais.handy"].count > 0; }

// ---- The recorder

static dispatch_queue_t g_q, g_fix_q;
static Source *g_mic;
static AVAudioEngine *g_input;
static NSTask *g_quick, *g_exact;
static NSFileHandle *g_to_quick, *g_to_exact;
static NSMutableData *g_pcm;      // all of this dictation; used on g_q
static NSString *g_terms;
static int g_run, g_exact_run;    // so that late lines from an old run are dropped
static _Atomic bool g_on;
static _Atomic int32_t g_level;
static id<NSObject> g_awake;

static void drain(bool all) { // on g_q
    while (g_mic.waiting.length >= BLOCK * 2 || (all && g_mic.waiting.length)) {
        NSUInteger n = MIN(g_mic.waiting.length, (NSUInteger)BLOCK * 2);
        NSData *d = [g_mic.waiting subdataWithRange:NSMakeRange(0, n)];
        [g_mic.waiting replaceBytesInRange:NSMakeRange(0, n) withBytes:NULL length:0];
        const int16_t *s = d.bytes;
        double sum = 0;
        for (NSUInteger i = 0; i < n / 2; i++) sum += (double)s[i] * (double)s[i];
        double rms = sqrt(sum / (double)MAX(1u, n / 2)) / 32768.0, db = rms > 1e-6 ? 20.0 * log10(rms) : -120.0;
        g_level = (int32_t)MAX(0, MIN(100, (int)llround((db + 55.0) * 2.0)));
        [g_pcm appendData:d];
        [g_to_quick writeData:d error:nil];
    }
}

// The accurate model needs a few seconds to load, so it loads while you talk, and stays for ten minutes.
static void rest_later(void) {
    int mine = ++g_exact_run;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (mine != g_exact_run || !g_exact) return;
        NSFileHandle *to = g_to_exact;
        g_exact = nil; g_to_exact = nil;
        dispatch_async(g_fix_q, ^{ [to closeAndReturnError:nil]; });
    });
}
static void tell(NSString *head, NSData *body) {
    NSFileHandle *to = g_to_exact;
    dispatch_async(g_fix_q, ^{
        if ([to writeData:[head dataUsingEncoding:NSUTF8StringEncoding] error:nil]) [to writeData:body error:nil];
    });
}
static void tell_terms(void) {
    NSData *d = [g_terms ?: @"" dataUsingEncoding:NSUTF8StringEncoding];
    if (g_exact) tell([NSString stringWithFormat:@"W %lu\n", (unsigned long)d.length], d);
}
static void start_exact(void) {
    if (g_exact) return;
    NSString *py = [NSBundle.mainBundle objectForInfoDictionaryKey:@"BloodBookPython"], *script = [NSBundle.mainBundle pathForResource:@"corrector" ofType:@"py"];
    if (!py.length || !script || env(@"BLOODBOOK_NO_FIX")) return;
    if (!g_fix_q) g_fix_q = dispatch_queue_create("bloodbook.dictate.fix", DISPATCH_QUEUE_SERIAL);
    NSFileHandle *to = nil;
    __block NSTask *me = nil;
    // Each reading is marked with the run it belongs to: `C <run * 10^9 + from ms> text`.
    me = nb_run(py, @[ script ], &to, ^(NSString *s) {
        NSScanner *in = [NSScanner scannerWithString:s];
        unsigned long long at = 0;
        if (![in scanString:@"C" intoString:nil] || ![in scanUnsignedLongLong:&at] || (int)(at / 1000000000ull) != g_run) return;
        nb_post([NSString stringWithFormat:@"dC %llu %@", at % 1000000000ull, [[s substringFromIndex:in.scanLocation] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]]);
    }, ^{ if (g_exact == me) { g_exact = nil; g_to_exact = nil; nb_post(@"dN"); } });
    g_exact = me;
    g_to_exact = to;
    tell_terms();
}

static void start_mic(int mine) {
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!g_on || mine != g_run) return;
            if (!ok) { nb_post(@"dE Allow the microphone in System Settings, under Privacy & Security."); return; }
            g_input = [AVAudioEngine new];
            AVAudioInputNode *node = g_input.inputNode;
            Source *to = g_mic;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [node installTapOnBus:0 bufferSize:1600 format:[node outputFormatForBus:0] block:^(AVAudioPCMBuffer *b, AVAudioTime *t) {
                (void)t;
                dispatch_sync(g_q, ^{ [to take:b]; if (to == g_mic) drain(false); });
            }];
#pragma clang diagnostic pop
            if (![g_input startAndReturnError:nil]) nb_post(@"dE The microphone did not start.");
        });
    }];
}
// The self-test plays a sound file instead.
static void start_test(NSString *wav, int mine) {
    AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:wav] error:nil];
    Source *to = g_mic;
    [NSThread detachNewThreadWithBlock:^{
        while (g_on && mine == g_run && f) {
            AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:(AVAudioFrameCount)(f.processingFormat.sampleRate / 10)];
            if (![f readIntoBuffer:b error:nil] || !b.frameLength) return;
            dispatch_sync(g_q, ^{ [to take:b]; if (to == g_mic) drain(false); });
            usleep(99000);
        }
    }];
}

int32_t nb_dict_start(void) {
    if (g_on) return -1;
    signal(SIGPIPE, SIG_IGN);
    if (!g_q) g_q = dispatch_queue_create("bloodbook.dictate", DISPATCH_QUEUE_SERIAL);
    NSString *exe = [NSBundle.mainBundle pathForResource:@"whisper_blood" ofType:nil];
    NSString *model = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Notebook/models/ggml-base.en.bin"];
    if (!exe || ![NSFileManager.defaultManager fileExistsAtPath:model]) return -2;
    int mine = ++g_run;
    NSFileHandle *to = nil;
    g_quick = nb_run(exe, @[ @"listen", model ], &to, ^(NSString *s) { if (mine == g_run) nb_post([@"d" stringByAppendingString:s]); }, ^{ if (mine == g_run) nb_post(@"dX"); });
    if (!g_quick) return -2;
    // Without this, macOS slows the app down while another one is in front.
    if (!g_awake) g_awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical reason:@"Dictating"];
    dispatch_sync(g_q, ^{ g_to_quick = to; g_mic = [Source new]; g_pcm = [NSMutableData new]; });
    g_level = 0;
    g_on = true;
    g_exact_run++;
    start_exact();
    esc(true);
    NSString *test = env(@"BLOODBOOK_TEST_WAV");
    if (test) start_test(test, mine); else start_mic(mine);
    return 0;
}
static void halt(void) {
    if (g_input) { [g_input.inputNode removeTapOnBus:0]; [g_input stop]; g_input = nil; }
    dispatch_sync(g_q, ^{
        drain(true);
        [g_to_quick closeAndReturnError:nil];
        g_to_quick = nil;
        g_mic = nil;
    });
    g_on = false;
    g_level = 0;
    g_quick = nil;
    esc(false);
    if (g_exact) rest_later();
    if (g_awake) { id<NSObject> a = g_awake; g_awake = nil; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [NSProcessInfo.processInfo endActivity:a]; }); }
}
int32_t nb_dict_stop(void) { if (!g_on) return -1; halt(); return 0; }
int32_t nb_dict_cancel(void) { g_run++; if (g_on) halt(); return 0; }
int32_t nb_dict_ms(void) { __block int32_t ms = 0; if (g_q) dispatch_sync(g_q, ^{ ms = (int32_t)(g_pcm.length / 32); }); return ms; }
int32_t nb_dict_level(void) { return g_level; }
int32_t nb_dict_words(const uint8_t *terms, size_t n) {
    NSString *t = [[NSString alloc] initWithBytes:terms length:n encoding:NSUTF8StringEncoding] ?: @"";
    if (![t isEqual:g_terms]) { g_terms = t; tell_terms(); }
    return 0;
}
int32_t nb_dict_fix(uint64_t from_ms, uint64_t to_ms) {
    if (!g_exact) return -1;
    __block NSData *part = nil;
    dispatch_sync(g_q, ^{
        NSUInteger a = (NSUInteger)from_ms * 32, b = MIN((NSUInteger)to_ms * 32, g_pcm.length);
        if (b > a) part = [g_pcm subdataWithRange:NSMakeRange(a, b - a)];
    });
    if (!part) return -1;
    tell([NSString stringWithFormat:@"A %llu %lu\n", (unsigned long long)g_run * 1000000000ull + from_ms, (unsigned long)part.length], part);
    return 0;
}

// ---- Typing at the cursor

static pid_t g_typed_in;            // the app the last words went to
static uint32_t g_keys, g_clicks;   // how many keys and clicks there had been by then
static CGKeyCode g_v = kVK_ANSI_V;

static uint32_t count(CGEventType t) { return CGEventSourceCounterForEventType(kCGEventSourceStateHIDSystemState, t); }
static pid_t front(void) { NSString *t = env(@"BLOODBOOK_TEST_PID"); return t ? t.intValue : NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier; }
static bool own_page(void) {
    NSResponder *r = NSApp.keyWindow.firstResponder;
    return front() == getpid() && [r isKindOfClass:NSTextView.class] && ((NSTextView *)r).editable;
}
static id ax(AXUIElementRef e, CFStringRef k) {
    CFTypeRef v = NULL;
    return e && !AXUIElementCopyAttributeValue(e, k, &v) && v ? CFBridgingRelease(v) : nil;
}
static id focused(void) {
    AXUIElementRef app = AXUIElementCreateApplication(front());
    AXUIElementSetMessagingTimeout(app, 0.25f);
    id e = ax(app, kAXFocusedUIElementAttribute);
    CFRelease(app);
    if (e) AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)e, 0.25f);
    return e;
}
int32_t nb_target(uint8_t *name, size_t cap) {
    if (testing()) { // BLOODBOOK_TEST_TARGET is the answer to give and an app's name, as in `1 Mail`
        NSString *t = env(@"BLOODBOOK_TEST_TARGET") ?: @"1 Mail";
        NSRange gap = [t rangeOfString:@" "];
        strlcpy((char *)name, [t substringFromIndex:gap.location + 1].UTF8String, cap);
        return t.intValue;
    }
    NSRunningApplication *a = [NSRunningApplication runningApplicationWithProcessIdentifier:front()];
    if (cap) { strlcpy((char *)name, a.localizedName.UTF8String ?: "", cap); while (strlen((char *)name) && ![[NSString alloc] initWithUTF8String:(char *)name]) name[strlen((char *)name) - 1] = 0; }
    if (own_page()) return 2;
    if (!AXIsProcessTrusted()) return -2;
    if (!a || IsSecureEventInputEnabled()) return -1;
    if (a.processIdentifier == getpid()) return -1;
    AXUIElementRef e = (__bridge AXUIElementRef)focused();
    if (!e) return [a.bundleIdentifier isEqual:@"com.apple.finder"] ? -1 : 0;
    NSString *role = ax(e, kAXRoleAttribute);
    if ([@[ @"AXTextField", @"AXTextArea", @"AXComboBox", @"AXSearchField" ] containsObject:role ?: @""]) return 1;
    Boolean can = false;
    if (!AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute, &can) && can) return 1;
    if (ax(e, CFSTR("AXEditableAncestor"))) return 1;
    return [@[ @"AXButton", @"AXList", @"AXOutline", @"AXImage", @"AXScrollArea", @"AXScrollBar", @"AXMenuItem", @"AXMenuBarItem", @"AXCheckBox", @"AXRadioButton", @"AXSlider", @"AXToolbar", @"AXBrowser", @"AXRow", @"AXPopUpButton" ] containsObject:role ?: @""] ? -1 : 0;
}
// The character before the cursor says whether a space is needed. Many apps won't tell, so there it is
// needed only straight after another dictation: same app, and no key or click since.
int32_t nb_target_joins(void) {
    if (testing()) return 0;
    NSString *text = nil;
    NSRange r = { NSNotFound, 0 };
    if (own_page()) { NSTextView *v = (NSTextView *)NSApp.keyWindow.firstResponder; text = v.string; r = v.selectedRange; }
    else {
        AXUIElementRef e = (__bridge AXUIElementRef)focused();
        id sel = ax(e, kAXSelectedTextRangeAttribute), v = ax(e, kAXValueAttribute);
        CFRange c;
        if (sel && AXValueGetValue((__bridge AXValueRef)sel, kAXValueTypeCFRange, &c) && c.location >= 0 && [v isKindOfClass:NSString.class]) { text = v; r = NSMakeRange((NSUInteger)c.location, (NSUInteger)c.length); }
    }
    if (text && r.location != NSNotFound && r.location <= text.length && text.length) {
        if (!r.location) return 0;
        unichar c = [text characterAtIndex:r.location - 1];
        return ![NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c] && ![@"([{“‘\"'/@#-—" containsString:[NSString stringWithCharacters:&c length:1]];
    }
    return front() == g_typed_in && count(kCGEventKeyDown) <= g_keys + 1 && count(kCGEventLeftMouseDown) == g_clicks;
}

static void chord(CGKeyCode k) {
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStatePrivate);
    NSString *test = env(@"BLOODBOOK_TEST_PID");
    for (int down = 1; down >= 0; down--) {
        CGEventRef e = CGEventCreateKeyboardEvent(src, k, down);
        CGEventSetFlags(e, kCGEventFlagMaskCommand);
        if (test) CGEventPostToPid(test.intValue, e); else CGEventPost(kCGSessionEventTap, e);
        CFRelease(e);
    }
    CFRelease(src);
}
// Command-V only means paste once the keys that were held are up.
static void when_keys_are_up(int tries, void (^then)(void)) {
    CGEventFlags held = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState) & (kCGEventFlagMaskAlternate | kCGEventFlagMaskControl | kCGEventFlagMaskShift | kCGEventFlagMaskCommand);
    if (!held || !tries) { then(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ when_keys_are_up(tries - 1, then); });
}
static NSArray<NSPasteboardItem *> *copy_of(NSPasteboard *p) {
    NSMutableArray *all = [NSMutableArray new];
    for (NSPasteboardItem *i in p.pasteboardItems) {
        NSPasteboardItem *c = [NSPasteboardItem new];
        for (NSPasteboardType t in i.types) { NSData *d = [i dataForType:t]; if (d) [c setData:d forType:t]; }
        [all addObject:c];
    }
    return all;
}
int32_t nb_type(const uint8_t *text, size_t n) {
    NSString *t = [[NSString alloc] initWithBytes:text length:n encoding:NSUTF8StringEncoding];
    if (!t.length) return -1;
    if (testing()) { fprintf(stderr, "TYPED %s\n", t.UTF8String); g_typed_in = getpid() + 1; nb_post(@"dT 1"); return 0; }
    if (own_page()) {
        NSTextView *v = (NSTextView *)NSApp.keyWindow.firstResponder;
        g_typed_in = getpid();
        [v insertText:t replacementRange:v.selectedRange];
        nb_post(@"dT 1");
        return 0;
    }
    pid_t to = front();
    when_keys_are_up(75, ^{
        if (front() != to || !AXIsProcessTrusted()) { nb_post(@"dT 0"); return; }
        NSPasteboard *p = env(@"BLOODBOOK_TEST_PID") ? [NSPasteboard pasteboardWithName:@"bloodbook.test"] : NSPasteboard.generalPasteboard;
        NSArray *was = copy_of(p);
        [p clearContents];
        NSPasteboardItem *i = [NSPasteboardItem new];
        [i setString:t forType:NSPasteboardTypeString];
        // Clipboard managers skip what carries these marks.
        [i setString:@"" forType:@"org.nspasteboard.TransientType"];
        [i setString:@"" forType:@"org.nspasteboard.AutoGeneratedType"];
        [p writeObjects:@[ i ]];
        NSInteger mine = p.changeCount;
        chord(g_v);
        g_typed_in = to; g_keys = count(kCGEventKeyDown); g_clicks = count(kCGEventLeftMouseDown);
        nb_post(@"dT 1");
        // Slow apps read the clipboard late.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (p.changeCount != mine) return;
            [p clearContents];
            if (was.count) [p writeObjects:was];
        });
    });
    return 0;
}
int32_t nb_untype(void) {
    if (testing()) { fprintf(stderr, "UNTYPED\n"); return 0; }
    if (!g_typed_in || front() != g_typed_in) return -1;
    if (g_typed_in == getpid()) { NSResponder *r = NSApp.keyWindow.firstResponder; if (![r isKindOfClass:NSTextView.class]) return -1; [((NSTextView *)r).undoManager undo]; }
    else chord(kVK_ANSI_Z);
    g_typed_in = 0;
    return 0;
}
int32_t nb_allow_typing(void) { if (testing()) return 0; return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge id)kAXTrustedCheckOptionPrompt: @YES }); }

static NSString *const PREF[] = { @"dictateKey", @"dictateTidy", @"dictateCopy" };
int32_t nb_dict_pref(uint32_t what) {
    if (what > 2 || env(@"BLOODBOOK_DIR")) return 1;
    id v = [NSUserDefaults.standardUserDefaults objectForKey:PREF[what]];
    return v ? [v intValue] : 1;
}
int32_t nb_dict_pref_set(uint32_t what, uint32_t to) {
    if (what > 2 || env(@"BLOODBOOK_DIR")) return 0;
    [NSUserDefaults.standardUserDefaults setInteger:(NSInteger)to forKey:PREF[what]];
    return 0;
}
