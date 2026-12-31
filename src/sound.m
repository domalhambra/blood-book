// Records the microphone and the Mac's sound, feeds the speech engine, and plays audio back.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>
#include <math.h>
#include <signal.h>
#include "bridge.h"
#include "sound.h"

enum { RATE = 16000, BLOCK = 1600 };

// One source of sound, converted to 16 kHz mono and waiting to be mixed. Used only on g_q.
@interface Source : NSObject
@property NSMutableData *waiting;
@property AVAudioConverter *conv;
@end
@implementation Source
- (instancetype)init { if ((self = [super init])) _waiting = [NSMutableData new]; return self; }
- (void)take:(AVAudioPCMBuffer *)in {
    AVAudioFormat *to = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16 sampleRate:RATE channels:1 interleaved:YES];
    if (!_conv || ![_conv.inputFormat isEqual:in.format]) _conv = [[AVAudioConverter alloc] initFromFormat:in.format toFormat:to];
    AVAudioFrameCount cap = (AVAudioFrameCount)(in.frameLength * (double)RATE / in.format.sampleRate) + 64;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:to frameCapacity:cap];
    __block bool used = false;
    [_conv convertToBuffer:out error:nil withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount c, AVAudioConverterInputStatus *st) {
        (void)c;
        *st = used ? AVAudioConverterInputStatus_NoDataNow : AVAudioConverterInputStatus_HaveData;
        AVAudioBuffer *give = used ? nil : in;
        used = true;
        return give;
    }];
    [_waiting appendBytes:out.int16ChannelData[0] length:out.frameLength * 2];
}
// Copies the next block out, with silence where sound is missing.
- (void)give:(int16_t *)to {
    memset(to, 0, BLOCK * 2);
    NSUInteger n = MIN(_waiting.length, (NSUInteger)BLOCK * 2);
    memcpy(to, _waiting.bytes, n);
    [_waiting replaceBytesInRange:NSMakeRange(0, n) withBytes:NULL length:0];
    // Two clocks drift apart. Never fall more than half a second behind.
    if (_waiting.length > RATE) [_waiting replaceBytesInRange:NSMakeRange(0, _waiting.length - RATE / 2) withBytes:NULL length:0];
}
@end

static dispatch_queue_t g_q;
static dispatch_source_t g_timer;
static Source *g_mic, *g_mac;
static AVAudioEngine *g_input;
static AudioObjectID g_tap, g_agg;
static AudioDeviceIOProcID g_proc;
static ExtAudioFileRef g_file;
static NSFileHandle *g_to_engine;
static NSTask *g_engine;
static NSMutableData *g_pcm;        // sound that may still need correcting; used on g_q
static uint64_t g_pcm_from;         // where it starts, in bytes since recording began
static NSTask *g_fixer;
static NSFileHandle *g_to_fixer;
static dispatch_queue_t g_fix_q;    // writing can wait while the model loads
static int g_fix_run;
static NSTask *g_who;
static NSFileHandle *g_to_who;
static dispatch_queue_t g_who_q;
static int g_who_run;
static uint64_t g_blocks;
static CFTimeInterval g_start;
static _Atomic bool g_on, g_heard;
static _Atomic int g_seconds;
static _Atomic int32_t g_level;
static AVAudioPlayer *g_player;
static NSString *g_playing;

static NSString *str(const uint8_t *s, size_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @""; }
static void say(NSString *s) { dispatch_async(dispatch_get_main_queue(), ^{ nb_post(s); }); }

