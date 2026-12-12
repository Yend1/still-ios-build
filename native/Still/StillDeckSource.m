#import "StillDeckSource.h"
#import <stdatomic.h>
#import <math.h>
#import <string.h>

// The mono source runs at 44.1 kHz. Bake the short contact sounds once.
// The render thread only mixes samples and advances the motor oscillator.
enum { sampleRate = 44100, tail = 6615, soundCount = StillDeckSoundRestart + 1 };

static void impact(float *clip, float offset, float pitch, float energy, float decay) {
    unsigned seed = (unsigned)pitch + 1;
    float last = 0, surface = 0;
    int start = (int)(offset * sampleRate);
    for (int i = start; i < tail; i++) {
        float t = (i - start) / (float)sampleRate;
        seed = 1664525u * seed + 1013904223u;
        float noise = ((seed >> 8) / 8388608.f) - 1.f;
        float contact = (noise - last) * expf(-t * 700);
        last = noise;
        float p = 2 * M_PI * pitch * t;
        surface += (noise - surface) * .36f;
        float body = .39f * sinf(p) + .23f * sinf(p * 2.83f) + .14f * sinf(p * 5.17f);
        clip[i] += energy * (.32f * contact + 1.1f * surface * expf(-t / decay)
                              + body * expf(-t / (decay * .64f)));
    }
}

@implementation StillDeckSource {
    float _clips[soundCount][tail];
    _Atomic(float) _gain, _speed;
    _Atomic(unsigned) _command;
    unsigned _lastCommand;
    int _cursor, _sound;
    unsigned _seed;
    float _phase, _motor, _low, _base;
}

- (instancetype)init {
    if ((self = [super init])) {
        impact(_clips[StillDeckSoundRecord], 0, 279, .52, .010);
        impact(_clips[StillDeckSoundRecord], .014, 520, .34, .006);
        impact(_clips[StillDeckSoundPlay], 0, 525, .46, .007);
        impact(_clips[StillDeckSoundPlay], .009, 1250, .23, .004);
        impact(_clips[StillDeckSoundPause], 0, 865, .32, .008);
        impact(_clips[StillDeckSoundPause], .012, 1550, .16, .006);
        impact(_clips[StillDeckSoundStop], 0, 354, .52, .009);
        impact(_clips[StillDeckSoundStop], .032, 715, .42, .011);
        impact(_clips[StillDeckSoundDetent], 0, 1375, .23, .003);
        impact(_clips[StillDeckSoundRocker], 0, 644, .40, .007);
        impact(_clips[StillDeckSoundRelease], 0, 1120, .24, .005);
        for (int i = 0; i < tail; i++) {
            float t = i / (float)sampleRate;
            float envelope = .095f * sinf(M_PI * i / tail) * expf(-t * 15);
            _clips[StillDeckSoundBrake][i] = envelope * sinf(2 * M_PI * t * (555 - 1540 * t));
            _clips[StillDeckSoundRestart][i] = envelope * sinf(2 * M_PI * t * (165 + 1480 * t));
        }
        [self reset];
    }
    return self;
}

- (void)setGain:(float)value { atomic_store(&_gain, fminf(1, fmaxf(0, value))); }
- (float)gain { return atomic_load(&_gain); }
- (void)setSpeed:(float)value { atomic_store(&_speed, fminf(1, fmaxf(0, value))); }
- (float)speed { return atomic_load(&_speed); }

- (void)strike:(StillDeckSound)sound {
    if ((NSUInteger)sound >= soundCount) return;
    // Replace any stale click, never queue up feedback behind another press.
    unsigned revision = (atomic_load(&_command) & ~255u) + 256u;
    atomic_store(&_command, revision | (unsigned)sound);
}

// Called only before starting or after stopping the output engine.
- (void)reset {
    _cursor = tail;
    _motor = _phase = _low = _base = 0;
    _seed = 43;
    _lastCommand = atomic_load(&_command);
    self.speed = 0;
}

- (AVAudioSourceNodeRenderBlock)renderBlock {
    return ^OSStatus(BOOL *silent, const AudioTimeStamp *time, AVAudioFrameCount frames, AudioBufferList *buffers) {
        if (buffers->mNumberBuffers != 1 || !buffers->mBuffers[0].mData ||
            buffers->mBuffers[0].mDataByteSize / sizeof(float) < frames) return kAudio_ParamError;
        unsigned command = atomic_load(&self->_command);
        if (command != self->_lastCommand) {
            self->_lastCommand = command;
            self->_sound = command & 255u;
            self->_cursor = 0;
        }
        float *out = buffers->mBuffers[0].mData;
        float gain = atomic_load(&self->_gain);
        float target = atomic_load(&self->_speed);
        if (self->_cursor == tail && target == 0 && self->_motor == 0) {
            memset(out, 0, sizeof(float) * frames);
            *silent = YES;
            return noErr;
        }
        for (unsigned i = 0; i < frames; i++) {
            float value = self->_cursor < tail ? self->_clips[self->_sound][self->_cursor++] : 0;
            if (target > 0 || self->_motor > 0) {
                self->_motor += (target - self->_motor) * .003f;
                if (self->_motor < .0001f && target == 0) self->_motor = 0;
                float p = self->_phase;
                // A little bearing friction keeps the motor from sounding like a pure tone.
                self->_seed = 1664525u * self->_seed + 1013904223u;
                float noise = ((self->_seed >> 8) / 8388608.f) - 1.f;
                self->_low += (noise - self->_low) * (.065f + .21f * self->_motor);
                self->_base += (self->_low - self->_base) * .045f;
                float friction = (self->_low - self->_base) * (.8f + .2f * sinf(p * .25f));
                float hum = .19f * sinf(p) + .09f * sinf(3*p) + .033f * sinf(7*p);
                value += (hum + 2.1f * friction) * .047f * sqrtf(self->_motor);
                p += 2 * M_PI * (110 + 325 * self->_motor) / sampleRate;
                self->_phase = p >= 8 * M_PI ? p - 8 * M_PI : p;
            }
            out[i] = value * gain;
        }
        *silent = NO;
        return noErr;
    };
}
@end
