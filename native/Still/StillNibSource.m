#import "StillNibSource.h"
#import "FountainFriction.h"
#import <stdatomic.h>

@implementation StillNibSource {
    _Atomic(float) _level, _brightness;
    _Atomic(unsigned) _revision;
    unsigned _lastRevision;
    FountainFriction _friction;
}

- (instancetype)init {
    if ((self = [super init])) { _friction.noise = arc4random() | 1u; }
    return self;
}

- (void)updateLevel:(float)level brightness:(float)brightness {
    atomic_store_explicit(&_level, level, memory_order_relaxed);
    atomic_store_explicit(&_brightness, brightness, memory_order_relaxed);
    atomic_fetch_add_explicit(&_revision, 1, memory_order_release);
}

- (AVAudioSourceNodeRenderBlock)renderBlock {
    return ^OSStatus(BOOL *silent, const AudioTimeStamp *time, AVAudioFrameCount frames, AudioBufferList *buffers) {
        if (buffers->mNumberBuffers != 1 || !buffers->mBuffers[0].mData ||
            buffers->mBuffers[0].mDataByteSize / sizeof(float) < frames) return kAudio_ParamError;
        unsigned revision = atomic_load_explicit(&self->_revision, memory_order_acquire);
        float level = atomic_load_explicit(&self->_level, memory_order_relaxed);
        float color = atomic_load_explicit(&self->_brightness, memory_order_relaxed);
        if (revision != self->_lastRevision) {
            self->_lastRevision = revision;
            self->_friction.remaining = 2646; // 60 ms at 44.1 kHz, also silences a stationary nib.
        }
        float *out = buffers->mBuffers[0].mData;
        BOOL quiet = YES;
        for (unsigned i = 0; i < frames; i++) {
            out[i] = FountainSample(&self->_friction, level, color);
            if (out[i] != 0) quiet = NO;
        }
        *silent = quiet;
        return noErr;
    };
}
@end