static bool open_file(NSString *path, UInt32 channels) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    AudioStreamBasicDescription aac = { .mSampleRate = RATE, .mFormatID = kAudioFormatMPEG4AAC, .mChannelsPerFrame = channels };
    // A stream file can still be played if the app stops without finishing it.
    if (ExtAudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], kAudioFileAAC_ADTSType, &aac, NULL, 0, &g_file)) return false;
    AudioStreamBasicDescription pcm = { .mSampleRate = RATE, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBitsPerChannel = 16, .mChannelsPerFrame = channels, .mBytesPerFrame = 2 * channels, .mFramesPerPacket = 1, .mBytesPerPacket = 2 * channels };
    if (ExtAudioFileSetProperty(g_file, kExtAudioFileProperty_ClientDataFormat, sizeof pcm, &pcm)) return false;
    AudioConverterRef c;
    UInt32 sz = sizeof c, rate = 32000 * channels;
    if (!ExtAudioFileGetProperty(g_file, kExtAudioFileProperty_AudioConverter, &sz, &c) && c) {
        AudioConverterSetProperty(c, kAudioConverterEncodeBitRate, sizeof rate, &rate);
        CFArrayRef none = NULL;
        ExtAudioFileSetProperty(g_file, kExtAudioFileProperty_ConverterConfig, sizeof none, &none);
    }
    return true;
}

// Every tick writes as many tenths of a second as have really passed.
static void mix(void) {
    while (g_on && g_blocks < (uint64_t)((CACurrentMediaTime() - g_start) * RATE / BLOCK)) {
        int16_t a[BLOCK] = {0}, b[BLOCK] = {0}, one[BLOCK], two[BLOCK * 2];
        if (g_mac) [g_mac give:a];
        if (g_mic) [g_mic give:b];
        double sum = 0;
        for (int i = 0; i < BLOCK; i++) {
            one[i] = (int16_t)MAX(-32768, MIN(32767, a[i] + b[i]));
            two[2 * i] = a[i];
            two[2 * i + 1] = b[i];
            if (abs(one[i]) > 20) g_heard = true;
            sum += (double)one[i] * (double)one[i];
        }
        double rms = sqrt(sum / BLOCK) / 32768.0;
        double db = rms > 1e-6 ? 20.0 * log10(rms) : -120.0;
        g_level = (int32_t)MAX(0, MIN(100, (int)llround((db + 55.0) * 2.0)));
        bool both = g_mac && g_mic;
        AudioBufferList l = { .mNumberBuffers = 1, .mBuffers = { { both ? 2 : 1, both ? sizeof two : sizeof one, both ? (void *)two : (void *)one } } };
        if (g_file && ExtAudioFileWrite(g_file, BLOCK, &l)) { ExtAudioFileDispose(g_file); g_file = NULL; say(@"E The audio could not be saved. Is the disk full?"); }
        [g_to_engine writeData:[NSData dataWithBytes:one length:sizeof one] error:nil];
        NSFileHandle *who = g_to_who;
        if (who) {
            NSData *d = both ? [NSData dataWithBytes:two length:sizeof two] : [NSData dataWithBytes:one length:sizeof one];
            dispatch_async(g_who_q, ^{ [who writeData:d error:nil]; });
        }
        [g_pcm appendBytes:one length:sizeof one];
        if (g_pcm.length > RATE * 2 * 300) { // a long silence is never asked for
            [g_pcm replaceBytesInRange:NSMakeRange(0, RATE * 2 * 60) withBytes:NULL length:0];
            g_pcm_from += RATE * 2 * 60;
        }
        g_blocks++;
        g_seconds = (int)(g_blocks / 10);
    }
}

// Runs a helper program and hands each line it prints to `line`, on the main thread.
static NSTask *run(NSString *exe, NSArray<NSString *> *args, NSFileHandle **to, void (^line)(NSString *), void (^end)(void)) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:exe];
    t.arguments = args;
    NSPipe *in = [NSPipe pipe], *out = [NSPipe pipe];
    t.standardInput = in;
    t.standardOutput = out;
    t.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![t launchAndReturnError:nil]) return nil;
    *to = in.fileHandleForWriting;
    NSFileHandle *r = out.fileHandleForReading;
    [NSThread detachNewThreadWithBlock:^{
        FILE *f = fdopen(dup(r.fileDescriptor), "r");
        char *buf = NULL;
        size_t cap = 0;
        ssize_t n;
        while ((n = getline(&buf, &cap, f)) > 0) {
            NSString *s = [[NSString alloc] initWithBytes:buf length:(NSUInteger)(n - 1) encoding:NSUTF8StringEncoding];
            if (s) dispatch_async(dispatch_get_main_queue(), ^{ line(s); });
        }
        free(buf);
        fclose(f);
        dispatch_async(dispatch_get_main_queue(), ^{ end(); });
    }];
    return t;
}

