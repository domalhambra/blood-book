// Global dictation hotkey, independent dictation session, cursor inspection, and pasting at the cursor.
// Leaves shared audio capture to recorder.m and speech subprocess control to speech.m.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#include <signal.h>
#import "dictate.h"
#import "events.h"
#import "internal.h"
#import "recorder.h"
#import "speech.h"

enum { NBHotKeyHold = 1, NBHotKeyEsc = 2 };

static const uint64_t NBDictateRunMultiplier = 1000000000ull;
static const int64_t NBDictateCorrectorIdleSeconds = 600; // keep accurate model warm for 10 minutes
static const int64_t NBDictateAwakeTailSeconds = 8;
static const AVAudioFrameCount NBDictateMicBufferFrames = 1600;
static const float NBAxTimeoutSeconds = 0.25f;
static const int NBWaitKeysUpMaxTries = 75;
static const int64_t NBWaitKeysUpStepMs = 20;
static const int64_t NBClipboardRestoreDelayMs = 600;

// In self-tests without an explicit target PID, never register hotkeys or paste into real apps.
static bool is_simulated_test(void) {
    return nb_is_testing() && !nb_env(NBEnvTestPid);
}

// ---- Global hotkey

static EventHotKeyRef g_hold_key, g_esc_keys[2];
static UInt32 g_hold_mods;

static OSStatus on_hotkey(EventHandlerCallRef next, EventRef event, void *ctx) {
    (void)next; (void)ctx;
    EventHotKeyID keyId;
    GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof keyId, NULL, &keyId);
    bool down = GetEventKind(event) == kEventHotKeyPressed;
    if (keyId.id == NBHotKeyHold) nb_post(down ? @"key down" : @"key up");
    else if (down) nb_post(@"key esc");
    return noErr;
}

int32_t nb_key(uint32_t which) {
    static bool installed;
    if (!installed) {
        installed = true;
        EventTypeSpec specs[] = {
            { kEventClassKeyboard, kEventHotKeyPressed },
            { kEventClassKeyboard, kEventHotKeyReleased },
        };
        InstallEventHandler(GetEventDispatcherTarget(), on_hotkey, 2, specs, NULL, NULL);
    }
    if (g_hold_key) { UnregisterEventHotKey(g_hold_key); g_hold_key = NULL; }
    if (!which || nb_is_testing()) return 0;
    g_hold_mods = which == 2 ? (controlKey | optionKey) : optionKey;
    return RegisterEventHotKey(kVK_Space, g_hold_mods, (EventHotKeyID){ 'nbdk', NBHotKeyHold },
                               GetEventDispatcherTarget(), 0, &g_hold_key) ? -1 : 0;
}

// Claims Esc from other apps only while dictation is active, with and without the held modifiers.
static void set_esc_hotkey(bool on) {
    for (int i = 0; i < 2; i++) {
        if (g_esc_keys[i]) { UnregisterEventHotKey(g_esc_keys[i]); g_esc_keys[i] = NULL; }
        if (on) {
            RegisterEventHotKey(kVK_Escape, i ? g_hold_mods : 0, (EventHotKeyID){ 'nbdk', NBHotKeyEsc },
                                GetEventDispatcherTarget(), 0, &g_esc_keys[i]);
        }
    }
}

