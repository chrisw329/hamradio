/* RadioNNR: WDSP's neural noise reduction (NNR) as an rdsp_nr_engine.
 *
 * Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "radionnr.h"
#include "aether_wdsp.h"

#include <math.h>
#include <pthread.h>
#include <stdlib.h>

/* FFTW's planner is not thread-safe, and create_nnr and destroy_nnr plan and
   destroy transforms. Every create and destroy in the process holds this. */
static pthread_mutex_t nnr_lock = PTHREAD_MUTEX_INITIALIZER;

/* NNR's model slots: 0/1 speech, 2/3 CW (NNET_NSLOTS upstream). */
#define NNR_SLOTS 4

#define DEFAULT_STRENGTH 38.0f

/* Strength 0..100 maps linearly onto mask floor -10..-50 dB. NaN means the
   default; anything outside 0..100 is clamped. */
static double floor_db(float strength)
{
    if (isnan(strength)) strength = DEFAULT_STRENGTH;
    if (strength < 0.0f) strength = 0.0f;
    if (strength > 100.0f) strength = 100.0f;
    return -10.0 - 0.4 * (double)strength;
}

/* True when `slot` holds a usable model, leaving the block on it.
   setModel_nnr returns the slot it stays on when the requested one holds no
   model, and a new block starts on the lowest loaded slot, or on slot 0 when
   none is loaded. So setModel_nnr(nnr, 0) == 0 alone does not prove Standard
   is there. setModel_nnr only switches to a loaded slot: moving to any other
   loaded slot and back proves `slot` is loaded. Fails closed if no other slot
   is loaded (the vendored build carries all four). setModel_nnr only swaps
   pointers and resets state; it does not plan FFTs, so no lock is needed.
   (getNNRTrainingBand cannot tell: it also returns 0 for a loaded model that
   declares no training band, which is true of the built-in speech models.) */
static int slot_loaded(NNR nnr, int slot)
{
    if (setModel_nnr(nnr, slot) != slot) return 0;
    for (int k = 0; k < NNR_SLOTS; k++)
        if (k != slot && setModel_nnr(nnr, k) == k)
            return setModel_nnr(nnr, slot) == slot;
    return 0;
}

typedef struct {
    NNR nnr;
    /* Interleaved I,Q doubles (Q = 0). NNR requires in != out. */
    double in[2 * RDSP_BLOCK];
    double out[2 * RDSP_BLOCK];
} nnr_state;

static int nnr_latency_frames(void *st)
{
    return getDelay_nnr(((nnr_state *)st)->nnr);
}

static void nnr_set_strength(void *st, float strength)
{
    setMaskFloor_nnr(((nnr_state *)st)->nnr, floor_db(strength));
}

static void nnr_process(void *st, const float *in, float *out)
{
    nnr_state *s = st;
    for (int i = 0; i < RDSP_BLOCK; i++) {
        s->in[2 * i] = in[i];
        s->in[2 * i + 1] = 0.0;
    }
    xnnr(s->nnr, 0);
    for (int i = 0; i < RDSP_BLOCK; i++) out[i] = (float)s->out[2 * i];
}

static void nnr_reset(void *st)
{
    flush_nnr(((nnr_state *)st)->nnr);
}

static void nnr_destroy(void *st)
{
    nnr_state *s = st;
    pthread_mutex_lock(&nnr_lock);
    destroy_nnr(s->nnr);
    pthread_mutex_unlock(&nnr_lock);
    free(s);
}

rdsp_nr_engine *rdsp_nnr_create(int model)
{
    if (model != RDSP_NNR_STANDARD && model != RDSP_NNR_PREMIUM) return NULL;

    rdsp_nr_engine *e = malloc(sizeof *e);
    nnr_state *s = calloc(1, sizeof *s);
    if (!e || !s) {
        free(e);
        free(s);
        return NULL;
    }

    pthread_mutex_lock(&nnr_lock);
    s->nnr = create_nnr(1, 0, RDSP_BLOCK, s->in, s->out, RDSP_RATE, floor_db(DEFAULT_STRENGTH), 1);
    pthread_mutex_unlock(&nnr_lock);
    if (!s->nnr) {
        free(e);
        free(s);
        return NULL;
    }
    if (!slot_loaded(s->nnr, model)) {
        nnr_destroy(s);   /* destroys under nnr_lock and frees s, so only e remains */
        free(e);
        return NULL;
    }

    *e = (rdsp_nr_engine){
        .state = s,
        .latency_frames = nnr_latency_frames,
        .set_strength = nnr_set_strength,
        .process = nnr_process,
        .reset = nnr_reset,
        .destroy = nnr_destroy,
    };
    return e;
}