static bool start_engine(void) {
    NSString *exe = [NSBundle.mainBundle pathForResource:@"whisper_blood" ofType:nil];
    NSString *model = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Notebook/models/ggml-base.en.bin"];
    if (!exe || ![NSFileManager.defaultManager fileExistsAtPath:model]) return false;
    NSFileHandle *to = nil;
    g_engine = run(exe, @[ @"listen", model ], &to, ^(NSString *s) { nb_post(s); }, ^{ nb_post(@"X"); });
    g_to_engine = to;
    return g_engine != nil;
}

int32_t nb_fix_start(void) {
    if (g_fixer) return 0;
    NSString *py = [NSBundle.mainBundle objectForInfoDictionaryKey:@"NotebookPython"];
    NSString *script = [NSBundle.mainBundle pathForResource:@"corrector" ofType:@"py"];
    if (!py.length || !script || NSProcessInfo.processInfo.environment[@"NOTEBOOK_NO_FIX"]) return -1;
    if (!g_fix_q) g_fix_q = dispatch_queue_create("notebook.fix", DISPATCH_QUEUE_SERIAL);
    int mine = ++g_fix_run;
    NSFileHandle *to = nil;
    g_fixer = run(py, @[ script ], &to, ^(NSString *s) { if (mine == g_fix_run) nb_post(s); }, ^{
        if (mine != g_fix_run) return;
        g_fixer = nil;
        nb_post(@"N");
    });
    g_to_fixer = to;
    return g_fixer ? 0 : -1;
}
int32_t nb_fix_on(void) { return g_fixer != nil; }

static void tell(NSString *head, NSData *body) {
    NSFileHandle *to = g_to_fixer;
    dispatch_async(g_fix_q, ^{
        if ([to writeData:[head dataUsingEncoding:NSUTF8StringEncoding] error:nil]) [to writeData:body error:nil];
    });
}
int32_t nb_fix_words(const uint8_t *terms, size_t n) {
    if (!g_fixer) return -1;
    tell([NSString stringWithFormat:@"W %zu\n", n], [NSData dataWithBytes:terms length:n]);
    return 0;
}
int32_t nb_fix(uint64_t from_ms, uint64_t to_ms) {
    if (!g_fixer) return -1;
    __block NSData *part = nil;
    dispatch_sync(g_q, ^{
        uint64_t a = from_ms * 32, b = MIN(to_ms * 32, g_pcm_from + g_pcm.length);
        if (a < g_pcm_from || b <= a) return;
        part = [g_pcm subdataWithRange:NSMakeRange((NSUInteger)(a - g_pcm_from), (NSUInteger)(b - a))];
        [g_pcm replaceBytesInRange:NSMakeRange(0, (NSUInteger)(b - g_pcm_from)) withBytes:NULL length:0];
        g_pcm_from = b;
    });
    if (!part) return -1;
    tell([NSString stringWithFormat:@"A %llu %lu\n", from_ms, (unsigned long)part.length], part);
    return 0;
}
int32_t nb_fix_stop(void) {
    if (!g_fixer) return 0;
    g_fix_run++;
    NSFileHandle *to = g_to_fixer;
    NSTask *t = g_fixer;
    dispatch_async(g_fix_q, ^{ [to closeAndReturnError:nil]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (t.running) [t terminate]; });
    g_fixer = nil;
    g_to_fixer = nil;
    return 0;
}

