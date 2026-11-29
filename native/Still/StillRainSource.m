#import "StillRainSource.h"
#import "RainSynthesis.h"
#import <AudioToolbox/AudioToolbox.h>

@implementation StillRainSource {
    StillRainState _state;
}

- (instancetype)initWithSeed:(uint64_t)seed {
    self = [super init];
    if (self) StillRainInitialize(&_state, seed);
    return self;
}

- (AVAudioSourceNodeRenderBlock)renderBlock {
    // The block owns this source. Only the audio engine's render thread
    // advances the state, even when volume changes on the main thread.
    return ^OSStatus(BOOL *silent, const AudioTimeStamp *timestamp, AVAudioFrameCount count, AudioBufferList *output) {
        (void)timestamp;
        if (count == 0) {
            *silent = YES;
            return noErr;
        }
        if (output->mNumberBuffers != 2) return kAudio_ParamError;
        AudioBuffer *left = &output->mBuffers[0];
        AudioBuffer *right = &output->mBuffers[1];
        if (!left->mData || !right->mData || left->mNumberChannels != 1 || right->mNumberChannels != 1 ||
            left->mDataByteSize / sizeof(float) < count || right->mDataByteSize / sizeof(float) < count) {
            return kAudio_ParamError;
        }
        StillRainRender(&self->_state, left->mData, right->mData, count);
        *silent = NO;
        return noErr;
    };
}

@end
