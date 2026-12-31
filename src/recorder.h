// Shared 16 kHz mono audio conversion, microphone capture, test WAV playback, and level metering.
// Used independently by sound.m (note recording) and dictate.m (hold-to-dictate).
#pragma once
#import <AVFoundation/AVFoundation.h>
#include <stddef.h>
#include <stdint.h>

enum {
    NB_AUDIO_RATE = 16000,
    NB_AUDIO_BLOCK = 1600,     // 100 ms at 16 kHz
    NB_PCM_BYTES_PER_MS = 32,  // 16 kHz * 2 bytes / 1000
};

// Converts incoming audio buffers into 16 kHz mono 16-bit PCM. Touch on one serial queue only.
@interface NBSource : NSObject
@property NSMutableData *waiting;
@property AVAudioConverter *conv;
- (void)take:(AVAudioPCMBuffer *)inBuf;
- (void)give:(int16_t *)to;
@end

// Captures microphone audio into an NBSource on a caller-supplied serial queue.
@interface NBMicTap : NSObject
- (void)startWithQueue:(dispatch_queue_t)queue
                source:(NBSource *)source
            bufferSize:(AVAudioFrameCount)bufferSize
               onChunk:(void (^)(void))onChunk
               onError:(void (^)(NSString *message))onError;
- (void)stop;
@end

// Computes a 0-to-100 loudness meter level from 16-bit signed PCM samples.
int32_t nb_audio_level(const int16_t *samples, size_t count);

// Feeds a WAV file into `source` in 100 ms steps for self-tests while `isRunning` returns YES.
void nb_feed_test_wav(NSString *wavPath,
                      dispatch_queue_t queue,
                      NBSource *source,
                      BOOL (^isRunning)(void),
                      void (^onChunk)(void));