int32_t nb_key_shared(void) {
    return [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.pais.handy"].count > 0;
}

// ---- Independent dictation session

static dispatch_queue_t g_q;
static NBSource *g_mic;
static NBMicTap *g_mic_tap;
static NSTask *g_quick;
static NSFileHandle *g_to_quick;
static NBCorrector *g_exact;
static NSMutableData *g_pcm; // full dictation audio; touched on g_q
static NSString *g_terms;
static int g_run;
static _Atomic bool g_on;
static _Atomic int32_t g_level;
static id<NSObject> g_awake;

static void drain_dictate(bool flushAll) { // called on g_q
    while (g_mic.waiting.length >= NB_AUDIO_BLOCK * 2 || (flushAll && g_mic.waiting.length)) {
        NSUInteger n = MIN(g_mic.waiting.length, (NSUInteger)NB_AUDIO_BLOCK * 2);
        NSData *chunk = [g_mic.waiting subdataWithRange:NSMakeRange(0, n)];
        [g_mic.waiting replaceBytesInRange:NSMakeRange(0, n) withBytes:NULL length:0];
        g_level = nb_audio_level((const int16_t *)chunk.bytes, n / 2);
        [g_pcm appendData:chunk];
        [g_to_quick writeData:chunk error:nil];
    }
}

static void send_dictate_terms(void) {
    if (!g_exact.running) return;
    [g_exact sendWords:[g_terms ?: @"" dataUsingEncoding:NSUTF8StringEncoding]];
}

static void ensure_exact_corrector(void) {
    if (!g_exact) {
        // Each correction carries the run it belongs to: `C <run * 10^9 + from_ms> text`.
        g_exact = [[NBCorrector alloc] initWithQueueLabel:"bloodbook.dictate.fix" onLine:^(NSString *s) {
            NSScanner *scanner = [NSScanner scannerWithString:s];
            unsigned long long tag = 0;
            if (![scanner scanString:@"C" intoString:nil] || ![scanner scanUnsignedLongLong:&tag]) return;
            if ((int)(tag / NBDictateRunMultiplier) != g_run) return;
            NSString *rest = [[s substringFromIndex:scanner.scanLocation] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            nb_post([NSString stringWithFormat:@"dC %llu %@", tag % NBDictateRunMultiplier, rest]);
        } onEnd:^{
            nb_post(@"dN");
        }];
    }
    [g_exact cancelIdleStop];
    if (!g_exact.running && [g_exact start]) send_dictate_terms();
}

int32_t nb_dict_start(void) {
    if (g_on) return -1;
    signal(SIGPIPE, SIG_IGN);
    if (!g_q) g_q = dispatch_queue_create("bloodbook.dictate", DISPATCH_QUEUE_SERIAL);
    int mine = ++g_run;
    NSFileHandle *to = nil;
    g_quick = nb_start_whisper(&to, ^(NSString *s) {
        if (mine == g_run) nb_post([@"d" stringByAppendingString:s]);
    }, ^{
        if (mine == g_run) nb_post(@"dX");
    });
    if (!g_quick) return -2;
    // Without this, macOS throttles BloodBook while another application is in front.
    if (!g_awake) {
        g_awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                                                               reason:@"Dictating"];
    }
    NBSource *source = [NBSource new];
    dispatch_sync(g_q, ^{
        g_to_quick = to;
        g_mic = source;
        g_pcm = [NSMutableData new];
    });
    g_level = 0;
    g_on = true;
    ensure_exact_corrector();
    set_esc_hotkey(true);

    NSString *testWav = nb_env(NBEnvTestWav);
    if (testWav) {
        nb_feed_test_wav(testWav, g_q, source, ^BOOL { return g_on && mine == g_run; }, ^{
            if (source == g_mic) drain_dictate(false);
        });
    } else {
        g_mic_tap = [NBMicTap new];
        [g_mic_tap startWithQueue:g_q source:source bufferSize:NBDictateMicBufferFrames onChunk:^{
            if (source == g_mic) drain_dictate(false);
        } onError:^(NSString *msg) {
            nb_post([@"dE " stringByAppendingString:msg]);
        }];
    }
    return 0;
}

static void halt_dictate(void) {
    [g_mic_tap stop];
    g_mic_tap = nil;
    dispatch_sync(g_q, ^{
        drain_dictate(true);
        [g_to_quick closeAndReturnError:nil];
        g_to_quick = nil;
        g_mic = nil;
    });
    g_on = false;
    g_level = 0;
    g_quick = nil;
    set_esc_hotkey(false);
    if (g_exact.running) [g_exact stopAfterIdleSeconds:NBDictateCorrectorIdleSeconds];
    if (g_awake) {
        id<NSObject> token = g_awake;
        g_awake = nil;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NBDictateAwakeTailSeconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [NSProcessInfo.processInfo endActivity:token];
        });
    }
}

