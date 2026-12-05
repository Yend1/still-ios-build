#pragma once
#include <math.h>
#include <stdint.h>

// Fixed-rate mono contact noise. Keep all filter history on the render thread.
typedef struct {
    uint32_t noise;
    float grain, smooth, envelope, brightness;
    unsigned remaining;
} FountainFriction;

static inline float FountainSample(FountainFriction *s, float level, float color) {
    if (s->remaining) s->remaining--;
    else level = 0;
    s->envelope += (level - s->envelope) * (level > s->envelope ? 0.007f : 0.003f);
    if (s->envelope < 0.000001f && level == 0) { s->envelope = 0; return 0; }
    s->brightness += 0.004f * (color - s->brightness);
    s->noise ^= s->noise << 13;
    s->noise ^= s->noise >> 17;
    s->noise ^= s->noise << 5;
    float surface = (s->noise >> 8) * (2.0f / 16777216.0f) - 1.0f;
    s->grain += (0.10f + 0.35f * s->brightness) * (surface - s->grain);
    s->smooth += 0.055f * (s->grain - s->smooth);
    return (s->grain - s->smooth) * s->envelope;
}
