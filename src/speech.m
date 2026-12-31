// Shared subprocess runner, quick Whisper engine launcher, and corrector process controller.
// Used independently by sound.m (note recording) and dictate.m (hold-to-dictate).
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#import "internal.h"
#import "speech.h"

static const int64_t NBStopGraceSeconds = 5;

NSTask *nb_run_process(NSString *exe,
                       NSArray<NSString *> *args,
                       NSFileHandle **stdinHandle,
                       void (^onLine)(NSString *line),
                       void (^onEnd)(void)) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:exe];
    task.arguments = args;
    NSPipe *inPipe = [NSPipe pipe];
    NSPipe *outPipe = [NSPipe pipe];
    task.standardInput = inPipe;
    task.standardOutput = outPipe;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil]) return nil;
    *stdinHandle = inPipe.fileHandleForWriting;
    NSFileHandle *reader = outPipe.fileHandleForReading;
    [NSThread detachNewThreadWithBlock:^{
        FILE *f = fdopen(dup(reader.fileDescriptor), "r");
        if (f) {
            char *buf = NULL;
            size_t cap = 0;
            ssize_t n;
            while ((n = getline(&buf, &cap, f)) > 0) {
                NSString *line = [[NSString alloc] initWithBytes:buf length:(NSUInteger)(n - 1) encoding:NSUTF8StringEncoding];
                if (line && onLine) dispatch_async(dispatch_get_main_queue(), ^{ onLine(line); });
            }
            free(buf);
            fclose(f);
        }
        if (onEnd) dispatch_async(dispatch_get_main_queue(), ^{ onEnd(); });
    }];
    return task;
}

NSTask *nb_start_whisper(NSFileHandle **stdinHandle,
                         void (^onLine)(NSString *line),
                         void (^onEnd)(void)) {
    NSString *exe = [NSBundle.mainBundle pathForResource:@"whisper_blood" ofType:nil];
    NSString *model = nb_model_path(NBWhisperModelFile);
    if (!exe || ![NSFileManager.defaultManager fileExistsAtPath:model]) return nil;
    return nb_run_process(exe, @[ @"listen", model ], stdinHandle, onLine, onEnd);
}

@implementation NBCorrector {
    dispatch_queue_t _writeQueue;
    NSTask *_task;
    NSFileHandle *_stdin;
    int _runId;
    int _idleGen;
    void (^_onLine)(NSString *);
    void (^_onEnd)(void);
}

- (instancetype)initWithQueueLabel:(const char *)label
                            onLine:(void (^)(NSString *line))onLine
                             onEnd:(void (^)(void))onEnd {
    if ((self = [super init])) {
        _writeQueue = dispatch_queue_create(label, DISPATCH_QUEUE_SERIAL);
        _onLine = [onLine copy];
        _onEnd = [onEnd copy];
    }
    return self;
}

- (BOOL)running {
    return _task != nil;
}

- (BOOL)start {
    if (_task) return YES;
    NSString *py = [NSBundle.mainBundle objectForInfoDictionaryKey:@"BloodBookPython"];
    NSString *script = [NSBundle.mainBundle pathForResource:@"corrector" ofType:@"py"];
    if (!py.length || !script || nb_env(NBEnvNoFix)) return NO;
    int mine = ++_runId;
    NSFileHandle *to = nil;
    __weak typeof(self) weakSelf = self;
    _task = nb_run_process(py, @[ script ], &to, ^(NSString *line) {
        NBCorrector *strongSelf = weakSelf;
        if (!strongSelf || mine != strongSelf->_runId) return;
        if (strongSelf->_onLine) strongSelf->_onLine(line);
    }, ^{
        NBCorrector *strongSelf = weakSelf;
        if (!strongSelf || mine != strongSelf->_runId) return;
        strongSelf->_task = nil;
        strongSelf->_stdin = nil;
        if (strongSelf->_onEnd) strongSelf->_onEnd();
    });
    _stdin = to;
    return _task != nil;
}

- (void)writeHeader:(NSString *)header body:(NSData *)body {
    NSFileHandle *to = _stdin;
    if (!to) return;
    dispatch_async(_writeQueue, ^{
        if ([to writeData:[header dataUsingEncoding:NSUTF8StringEncoding] error:nil]) {
            [to writeData:body error:nil];
        }
    });
}

- (void)sendWords:(NSData *)utf8Terms {
    if (!_task) return;
    [self writeHeader:[NSString stringWithFormat:@"W %lu\n", (unsigned long)utf8Terms.length] body:utf8Terms];
}

- (void)sendAudio:(NSData *)pcmData tag:(uint64_t)tag {
    if (!_task || !pcmData.length) return;
    [self writeHeader:[NSString stringWithFormat:@"A %llu %lu\n", (unsigned long long)tag, (unsigned long)pcmData.length] body:pcmData];
}

- (void)cancelIdleStop {
    _idleGen++;
}

- (void)stopAfterIdleSeconds:(int64_t)seconds {
    int mine = ++_idleGen;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NBCorrector *strongSelf = weakSelf;
        if (!strongSelf || mine != strongSelf->_idleGen || !strongSelf->_task) return;
        [strongSelf closeProcess];
    });
}

- (void)stopNow {
    if (!_task) return;
    _runId++;
    _idleGen++;
    [self closeProcess];
}

- (void)closeProcess {
    NSFileHandle *to = _stdin;
    NSTask *task = _task;
    _task = nil;
    _stdin = nil;
    dispatch_async(_writeQueue, ^{ [to closeAndReturnError:nil]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NBStopGraceSeconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (task.running) [task terminate];
    });
}
@end