int32_t nb_dict_stop(void) { if (!g_on) return -1; halt_dictate(); return 0; }
int32_t nb_dict_cancel(void) { g_run++; if (g_on) halt_dictate(); return 0; }
int32_t nb_dict_ms(void) { __block int32_t ms = 0; if (g_q) dispatch_sync(g_q, ^{ ms = (int32_t)(g_pcm.length / NB_PCM_BYTES_PER_MS); }); return ms; }
int32_t nb_dict_level(void) { return g_level; }

int32_t nb_dict_words(const uint8_t *terms, size_t n) {
    NSString *t = nb_str(terms, n);
    if (![t isEqual:g_terms]) { g_terms = t; send_dictate_terms(); }
    return 0;
}

int32_t nb_dict_fix(uint64_t from_ms, uint64_t to_ms) {
    if (!g_exact.running) return -1;
    __block NSData *part = nil;
    dispatch_sync(g_q, ^{
        NSUInteger a = (NSUInteger)from_ms * NB_PCM_BYTES_PER_MS;
        NSUInteger b = MIN((NSUInteger)to_ms * NB_PCM_BYTES_PER_MS, g_pcm.length);
        if (b > a) part = [g_pcm subdataWithRange:NSMakeRange(a, b - a)];
    });
    if (!part) return -1;
    [g_exact sendAudio:part tag:(uint64_t)g_run * NBDictateRunMultiplier + from_ms];
    return 0;
}

// ---- Cursor inspection and typing

static pid_t g_typed_pid;
static uint32_t g_keys_before, g_clicks_before;

static uint32_t hid_event_count(CGEventType type) {
    return CGEventSourceCounterForEventType(kCGEventSourceStateHIDSystemState, type);
}

static pid_t front_pid(void) {
    NSString *testPid = nb_env(NBEnvTestPid);
    return testPid ? testPid.intValue : NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
}

static bool is_own_page(void) {
    NSResponder *r = NSApp.keyWindow.firstResponder;
    return front_pid() == getpid() && [r isKindOfClass:NSTextView.class] && ((NSTextView *)r).editable;
}

static id ax_attr(AXUIElementRef el, CFStringRef key) {
    CFTypeRef val = NULL;
    return el && !AXUIElementCopyAttributeValue(el, key, &val) && val ? CFBridgingRelease(val) : nil;
}

static id focused_element(void) {
    AXUIElementRef app = AXUIElementCreateApplication(front_pid());
    AXUIElementSetMessagingTimeout(app, NBAxTimeoutSeconds);
    id el = ax_attr(app, kAXFocusedUIElementAttribute);
    CFRelease(app);
    if (el) AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)el, NBAxTimeoutSeconds);
    return el;
}

