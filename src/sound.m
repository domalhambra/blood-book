// Note recording (microphone, Mac audio, speaker diarization, corrector) and audio playback.
// Leaves shared audio conversion to recorder.m, subprocess control to speech.m, and dictation to dictate.m.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>
#include <math.h>
#include <signal.h>
#import "events.h"
#import "internal.h"
#import "recorder.h"
#import "sound.h"
#import "speech.h"

static const int NBHeardAmplitudeThreshold = 20;
static const UInt32 NBAacBitratePerChannel = 32000;
static const AVAudioFrameCount NBMicBufferFrames = 4800;
static const NSUInteger NBPcmMaxBytes = NB_AUDIO_RATE * 2 * 300;  // 5 minutes
static const NSUInteger NBPcmTrimBytes = NB_AUDIO_RATE * 2 * 60;  // drop oldest 1 minute
static const uint64_t NBMixIntervalMs = 50;
static const uint64_t NBMixLeewayMs = 5;

static dispatch_queue_t g_q;
static dispatch_source_t g_timer;
static NBSource *g_mic, *g_mac;
static NBMicTap *g_mic_tap;
static AudioObjectID g_tap, g_agg;
static AudioDeviceIOProcID g_proc;
static ExtAudioFileRef g_file;
static NSFileHandle *g_to_engine;
static NSTask *g_engine;
static NSMutableData *g_pcm;      // audio awaiting correction; touched on g_q
static uint64_t g_pcm_from;       // byte offset of g_pcm from recording start
static NBCorrector *g_fixer;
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

static bool open_aac_file(NSString *path, UInt32 channels) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:nil];
    AudioStreamBasicDescription aac = { .mSampleRate = NB_AUDIO_RATE, .mFormatID = kAudioFormatMPEG4AAC, .mChannelsPerFrame = channels };
    // An ADTS stream remains playable even if the app exits before closing the file.
    if (ExtAudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], kAudioFileAAC_ADTSType, &aac, NULL, 0, &g_file)) return false;
    AudioStreamBasicDescription pcm = {
        .mSampleRate = NB_AUDIO_RATE, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBitsPerChannel = 16, .mChannelsPerFrame = channels,
        .mBytesPerFrame = 2 * channels, .mFramesPerPacket = 1, .mBytesPerPacket = 2 * channels,
    };
    if (ExtAudioFileSetProperty(g_file, kExtAudioFileProperty_ClientDataFormat, sizeof pcm, &pcm)) return false;
    AudioConverterRef converter;
    UInt32 sz = sizeof converter, bitrate = NBAacBitratePerChannel * channels;
    if (!ExtAudioFileGetProperty(g_file, kExtAudioFileProperty_AudioConverter, &sz, &converter) && converter) {
        AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, sizeof bitrate, &bitrate);
        CFArrayRef none = NULL;
        ExtAudioFileSetProperty(g_file, kExtAudioFileProperty_ConverterConfig, sizeof none, &none);
    }
    return true;
}

// Every tick writes as many tenths of a second as have elapsed since recording started.
static void mix_blocks(void) {
    while (g_on && g_blocks < (uint64_t)((CACurrentMediaTime() - g_start) * NB_AUDIO_RATE / NB_AUDIO_BLOCK)) {
        int16_t macBuf[NB_AUDIO_BLOCK] = { 0 }, micBuf[NB_AUDIO_BLOCK] = { 0 };
        int16_t mono[NB_AUDIO_BLOCK], stereo[NB_AUDIO_BLOCK * 2];
        if (g_mac) [g_mac give:macBuf];
        if (g_mic) [g_mic give:micBuf];
        for (int i = 0; i < NB_AUDIO_BLOCK; i++) {
            mono[i] = (int16_t)MAX(-32768, MIN(32767, macBuf[i] + micBuf[i]));
            stereo[2 * i] = macBuf[i];
            stereo[2 * i + 1] = micBuf[i];
            if (abs(mono[i]) > NBHeardAmplitudeThreshold) g_heard = true;
        }
        g_level = nb_audio_level(mono, NB_AUDIO_BLOCK);
        bool both = g_mac && g_mic;
        AudioBufferList list = {
            .mNumberBuffers = 1,
            .mBuffers = { { both ? 2 : 1, both ? sizeof stereo : sizeof mono, both ? (void *)stereo : (void *)mono } },
        };
        if (g_file && ExtAudioFileWrite(g_file, NB_AUDIO_BLOCK, &list)) {
            ExtAudioFileDispose(g_file);
            g_file = NULL;
            nb_post_async(@"E The audio could not be saved. Is the disk full?");
        }
        [g_to_engine writeData:[NSData dataWithBytes:mono length:sizeof mono] error:nil];
        NSFileHandle *who = g_to_who;
        if (who) {
            NSData *d = both ? [NSData dataWithBytes:stereo length:sizeof stereo] : [NSData dataWithBytes:mono length:sizeof mono];
            dispatch_async(g_who_q, ^{ [who writeData:d error:nil]; });
        }
        [g_pcm appendBytes:mono length:sizeof mono];
        if (g_pcm.length > NBPcmMaxBytes) {
            [g_pcm replaceBytesInRange:NSMakeRange(0, NBPcmTrimBytes) withBytes:NULL length:0];
            g_pcm_from += NBPcmTrimBytes;
        }
        g_blocks++;
        g_seconds = (int)(g_blocks / 10);
    }
}

