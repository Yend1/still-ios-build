#include "RainSynthesis.h"
#include <math.h>

static float nextUnit(StillRainChannel *channel) {
    channel->random = channel->random * UINT64_C(2862933555777941757) + UINT64_C(3037000493);
    return (float)(channel->random >> 40) * (1.0f / 16777216.0f);
}

static float nextSample(StillRainChannel *channel) {
    if (channel->untilLevelChange == 0) {
        channel->levelTarget = 0.85f + nextUnit(channel) * 0.30f;
        channel->untilLevelChange = (uint32_t)(StillRainSampleRate * (0.65f + nextUnit(channel) * 2.0f));
    }
    --channel->untilLevelChange;
    channel->level += (channel->levelTarget - channel->level) * 0.00005f;

    const float noise = 2.0f * nextUnit(channel) - 1.0f;
    channel->hiss += (noise - channel->hiss) * 0.22f;
    channel->body += (noise - channel->body) * 0.024f;

    if (channel->untilDrop == 0) {
        channel->untilDrop = (uint32_t)(StillRainSampleRate * (0.075f + nextUnit(channel) * 0.25f));
        const float angle = 0.075f + nextUnit(channel) * 0.19f;
        const float decay = 0.992f + nextUnit(channel) * 0.005f;
        const float amplitude = 0.018f + nextUnit(channel) * 0.024f;
        // The damped oscillator starts at zero and decays before the next drop.
        channel->dropPrevious = -amplitude * sinf(angle) / decay;
        channel->dropCurrent = 0.0f;
        channel->dropFeedback = 2.0f * decay * cosf(angle);
        channel->dropDamping = decay * decay;
    }
    --channel->untilDrop;
    const float drop = channel->dropCurrent;
    channel->dropCurrent = channel->dropFeedback * drop - channel->dropDamping * channel->dropPrevious;
    channel->dropPrevious = drop;
    if (fabsf(channel->dropCurrent) < 1e-12f && fabsf(drop) < 1e-12f) {
        channel->dropCurrent = channel->dropPrevious = 0.0f;
    }

    return channel->level * (0.18f * channel->hiss + 0.32f * channel->body) + drop;
}

void StillRainInitialize(StillRainState *state, uint64_t seed) {
    *state = (StillRainState){
        .left = {.random = seed, .level = 1.0f, .untilDrop = StillRainSampleRate / 10},
        .right = {.random = seed ^ UINT64_C(0x9E3779B97F4A7C15), .level = 1.0f, .untilDrop = StillRainSampleRate / 7}
    };
}

void StillRainRender(StillRainState *state, float *left, float *right, size_t frameCount) {
    for (size_t frame = 0; frame < frameCount; ++frame) {
        const float fade = state->fade;
        left[frame] = fade * nextSample(&state->left);
        right[frame] = fade * nextSample(&state->right);
        if (fade < 1.0f) state->fade = fminf(1.0f, fade + 1.0f / (StillRainSampleRate * 0.20f));
    }
}