static bool start_who(bool call) {
    NSString *exe = [NSBundle.mainBundle pathForResource:@"speakers" ofType:nil];
    NSString *model = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Notebook/models/Sortformer_v2.1.mlmodelc"];
    if (!exe || ![NSFileManager.defaultManager fileExistsAtPath:model]) return false;
    if (!g_who_q) g_who_q = dispatch_queue_create("notebook.who", DISPATCH_QUEUE_SERIAL);
    int mine = ++g_who_run;
    NSFileHandle *to = nil;
    g_who = run(exe, @[ model, call ? @"call" : @"mono" ], &to, ^(NSString *s) { if (mine == g_who_run) nb_post(s); }, ^{ if (mine == g_who_run) { g_who = nil; nb_post(@"M"); } });
    g_to_who = to;
    return g_who != nil;
}
int32_t nb_who_on(void) { return g_who != nil; }

static OSStatus start_mac(void) {
    CATapDescription *d = [[CATapDescription alloc] initMonoGlobalTapButExcludeProcesses:@[]];
    d.privateTap = YES;
    OSStatus e = AudioHardwareCreateProcessTap(d, &g_tap);
    if (e) return e;
    NSDictionary *agg = @{
        @kAudioAggregateDeviceNameKey: @"Notebook",
        @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceTapAutoStartKey: @YES,
        @kAudioAggregateDeviceTapListKey: @[ @{ @kAudioSubTapUIDKey: d.UUID.UUIDString, @kAudioSubTapDriftCompensationKey: @YES } ],
    };
    if ((e = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)agg, &g_agg))) return e;
    AudioStreamBasicDescription f;
    UInt32 sz = sizeof f;
    AudioObjectPropertyAddress a = { kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    if ((e = AudioObjectGetPropertyData(g_tap, &a, 0, NULL, &sz, &f))) return e;
    AVAudioFormat *fmt = [[AVAudioFormat alloc] initWithStreamDescription:&f];
    Source *to = g_mac;
    e = AudioDeviceCreateIOProcIDWithBlock(&g_proc, g_agg, g_q, ^(const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot) {
        (void)now; (void)it; (void)out; (void)ot;
        AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt bufferListNoCopy:in deallocator:nil];
        if (b) [to take:b];
    });
    return e ?: AudioDeviceStart(g_agg, g_proc);
}

static void start_mic(void) {
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!g_on) return;
            if (!ok) { nb_post(@"E Allow the microphone in System Settings, under Privacy & Security."); return; }
            g_input = [AVAudioEngine new];
            AVAudioInputNode *node = g_input.inputNode;
            Source *to = g_mic;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [node installTapOnBus:0 bufferSize:4800 format:[node outputFormatForBus:0] block:^(AVAudioPCMBuffer *b, AVAudioTime *t) {
                (void)t;
                dispatch_sync(g_q, ^{ [to take:b]; });
            }];
#pragma clang diagnostic pop
            if (![g_input startAndReturnError:nil]) nb_post(@"E The microphone did not start.");
        });
    }];
}

// The self-test plays a recording into the recorder instead of a real source.
static void start_test(NSString *wav, Source *to) {
    AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:wav] error:nil];
    [NSThread detachNewThreadWithBlock:^{
        while (g_on && f) {
            AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:(AVAudioFrameCount)(f.processingFormat.sampleRate / 10)];
            if (![f readIntoBuffer:b error:nil] || !b.frameLength) return;
            dispatch_sync(g_q, ^{ [to take:b]; });
            usleep(99000);
        }
    }];
}