static bool start_who(bool isCall) {
    NSString *exe = [NSBundle.mainBundle pathForResource:@"speakers" ofType:nil];
    NSString *model = nb_model_path(NBSpeakersModelFile);
    if (!exe || ![NSFileManager.defaultManager fileExistsAtPath:model]) return false;
    if (!g_who_q) g_who_q = dispatch_queue_create("bloodbook.who", DISPATCH_QUEUE_SERIAL);
    int mine = ++g_who_run;
    NSFileHandle *to = nil;
    g_who = nb_run_process(exe, @[ model, isCall ? @"call" : @"mono" ], &to, ^(NSString *s) {
        if (mine == g_who_run) nb_post(s);
    }, ^{
        if (mine == g_who_run) { g_who = nil; nb_post(@"M"); }
    });
    g_to_who = to;
    return g_who != nil;
}

static OSStatus start_mac_tap(void) {
    CATapDescription *desc = [[CATapDescription alloc] initMonoGlobalTapButExcludeProcesses:@[]];
    desc.privateTap = YES;
    OSStatus err = AudioHardwareCreateProcessTap(desc, &g_tap);
    if (err) return err;
    NSDictionary *agg = @{
        @kAudioAggregateDeviceNameKey: NBWindowTitle,
        @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceTapAutoStartKey: @YES,
        @kAudioAggregateDeviceTapListKey: @[ @{ @kAudioSubTapUIDKey: desc.UUID.UUIDString, @kAudioSubTapDriftCompensationKey: @YES } ],
    };
    if ((err = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)agg, &g_agg))) return err;
    AudioStreamBasicDescription fmtDesc;
    UInt32 sz = sizeof fmtDesc;
    AudioObjectPropertyAddress addr = { kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    if ((err = AudioObjectGetPropertyData(g_tap, &addr, 0, NULL, &sz, &fmtDesc))) return err;
    AVAudioFormat *fmt = [[AVAudioFormat alloc] initWithStreamDescription:&fmtDesc];
    NBSource *to = g_mac;
    err = AudioDeviceCreateIOProcIDWithBlock(&g_proc, g_agg, g_q,
        ^(const AudioTimeStamp *now, const AudioBufferList *inList, const AudioTimeStamp *it, AudioBufferList *outList, const AudioTimeStamp *ot) {
            (void)now; (void)it; (void)outList; (void)ot;
            AVAudioPCMBuffer *buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt bufferListNoCopy:inList deallocator:nil];
            if (buf) [to take:buf];
        });
    return err ?: AudioDeviceStart(g_agg, g_proc);
}

int32_t nb_fix_start(void) {
    if (!g_fixer) {
        g_fixer = [[NBCorrector alloc] initWithQueueLabel:"bloodbook.fix"
                                                   onLine:^(NSString *s) { nb_post(s); }
                                                    onEnd:^{ nb_post(@"N"); }];
    }
    return [g_fixer start] ? 0 : -1;
}

int32_t nb_fix_on(void) { return g_fixer.running ? 1 : 0; }

int32_t nb_fix_words(const uint8_t *terms, size_t n) {
    if (!g_fixer.running) return -1;
    [g_fixer sendWords:[NSData dataWithBytes:terms length:n]];
    return 0;
}

int32_t nb_fix(uint64_t from_ms, uint64_t to_ms) {
    if (!g_fixer.running) return -1;
    __block NSData *part = nil;
    dispatch_sync(g_q, ^{
        uint64_t a = from_ms * NB_PCM_BYTES_PER_MS;
        uint64_t b = MIN(to_ms * NB_PCM_BYTES_PER_MS, g_pcm_from + g_pcm.length);
        if (a < g_pcm_from || b <= a) return;
        part = [g_pcm subdataWithRange:NSMakeRange((NSUInteger)(a - g_pcm_from), (NSUInteger)(b - a))];
        [g_pcm replaceBytesInRange:NSMakeRange(0, (NSUInteger)(b - g_pcm_from)) withBytes:NULL length:0];
        g_pcm_from = b;
    });
    if (!part) return -1;
    [g_fixer sendAudio:part tag:from_ms];
    return 0;
}

int32_t nb_fix_stop(void) {
    [g_fixer stopNow];
    return 0;
}

int32_t nb_who_on(void) { return g_who != nil; }