int32_t nb_target(uint8_t *name, size_t cap) {
    if (is_simulated_test()) {
        NSString *t = nb_env(NBEnvTestTarget) ?: @"1 Mail";
        NSRange gap = [t rangeOfString:@" "];
        strlcpy((char *)name, [t substringFromIndex:gap.location + 1].UTF8String, cap);
        return t.intValue;
    }
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:front_pid()];
    if (cap) {
        strlcpy((char *)name, app.localizedName.UTF8String ?: "", cap);
        while (strlen((char *)name) && ![[NSString alloc] initWithUTF8String:(char *)name]) {
            name[strlen((char *)name) - 1] = 0;
        }
    }
    if (is_own_page()) return 2;
    if (!AXIsProcessTrusted()) return -2;
    if (!app || IsSecureEventInputEnabled() || app.processIdentifier == getpid()) return -1;
    AXUIElementRef el = (__bridge AXUIElementRef)focused_element();
    if (!el) return [app.bundleIdentifier isEqual:@"com.apple.finder"] ? -1 : 0;
    NSString *role = ax_attr(el, kAXRoleAttribute);
    if ([@[ @"AXTextField", @"AXTextArea", @"AXComboBox", @"AXSearchField" ] containsObject:role ?: @""]) return 1;
    Boolean settable = false;
    if (!AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute, &settable) && settable) return 1;
    if (ax_attr(el, CFSTR("AXEditableAncestor"))) return 1;
    NSArray *nonEditable = @[ @"AXButton", @"AXList", @"AXOutline", @"AXImage", @"AXScrollArea", @"AXScrollBar",
                              @"AXMenuItem", @"AXMenuBarItem", @"AXCheckBox", @"AXRadioButton", @"AXSlider",
                              @"AXToolbar", @"AXBrowser", @"AXRow", @"AXPopUpButton" ];
    return [nonEditable containsObject:role ?: @""] ? -1 : 0;
}

// Checks the character before the cursor to decide if a leading space is needed.
// When an app will not expose its text, join only straight after another dictation with no key or click since.
int32_t nb_target_joins(void) {
    if (is_simulated_test()) return 0;
    NSString *text = nil;
    NSRange range = { NSNotFound, 0 };
    if (is_own_page()) {
        NSTextView *v = (NSTextView *)NSApp.keyWindow.firstResponder;
        text = v.string;
        range = v.selectedRange;
    } else {
        AXUIElementRef el = (__bridge AXUIElementRef)focused_element();
        id sel = ax_attr(el, kAXSelectedTextRangeAttribute), val = ax_attr(el, kAXValueAttribute);
        CFRange c;
        if (sel && AXValueGetValue((__bridge AXValueRef)sel, kAXValueTypeCFRange, &c) && c.location >= 0 && [val isKindOfClass:NSString.class]) {
            text = val;
            range = NSMakeRange((NSUInteger)c.location, (NSUInteger)c.length);
        }
    }
    if (text && range.location != NSNotFound && range.location <= text.length && text.length) {
        if (!range.location) return 0;
        unichar ch = [text characterAtIndex:range.location - 1];
        return ![NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:ch]
            && ![@"([{“‘\"'/@#-—" containsString:[NSString stringWithCharacters:&ch length:1]];
    }
    return front_pid() == g_typed_pid
        && hid_event_count(kCGEventKeyDown) <= g_keys_before + 1
        && hid_event_count(kCGEventLeftMouseDown) == g_clicks_before;
}

static void post_cmd_key(CGKeyCode keyCode) {
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStatePrivate);
    NSString *testPid = nb_env(NBEnvTestPid);
    for (int down = 1; down >= 0; down--) {
        CGEventRef e = CGEventCreateKeyboardEvent(src, keyCode, down);
        CGEventSetFlags(e, kCGEventFlagMaskCommand);
        if (testPid) CGEventPostToPid(testPid.intValue, e);
        else CGEventPost(kCGSessionEventTap, e);
        CFRelease(e);
    }
    CFRelease(src);
}

// Command-V only pastes once the user's held modifier keys have been released.
static void when_keys_are_up(int triesLeft, void (^then)(void)) {
    CGEventFlags held = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState)
                      & (kCGEventFlagMaskAlternate | kCGEventFlagMaskControl | kCGEventFlagMaskShift | kCGEventFlagMaskCommand);
    if (!held || !triesLeft) { then(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NBWaitKeysUpStepMs * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        when_keys_are_up(triesLeft - 1, then);
    });
}

static NSArray<NSPasteboardItem *> *snapshot_pasteboard(NSPasteboard *pb) {
    NSMutableArray *all = [NSMutableArray new];
    for (NSPasteboardItem *item in pb.pasteboardItems) {
        NSPasteboardItem *copy = [NSPasteboardItem new];
        for (NSPasteboardType t in item.types) {
            NSData *d = [item dataForType:t];
            if (d) [copy setData:d forType:t];
        }
        [all addObject:copy];
    }
    return all;
}

