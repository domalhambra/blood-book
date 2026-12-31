#pragma once
#import <AVFoundation/AVFoundation.h>
// Shared by sound.m and dictate.m.
enum { RATE = 16000, BLOCK = 1600 };

// One source of sound, converted to 16 kHz mono and waiting to be used. Touch it on one queue only.
@interface Source : NSObject
@property NSMutableData *waiting;
@property AVAudioConverter *conv;
- (void)take:(AVAudioPCMBuffer *)in;
- (void)give:(int16_t *)to;
@end

// Runs a helper program and hands each line it prints to `line`, on the main thread.
NSTask *nb_run(NSString *exe, NSArray<NSString *> *args, NSFileHandle **to, void (^line)(NSString *), void (^end)(void));