int32_t nb_rec_start(uint32_t from, const uint8_t *path, size_t n) {
    if (g_on || g_engine) return -1;
    signal(SIGPIPE, SIG_IGN);
    if (!g_q) g_q = dispatch_queue_create("bloodbook.sound", DISPATCH_QUEUE_SERIAL);
    nb_play_stop();
    NSFileHandle *to = nil;
    g_engine = nb_start_whisper(&to, ^(NSString *s) { nb_post(s); }, ^{ nb_post(@"X"); });
    g_to_engine = to;
    if (!g_engine) return -2;
    if (!open_aac_file(nb_str(path, n), from == 3 ? 2 : 1)) {
        [g_to_engine closeAndReturnError:nil];
        g_engine = nil;
        g_to_engine = nil;
        return -3;
    }
    g_mic = (from & 1) ? [NBSource new] : nil;
    g_mac = (from & 2) ? [NBSource new] : nil;
    g_pcm = [NSMutableData new];
    g_pcm_from = 0;
    g_to_who = nil; g_who = nil; g_who_run++;
    if (from & 2) start_who(from == 3);
    g_blocks = 0; g_seconds = 0; g_level = 0; g_heard = false;
    g_start = CACurrentMediaTime();
    g_on = true;

    NSString *testWav = nb_env(NBEnvTestWav);
    if (testWav) {
        nb_feed_test_wav(testWav, g_q, g_mac ?: g_mic, ^BOOL { return g_on; }, nil);
        NSString *testMic = nb_env(NBEnvTestMic);
        if (testMic && g_mac && g_mic) nb_feed_test_wav(testMic, g_q, g_mic, ^BOOL { return g_on; }, nil);
    } else {
        if (g_mac) {
            OSStatus e = start_mac_tap();
            if (e) nb_post([NSString stringWithFormat:@"E The Mac's sound could not be recorded (%d).", (int)e]);
        }
        if (g_mic) {
            g_mic_tap = [NBMicTap new];
            [g_mic_tap startWithQueue:g_q source:g_mic bufferSize:NBMicBufferFrames onChunk:nil
                              onError:^(NSString *msg) { nb_post([@"E " stringByAppendingString:msg]); }];
        }
    }
    g_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, g_q);
    dispatch_source_set_timer(g_timer, DISPATCH_TIME_NOW, NBMixIntervalMs * NSEC_PER_MSEC, NBMixLeewayMs * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(g_timer, ^{ mix_blocks(); });
    dispatch_resume(g_timer);
    return 0;
}

int32_t nb_rec_stop(void) {
    if (!g_on) return 0;
    [g_mic_tap stop];
    g_mic_tap = nil;
    if (g_proc) { AudioDeviceStop(g_agg, g_proc); AudioDeviceDestroyIOProcID(g_agg, g_proc); g_proc = NULL; }
    if (g_agg) { AudioHardwareDestroyAggregateDevice(g_agg); g_agg = 0; }
    if (g_tap) { AudioHardwareDestroyProcessTap(g_tap); g_tap = 0; }
    dispatch_sync(g_q, ^{
        mix_blocks();
        g_on = false;
        g_level = 0;
        if (g_timer) { dispatch_source_cancel(g_timer); g_timer = nil; }
        if (g_file) { ExtAudioFileDispose(g_file); g_file = NULL; }
        [g_to_engine closeAndReturnError:nil];
        g_to_engine = nil;
        NSFileHandle *who = g_to_who;
        g_to_who = nil;
        if (who) dispatch_async(g_who_q, ^{ [who closeAndReturnError:nil]; });
    });
    g_engine = nil;
    g_mic = nil;
    g_mac = nil;
    return 0;
}

int32_t nb_rec_seconds(void) { return g_seconds; }
int32_t nb_rec_ms(void) { __block int32_t ms = 0; if (g_q) dispatch_sync(g_q, ^{ ms = (int32_t)(g_blocks * 100); }); return ms; }
int32_t nb_rec_level(void) { return g_on ? g_level : 0; }
int32_t nb_rec_heard(void) { return g_heard; }

int32_t nb_play(const uint8_t *path, size_t n, float at) {
    NSString *p = nb_str(path, n);
    if (!g_player || ![p isEqual:g_playing]) {
        g_player = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:p] error:nil];
        g_playing = p;
    }
    if (!g_player) return -1;
    // The length of an ADTS stream file is only an estimate, so seek without clamping to duration.
    g_player.currentTime = at > 0 ? at : 0;
    if (nb_env(NBEnvTestWav)) g_player.volume = 0;
    return [g_player play] ? 0 : -1;
}

int32_t nb_play_pause(void) { if (!g_player) return -1; if (g_player.playing) [g_player pause]; else [g_player play]; return 0; }
int32_t nb_play_stop(void) { [g_player stop]; g_player = nil; g_playing = nil; return 0; }
int32_t nb_play_at(void) { return g_player ? (int32_t)g_player.currentTime : -1; }
int32_t nb_play_on(void) { return g_player.playing; }
