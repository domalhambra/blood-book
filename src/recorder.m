// Shared 16 kHz mono audio conversion, microphone capture, test WAV playback, and level metering.
// Used independently by sound.m (note recording) and dictate.m (hold-to-dictate).
#import <AVFoundation/AVFoundation.h>
#include <math.h>
#include <unistd.h>
#import "recorder.h"

static const double NBPcmFullScale = 32768.0;
static const double NBMeterFloorRms = 1e-6;
static const double NBMeterFloorDb = -120.0;
static const double NBMeterDbOffset = 55.0;
static const double NBMeterDbScale = 2.0;
static const useconds_t NBTestChunkSleepUs = 99000;

@implementation NBSource
- (instancetype)init {
    if ((self = [super init])) _waiting = [NSMutableData new];
    return self;
}

- (void)take:(AVAudioPCMBuffer *)inBuf {
    AVAudioFormat *to = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16
                                                         sampleRate:NB_AUDIO_RATE
                                                           channels:1
                                                        interleaved:YES];
    if (!_conv || ![_conv.inputFormat isEqual:inBuf.format]) {
        _conv = [[AVAudioConverter alloc] initFromFormat:inBuf.format toFormat:to];
    }
    AVAudioFrameCount cap = (AVAudioFrameCount)(inBuf.frameLength * (double)NB_AUDIO_RATE / inBuf.format.sampleRate) + 64;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:to frameCapacity:cap];
    __block bool used = false;
    [_conv convertToBuffer:out error:nil withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount count, AVAudioConverterInputStatus *status) {
        (void)count;
        *status = used ? AVAudioConverterInputStatus_NoDataNow : AVAudioConverterInputStatus_HaveData;
        AVAudioBuffer *give = used ? nil : inBuf;
        used = true;
        return give;
    }];
    [_waiting appendBytes:out.int16ChannelData[0] length:out.frameLength * 2];
}

// Copies the next 100 ms block out, padding with silence where sound has not arrived yet.
- (void)give:(int16_t *)to {
    memset(to, 0, NB_AUDIO_BLOCK * 2);
    NSUInteger n = MIN(_waiting.length, (NSUInteger)NB_AUDIO_BLOCK * 2);
    if (n) {
        memcpy(to, _waiting.bytes, n);
        [_waiting replaceBytesInRange:NSMakeRange(0, n) withBytes:NULL length:0];
    }
    // Two hardware clocks drift apart; never fall more than half a second behind.
    if (_waiting.length > NB_AUDIO_RATE) {
        [_waiting replaceBytesInRange:NSMakeRange(0, _waiting.length - NB_AUDIO_RATE / 2) withBytes:NULL length:0];
    }
}
@end

@implementation NBMicTap {
    AVAudioEngine *_engine;
    BOOL _active;
}

- (void)startWithQueue:(dispatch_queue_t)queue
                source:(NBSource *)source
            bufferSize:(AVAudioFrameCount)bufferSize
               onChunk:(void (^)(void))onChunk
               onError:(void (^)(NSString *message))onError {
    _active = YES;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_active) return;
            if (!ok) {
                if (onError) onError(@"Allow the microphone in System Settings, under Privacy & Security.");
                return;
            }
            AVAudioEngine *eng = [AVAudioEngine new];
            AVAudioInputNode *node = eng.inputNode;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [node installTapOnBus:0 bufferSize:bufferSize format:[node outputFormatForBus:0]
                            block:^(AVAudioPCMBuffer *buf, AVAudioTime *when) {
                (void)when;
                // Must copy before the tap callback returns, as AVAudioEngine may reuse `buf`.
                dispatch_sync(queue, ^{
                    [source take:buf];
                    if (onChunk) onChunk();
                });
            }];
#pragma clang diagnostic pop
            if (![eng startAndReturnError:nil]) {
                [node removeTapOnBus:0];
                if (onError) onError(@"The microphone did not start.");
                return;
            }
            self->_engine = eng;
        });
    }];
}

- (void)stop {
    _active = NO;
    if (_engine) {
        [_engine.inputNode removeTapOnBus:0];
        [_engine stop];
        _engine = nil;
    }
}
@end

int32_t nb_audio_level(const int16_t *samples, size_t count) {
    if (!samples || count == 0) return 0;
    double sum = 0.0;
    for (size_t i = 0; i < count; i++) sum += (double)samples[i] * (double)samples[i];
    double rms = sqrt(sum / (double)count) / NBPcmFullScale;
    double db = rms > NBMeterFloorRms ? 20.0 * log10(rms) : NBMeterFloorDb;
    return (int32_t)MAX(0, MIN(100, (int)llround((db + NBMeterDbOffset) * NBMeterDbScale)));
}

void nb_feed_test_wav(NSString *wavPath,
                      dispatch_queue_t queue,
                      NBSource *source,
                      BOOL (^isRunning)(void),
                      void (^onChunk)(void)) {
    AVAudioFile *file = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:wavPath] error:nil];
    if (!file) return;
    [NSThread detachNewThreadWithBlock:^{
        AVAudioFrameCount step = (AVAudioFrameCount)(file.processingFormat.sampleRate / 10);
        while (isRunning()) {
            AVAudioPCMBuffer *buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:step];
            if (![file readIntoBuffer:buf error:nil] || !buf.frameLength) return;
            dispatch_sync(queue, ^{
                [source take:buf];
                if (onChunk) onChunk();
            });
            usleep(NBTestChunkSleepUs);
        }
    }];
}
