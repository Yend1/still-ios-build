#ifndef STILL_RAIN_SYNTHESIS_H
#define STILL_RAIN_SYNTHESIS_H

#include <stddef.h>
#include <stdint.h>

enum { StillRainSampleRate = 44100 };

typedef struct {
    uint64_t random;
    float hiss, body;
    float level, levelTarget;
    uint32_t untilLevelChange, untilDrop;
    float dropPrevious, dropCurrent, dropFeedback, dropDamping;
} StillRainChannel;

typedef struct {
    StillRainChannel left, right;
    float fade;
} StillRainState;

void StillRainInitialize(StillRainState *state, uint64_t seed);
void StillRainRender(StillRainState *state, float *left, float *right, size_t frameCount);

#endif