int32_t nb_type(const uint8_t *text, size_t n) {
    NSString *t = nb_str(text, n);
    if (!t.length) return -1;
    if (is_simulated_test()) {
        fprintf(stderr, "TYPED %s\n", t.UTF8String);
        g_typed_pid = getpid() + 1;
        nb_post(@"dT 1");
        return 0;
    }
    if (is_own_page()) {
        NSTextView *v = (NSTextView *)NSApp.keyWindow.firstResponder;
        g_typed_pid = getpid();
        [v insertText:t replacementRange:v.selectedRange];
        nb_post(@"dT 1");
        return 0;
    }
    pid_t targetPid = front_pid();
    when_keys_are_up(NBWaitKeysUpMaxTries, ^{
        if (front_pid() != targetPid || !AXIsProcessTrusted()) { nb_post(@"dT 0"); return; }
        NSPasteboard *pb = nb_env(NBEnvTestPid) ? [NSPasteboard pasteboardWithName:@"bloodbook.test"] : NSPasteboard.generalPasteboard;
        NSArray *saved = snapshot_pasteboard(pb);
        [pb clearContents];
        NSPasteboardItem *item = [NSPasteboardItem new];
        [item setString:t forType:NSPasteboardTypeString];
        // Clipboard managers skip entries carrying these marker types.
        [item setString:@"" forType:@"org.nspasteboard.TransientType"];
        [item setString:@"" forType:@"org.nspasteboard.AutoGeneratedType"];
        [pb writeObjects:@[ item ]];
        NSInteger changeCount = pb.changeCount;
        post_cmd_key(kVK_ANSI_V);
        g_typed_pid = targetPid;
        g_keys_before = hid_event_count(kCGEventKeyDown);
        g_clicks_before = hid_event_count(kCGEventLeftMouseDown);
        nb_post(@"dT 1");
        // Slow apps read the clipboard slightly after Command-V is posted.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NBClipboardRestoreDelayMs * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (pb.changeCount != changeCount) return;
            [pb clearContents];
            if (saved.count) [pb writeObjects:saved];
        });
    });
    return 0;
}

int32_t nb_untype(void) {
    if (is_simulated_test()) { fprintf(stderr, "UNTYPED\n"); return 0; }
    if (!g_typed_pid || front_pid() != g_typed_pid) return -1;
    if (g_typed_pid == getpid()) {
        NSResponder *r = NSApp.keyWindow.firstResponder;
        if (![r isKindOfClass:NSTextView.class]) return -1;
        [((NSTextView *)r).undoManager undo];
    } else {
        post_cmd_key(kVK_ANSI_Z);
    }
    g_typed_pid = 0;
    return 0;
}

int32_t nb_allow_typing(void) {
    if (is_simulated_test()) return 0;
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge id)kAXTrustedCheckOptionPrompt: @YES });
}

static NSString *dictate_pref_key(uint32_t what) {
    if (what == 0) return NBPrefDictateKey;
    if (what == 1) return NBPrefDictateTidy;
    if (what == 2) return NBPrefDictateCopy;
    return nil;
}

int32_t nb_dict_pref(uint32_t what) {
    NSString *key = dictate_pref_key(what);
    if (!key || nb_is_testing()) return 1;
    id val = [NSUserDefaults.standardUserDefaults objectForKey:key];
    return val ? [val intValue] : 1;
}

int32_t nb_dict_pref_set(uint32_t what, uint32_t to) {
    NSString *key = dictate_pref_key(what);
    if (!key || nb_is_testing()) return 0;
    [NSUserDefaults.standardUserDefaults setInteger:(NSInteger)to forKey:key];
    return 0;
}
