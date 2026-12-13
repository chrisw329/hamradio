/* Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "radiodsp.h"
#include <math.h>

/* RBJ Audio EQ Cookbook coefficients, normalised by a0. Direct form II transposed. */

static const double kPi = 3.14159265358979323846;
static const float kButterQ1 = 0.54119610f;
static const float kButterQ2 = 1.30656296f;

static void rbj(rdsp_biquad *f, int kind, float hz, float q)
{
    if (!(hz < 0.45f * RDSP_RATE)) hz = 0.45f * RDSP_RATE;
    if (!(hz > 1.0f)) hz = 1.0f;
    if (!(q > 0.05f)) q = 0.05f;

    double w0 = 2.0 * kPi * (double)hz / RDSP_RATE;
    double c = cos(w0);
    double alpha = sin(w0) / (2.0 * (double)q);
    double b0, b1, b2;
    switch (kind) {
    case 0:  /* high-pass */
        b0 = (1.0 + c) / 2.0; b1 = -(1.0 + c); b2 = b0; break;
    case 1:  /* low-pass */
        b0 = (1.0 - c) / 2.0; b1 = 1.0 - c; b2 = b0; break;
    default: /* notch */
        b0 = 1.0; b1 = -2.0 * c; b2 = 1.0; break;
    }
    double a0 = 1.0 + alpha;
    f->b0 = (float)(b0 / a0);
    f->b1 = (float)(b1 / a0);
    f->b2 = (float)(b2 / a0);
    f->a1 = (float)((-2.0 * c) / a0);
    f->a2 = (float)((1.0 - alpha) / a0);
}

void rdsp_biquad_set_highpass(rdsp_biquad *f, float hz, float q) { rbj(f, 0, hz, q); }
void rdsp_biquad_set_lowpass (rdsp_biquad *f, float hz, float q) { rbj(f, 1, hz, q); }
void rdsp_biquad_set_notch   (rdsp_biquad *f, float hz, float q) { rbj(f, 2, hz, q); }

void rdsp_biquad_reset(rdsp_biquad *f) { f->z1 = 0.0f; f->z2 = 0.0f; }

void rdsp_biquad_process(rdsp_biquad *f, float *io, int frames)
{
    float z1 = f->z1, z2 = f->z2;
    for (int i = 0; i < frames; i++) {
        float x = io[i];
        float y = f->b0 * x + z1;
        z1 = f->b1 * x - f->a1 * y + z2;
        z2 = f->b2 * x - f->a2 * y;
        io[i] = y;
    }
    f->z1 = z1; f->z2 = z2;
}

void rdsp_bandpass_set(rdsp_bandpass *f, float low_hz, float high_hz)
{
    if (!(low_hz > 20.0f)) low_hz = 20.0f;
    if (low_hz > 10000.0f) low_hz = 10000.0f;
    if (!(high_hz > low_hz + 50.0f)) high_hz = low_hz + 50.0f;
    if (high_hz > 20000.0f) high_hz = 20000.0f;

    rdsp_biquad_set_highpass(&f->hp[0], low_hz, kButterQ1);
    rdsp_biquad_set_highpass(&f->hp[1], low_hz, kButterQ2);
    rdsp_biquad_set_lowpass (&f->lp[0], high_hz, kButterQ1);
    rdsp_biquad_set_lowpass (&f->lp[1], high_hz, kButterQ2);
}

void rdsp_bandpass_reset(rdsp_bandpass *f)
{
    for (int i = 0; i < 2; i++) { rdsp_biquad_reset(&f->hp[i]); rdsp_biquad_reset(&f->lp[i]); }
}

void rdsp_bandpass_process(rdsp_bandpass *f, float *io, int frames)
{
    for (int i = 0; i < 2; i++) rdsp_biquad_process(&f->hp[i], io, frames);
    for (int i = 0; i < 2; i++) rdsp_biquad_process(&f->lp[i], io, frames);
}
