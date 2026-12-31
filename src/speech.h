// Shared subprocess runner, quick Whisper engine launcher, and corrector process controller.
// Used independently by sound.m (note recording) and dictate.m (hold-to-dictate).
#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// Launches an executable with stdin/stdout pipes and delivers each stdout line and EOF on the main thread.
NSTask *nb_run_process(NSString *exe,
                       NSArray<NSString *> *args,
                       NSFileHandle **stdinHandle,
                       void (^onLine)(NSString *line),
                       void (^onEnd)(void));

// Launches the bundled quick Whisper engine (`whisper_blood listen`) with the base English model.
NSTask *nb_start_whisper(NSFileHandle **stdinHandle,
                         void (^onLine)(NSString *line),
                         void (^onEnd)(void));

// Manages one Python `corrector.py` subprocess with its own write queue and optional idle timeout.
@interface NBCorrector : NSObject
@property (nonatomic, readonly) BOOL running;
- (instancetype)initWithQueueLabel:(const char *)label
                            onLine:(void (^)(NSString *line))onLine
                             onEnd:(void (^)(void))onEnd;
- (BOOL)start;
- (void)sendWords:(NSData *)utf8Terms;
- (void)sendAudio:(NSData *)pcmData tag:(uint64_t)tag;
- (void)cancelIdleStop;
- (void)stopAfterIdleSeconds:(int64_t)seconds;
- (void)stopNow;
@end
