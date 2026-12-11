#include "radiodsp.h"
#include <math.h>

#define CRASH_RMS_FLOOR 1e-4f /* -80 dBFS */

void rdsp_crash_limiter_init(rdsp_crash_limiter *l, float over_db, float track_seconds)
{
    l->over_lin = powf(10.0f, over_db / 20.0f);
    l->track_coeff = 1.0f - expf(-1.0f / (track_seconds * (float)RDSP_RATE));
    l->mean_sq = 0.0f;
    l->primed = 0;
}

void rdsp_crash_limiter_process(rdsp_crash_limiter *l, float *io, int frames)
{
    if (frames <= 0) return;
    if (!l->primed) {
        double sum = 0.0;
        for (int i = 0; i < frames; i++) sum += (double)io[i] * io[i];
        l->mean_sq = (float)(sum / frames);
        l->primed = 1;
    }
    const float floor_sq = CRASH_RMS_FLOOR * CRASH_RMS_FLOOR;
    for (int i = 0; i < frames; i++) {
        float ms = l->mean_sq > floor_sq ? l->mean_sq : floor_sq;
        float thr = sqrtf(ms) * l->over_lin;
        float x = io[i];
        if (x > thr) x = thr;
        else if (x < -thr) x = -thr;
        io[i] = x;
        l->mean_sq += l->track_coeff * (x * x - l->mean_sq);
    }
}

void rdsp_out_limiter_init(rdsp_out_limiter *l, float ceiling_db, float release_ms)
{
    l->ceiling_lin = powf(10.0f, ceiling_db / 20.0f);
    l->gain = 1.0f;
    l->release_coeff = 1.0f - expf(-1.0f / (release_ms * 0.001f * (float)RDSP_RATE));
}

void rdsp_out_limiter_process(rdsp_out_limiter *l, float *io, int frames)
{
    float g = l->gain;
    for (int i = 0; i < frames; i++) {
        float x = io[i];
        float a = fabsf(x);
        if (a * g > l->ceiling_lin) {
            g = l->ceiling_lin / a;
        } else if (g < 1.0f) {
            g += (1.0f - g) * l->release_coeff;
            if (g > 0.999999f) g = 1.0f;
        }
        io[i] = x * g;
    }
    l->gain = g;
}
