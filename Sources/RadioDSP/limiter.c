/* Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "radiodsp.h"
#include <math.h>

#define CRASH_RMS_FLOOR 1e-4f /* -80 dBFS */

void rdsp_crash_limiter_init(rdsp_crash_limiter *l, float over_db)
{
    l->over_lin = powf(10.0f, over_db / 20.0f);
    for (int i = 0; i < RDSP_CRASH_WINDOW_BLOCKS; i++) l->block_ms[i] = 0.0f;
    l->next = 0;
    l->count = 0;
}

void rdsp_crash_limiter_process(rdsp_crash_limiter *l, float *io, int frames)
{
    if (frames <= 0) return;
    double sum = 0.0;
    for (int i = 0; i < frames; i++) sum += (double)io[i] * io[i];
    l->block_ms[l->next] = (float)(sum / frames);
    l->next = (l->next + 1) % RDSP_CRASH_WINDOW_BLOCKS;
    if (l->count < RDSP_CRASH_WINDOW_BLOCKS) l->count++;

    /* median of the valid entries: insertion sort on a stack copy */
    float s[RDSP_CRASH_WINDOW_BLOCKS];
    int n = l->count;
    for (int i = 0; i < n; i++) {
        float v = l->block_ms[i];  /* valid entries are indices 0..n-1 until the ring wraps */
        int j = i;
        while (j > 0 && s[j - 1] > v) { s[j] = s[j - 1]; j--; }
        s[j] = v;
    }
    float ms = s[n / 2];
    const float floor_sq = CRASH_RMS_FLOOR * CRASH_RMS_FLOOR;
    if (!(ms > floor_sq)) ms = floor_sq;
    float thr = sqrtf(ms) * l->over_lin;
    for (int i = 0; i < frames; i++) {
        float x = io[i];
        if (x > thr) x = thr;
        else if (x < -thr) x = -thr;
        io[i] = x;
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
            /* Geometric release toward 1.0. Once the step is below one float
               step near 1.0 it would stall short of 1.0, so always advance by
               at least one ulp: g then reaches exactly 1.0 (bit-exact). */
            float ng = 1.0f - (1.0f - g) * (1.0f - l->release_coeff);
            float up = nextafterf(g, 2.0f);
            g = ng > up ? ng : up;
            if (g > 1.0f) g = 1.0f;
        }
        io[i] = x * g;
    }
    l->gain = g;
}