int32_t nb_rec_start(uint32_t from, const uint8_t *path, size_t n) {
    if (g_on || g_engine) return -1;
    signal(SIGPIPE, SIG_IGN);
    if (!g_q) g_q = dispatch_queue_create("notebook.sound", DISPATCH_QUEUE_SERIAL);
    nb_play_stop();
    if (!start_engine()) return -2;
    if (!open_file(str(path, n), from == 3 ? 2 : 1)) { [g_to_engine closeAndReturnError:nil]; return -3; }
    g_mic = from & 1 ? [Source new] : nil;
    g_mac = from & 2 ? [Source new] : nil;
    g_pcm = [NSMutableData new]; g_pcm_from = 0;
    g_to_who = nil; g_who = nil; g_who_run++;
    if (from & 2) start_who(from == 3);
    g_blocks = 0; g_seconds = 0; g_level = 0; g_heard = false; g_start = CACurrentMediaTime(); g_on = true;
    NSString *test = NSProcessInfo.processInfo.environment[@"NOTEBOOK_TEST_WAV"];
    if (test) {
        start_test(test, g_mac ?: g_mic);
        NSString *mic = NSProcessInfo.processInfo.environment[@"NOTEBOOK_TEST_MIC"];
        if (mic && g_mac && g_mic) start_test(mic, g_mic);
    }
    else {
        if (g_mac) { OSStatus e = start_mac(); if (e) nb_post([NSString stringWithFormat:@"E The Mac's sound could not be recorded (%d).", (int)e]); }
        if (g_mic) start_mic();
    }
    g_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, g_q);
    dispatch_source_set_timer(g_timer, DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC, 5 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(g_timer, ^{ mix(); });
    dispatch_resume(g_timer);
    return 0;
}

int32_t nb_rec_stop(void) {
    if (!g_on) return 0;
    if (g_input) { [g_input.inputNode removeTapOnBus:0]; [g_input stop]; g_input = nil; }
    if (g_proc) { AudioDeviceStop(g_agg, g_proc); AudioDeviceDestroyIOProcID(g_agg, g_proc); g_proc = NULL; }
    if (g_agg) { AudioHardwareDestroyAggregateDevice(g_agg); g_agg = 0; }
    if (g_tap) { AudioHardwareDestroyProcessTap(g_tap); g_tap = 0; }
    dispatch_sync(g_q, ^{
        mix();
        g_on = false;
        g_level = 0;
        dispatch_source_cancel(g_timer);
        if (g_file) { ExtAudioFileDispose(g_file); g_file = NULL; }
        [g_to_engine closeAndReturnError:nil];
        NSFileHandle *who = g_to_who;
        g_to_who = nil;
        if (who) dispatch_async(g_who_q, ^{ [who closeAndReturnError:nil]; });
    });
    g_engine = nil; g_mic = nil; g_mac = nil;
    return 0;
}

int32_t nb_rec_seconds(void) { return g_seconds; }
int32_t nb_rec_ms(void) { __block int32_t ms = 0; if (g_q) dispatch_sync(g_q, ^{ ms = (int32_t)(g_blocks * 100); }); return ms; }
int32_t nb_rec_level(void) { return g_on ? g_level : 0; }
int32_t nb_rec_heard(void) { return g_heard; }

int32_t nb_play(const uint8_t *path, size_t n, float at) {
    NSString *p = str(path, n);
    if (!g_player || ![p isEqual:g_playing]) {
        g_player = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:p] error:nil];
        g_playing = p;
    }
    if (!g_player) return -1;
    g_player.currentTime = at > 0 ? at : 0; // the length of a stream file is only a guess, so do not trim to it
    if (NSProcessInfo.processInfo.environment[@"NOTEBOOK_TEST_WAV"]) g_player.volume = 0;
    return [g_player play] ? 0 : -1;
}
int32_t nb_play_pause(void) { if (!g_player) return -1; if (g_player.playing) [g_player pause]; else [g_player play]; return 0; }
int32_t nb_play_stop(void) { [g_player stop]; g_player = nil; g_playing = nil; return 0; }
int32_t nb_play_at(void) { return g_player ? (int32_t)g_player.currentTime : -1; }
int32_t nb_play_on(void) { return g_player.playing; }
