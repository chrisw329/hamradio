/* Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "radiodsp.h"
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

/* ---- Settings hand-off ---------------------------------------------------
   NSLOTS preallocated rdsp_params slots. At every moment each slot has
   exactly one owner:
     - the worker ("front": the copy it reads at block start),
     - the shared cell `mid` (the latest published copy, or a stale one the
       worker handed back),
     - one writer (claimed from `free_mask`, being filled), or
     - nobody (its bit is set in `free_mask`).
   Ownership moves only through atomic exchange / compare-exchange
   (seq_cst, so each transfer also carries the slot's contents), and
   a slot's bytes are only touched by its current owner, so the worker can
   never read a slot a writer is writing: no torn reads.

   Writer: claim a free slot (CAS on free_mask), copy the params in, then
   exchange it into `mid` with the DIRTY bit; whatever slot came out of `mid`
   goes back to free_mask.
   Worker: at block start, if `mid` is DIRTY, exchange its own front slot
   (clean) into `mid` and take the dirty one as the new front.

   The worker never loops or waits (one load, at most one exchange). Writers
   only loop if another thread changed free_mask under them, or if all
   NSLOTS - 2 writer slots are held by other writers mid-copy (seven
   simultaneous set_params calls); each of those finishes in a few dozen
   instructions without waiting on anyone, so some writer always makes
   progress (lock-free, not wait-free, among writers). */

/* ---- Engine hand-off -----------------------------------------------------
   Two atomic pointer slots, each moving one heap engine between the control
   thread and the worker:
     - `pending`: the control thread exchanges an engine in (getting back any
       earlier one the worker never took); the worker exchanges it out to NULL.
     - `retired`: the worker stores the engine it swapped out; the control
       thread exchanges it out to NULL and frees it.
   Only the worker makes `pending` NULL and only the worker makes `retired`
   non-NULL, and it takes from `pending` only while `retired` is NULL, so at
   most one swapped-out engine waits and the store into `retired` at the end
   of the block never overwrites one. Exchanges and stores are seq_cst, so
   each transfer also carries the engine's contents and everything the
   previous owner did to its state.
   The worker never loops or waits here either: two loads and at most one
   exchange at block start, one store at block end. It never frees an engine.

   Reset requests (`reset_req`) are a flag: any thread sets it, the worker
   clears it with one exchange at block start. */

#define NSLOTS 9u
#define DIRTY  0x100u
#define SLOT_MASK 0xFFu

#define DELAY_LEN (RDSP_MAX_DELAY + RDSP_BLOCK)   /* write-then-read needs D + block */
#define NOTCH_Q 30.0f
#define TINY_IN 1e-30f
#define TINY_STATE 1e-20f
#define MAX_IN 1000.0f      /* +60 dBFS; keeps filter state finite */

enum { PATH_NONE = -1, PATH_DRY, PATH_NR, PATH_COMPARE };

struct rdsp_chain {
    rdsp_params slot[NSLOTS];
    atomic_uint mid;         /* slot index | DIRTY */
    atomic_uint free_mask;   /* bit i set = slot i free for a writer */
    unsigned front;          /* worker-owned slot index */

    atomic_int latency_pub;  /* published for rdsp_chain_latency_frames */

    _Atomic(rdsp_nr_engine *) pending;   /* offered, not yet taken by the worker */
    _Atomic(rdsp_nr_engine *) retired;   /* swapped out by the worker, not yet taken */
    atomic_bool reset_req;               /* rdsp_chain_reset_audio */
    rdsp_nr_engine *last_offered;        /* control thread only (offer); never the worker */

    /* Worker-only state below. */
    rdsp_params cur;         /* sanitised active params */
    float in_gain, out_gain;
    rdsp_crash_limiter crash;
    rdsp_bandpass bp;
    rdsp_biquad notch;
    rdsp_out_limiter out_lim;

    rdsp_nr_engine *nr;      /* installed engine, or NULL */
    int nr_latency;          /* clamped, read once on install */

    int prev_path;           /* path of the previous block's output; PATH_NONE before the first */
    int prev_delay;          /* its compare delay */

    float *delay;            /* DELAY_LEN frames */
    int delay_pos;           /* next write index */

    float x[RDSP_BLOCK];     /* sanitised, input-gained block */
    float a[RDSP_BLOCK];     /* dry: processed path before noise reduction */
    float b[RDSP_BLOCK];     /* installed engine's output */
    float b_old[RDSP_BLOCK]; /* previous engine's output, during a fade */
    float cmp[RDSP_BLOCK];   /* compare path at the current delay */
    float cmp_old[RDSP_BLOCK]; /* compare path at the previous delay, during a fade */
};

/* Field-by-field copy for the shared slots. A struct assignment compiles to a
   memcpy call, and the ThreadSanitizer runtime shipped with Xcode did not
   report races on memcpy ranges when tested; plain field accesses keep the
   hand-off visible to `swift test --sanitize=thread`. */
static void copy_params(rdsp_params *d, const rdsp_params *s)
{
    d->input_gain_db = s->input_gain_db;
    d->crash_limiter_on = s->crash_limiter_on;
    d->bandpass_on = s->bandpass_on;
    d->bandpass_low_hz = s->bandpass_low_hz;
    d->bandpass_high_hz = s->bandpass_high_hz;
    d->notch_on = s->notch_on;
    d->notch_hz = s->notch_hz;
    d->nr_on = s->nr_on;
    d->nr_strength = s->nr_strength;
    d->output_gain_db = s->output_gain_db;
    d->compare = s->compare;
}

rdsp_params rdsp_params_default(void)
{
    rdsp_params p;
    p.input_gain_db = 0.0f;
    p.crash_limiter_on = 1;
    p.bandpass_on = 1;
    p.bandpass_low_hz = 300.0f;
    p.bandpass_high_hz = 2700.0f;
    p.notch_on = 0;
    p.notch_hz = 1000.0f;
    p.nr_on = 0;
    p.nr_strength = 38.0f;
    p.output_gain_db = 0.0f;
    p.compare = 0;
    return p;
}

static float clampf(float v, float lo, float hi, float if_nan)
{
    if (v != v) return if_nan;
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static rdsp_params sanitise(const rdsp_params *in)
{
    rdsp_params d = rdsp_params_default(), p;
    copy_params(&p, in);
    p.input_gain_db = clampf(p.input_gain_db, -24.0f, 24.0f, d.input_gain_db);
    p.output_gain_db = clampf(p.output_gain_db, -60.0f, 12.0f, d.output_gain_db);
    p.nr_strength = clampf(p.nr_strength, 0.0f, 100.0f, d.nr_strength);
    p.bandpass_low_hz = clampf(p.bandpass_low_hz, 20.0f, 20000.0f, d.bandpass_low_hz);
    p.bandpass_high_hz = clampf(p.bandpass_high_hz, 20.0f, 20000.0f, d.bandpass_high_hz);
    p.notch_hz = clampf(p.notch_hz, 20.0f, 20000.0f, d.notch_hz);
    p.crash_limiter_on = p.crash_limiter_on != 0;
    p.bandpass_on = p.bandpass_on != 0;
    p.notch_on = p.notch_on != 0;
    p.nr_on = p.nr_on != 0;
    p.compare = p.compare != 0;
    return p;
}

/* 0 dB is exactly 1.0f so the gain stage can be skipped bit-exactly. */
static float db_to_lin(float db) { return db == 0.0f ? 1.0f : powf(10.0f, db / 20.0f); }

/* An engine without process counts as no engine. */
static int nr_active(const rdsp_chain *c) { return c->nr && c->nr->process; }

/* Apply new sanitised params on the worker. `first` forces everything. */
static void apply(rdsp_chain *c, const rdsp_params *n, int first)
{
    rdsp_params *o = &c->cur;
    if (first || n->input_gain_db != o->input_gain_db) c->in_gain = db_to_lin(n->input_gain_db);
    if (first || n->output_gain_db != o->output_gain_db) c->out_gain = db_to_lin(n->output_gain_db);

    if (first || n->bandpass_low_hz != o->bandpass_low_hz || n->bandpass_high_hz != o->bandpass_high_hz)
        rdsp_bandpass_set(&c->bp, n->bandpass_low_hz, n->bandpass_high_hz);   /* state kept */
    if (first || n->notch_hz != o->notch_hz)
        rdsp_biquad_set_notch(&c->notch, n->notch_hz, NOTCH_Q);              /* state kept */

    /* A stage switched back on starts from clean state rather than whatever
       was left in it when it was switched off. */
    if (!first) {
        if (n->crash_limiter_on && !o->crash_limiter_on) rdsp_crash_limiter_init(&c->crash, 12.0f);
        if (n->bandpass_on && !o->bandpass_on) rdsp_bandpass_reset(&c->bp);
        if (n->notch_on && !o->notch_on) rdsp_biquad_reset(&c->notch);
        if (n->nr_on && !o->nr_on && nr_active(c) && c->nr->reset) c->nr->reset(c->nr->state);
        if (n->nr_strength != o->nr_strength && nr_active(c) && c->nr->set_strength)
            c->nr->set_strength(c->nr->state, n->nr_strength);
    }
    *o = *n;
}

static int current_latency(const rdsp_chain *c)
{
    return (c->cur.nr_on && nr_active(c)) ? c->nr_latency : 0;
}

rdsp_chain *rdsp_chain_create(void)
{
    rdsp_chain *c = calloc(1, sizeof *c);
    if (!c) return NULL;
    c->delay = calloc(DELAY_LEN, sizeof(float));
    if (!c->delay) { free(c); return NULL; }

    rdsp_params d = rdsp_params_default();
    for (unsigned i = 0; i < NSLOTS; i++) c->slot[i] = d;
    c->front = 0;
    atomic_init(&c->mid, 1u);                                   /* clean */
    atomic_init(&c->free_mask, ((1u << NSLOTS) - 1u) & ~3u);    /* slots 2.. free */
    atomic_init(&c->latency_pub, 0);
    atomic_init(&c->pending, NULL);
    atomic_init(&c->retired, NULL);
    atomic_init(&c->reset_req, false);
    c->prev_path = PATH_NONE;

    rdsp_crash_limiter_init(&c->crash, 12.0f);
    rdsp_out_limiter_init(&c->out_lim, -1.0f, 100.0f);
    rdsp_bandpass_reset(&c->bp);
    rdsp_biquad_reset(&c->notch);
    apply(c, &d, 1);
    return c;
}

void rdsp_nr_engine_free(rdsp_nr_engine *e)
{
    if (!e) return;
    if (e->destroy) e->destroy(e->state);
    free(e);
}

void rdsp_chain_destroy(rdsp_chain *c)
{
    if (!c) return;
    rdsp_nr_engine *p = atomic_load(&c->pending);
    if (p != c->nr) rdsp_nr_engine_free(p);    /* second line of defence: installed engine pending again */
    rdsp_nr_engine_free(atomic_load(&c->retired));
    rdsp_nr_engine_free(c->nr);
    free(c->delay);
    free(c);
}

void rdsp_chain_set_params(rdsp_chain *c, const rdsp_params *p)
{
    unsigned m = atomic_load(&c->free_mask), i;
    for (;;) {
        if (m == 0) { m = atomic_load(&c->free_mask); continue; }
        for (i = 0; !(m & (1u << i)); i++) { }
        if (atomic_compare_exchange_weak(&c->free_mask, &m, m & ~(1u << i))) break;
    }
    copy_params(&c->slot[i], p);
    unsigned old = atomic_exchange(&c->mid, i | DIRTY);
    atomic_fetch_or(&c->free_mask, 1u << (old & SLOT_MASK));
}

/* Re-offering the last offered engine is a no-op. Offering any other engine
   that is currently installed or pending is unsupported: callers only ever
   offer freshly created engines. last_offered is never freed while the
   chain lives (an engine is displaced or retired only by a later offer), so
   the pointer comparison cannot match a reused address. */
rdsp_nr_engine *rdsp_chain_offer_nr_engine(rdsp_chain *c, rdsp_nr_engine *e)
{
    if (e == c->last_offered) return NULL;
    c->last_offered = e;
    return atomic_exchange(&c->pending, e);
}

rdsp_nr_engine *rdsp_chain_take_retired_nr_engine(rdsp_chain *c)
{
    return atomic_exchange(&c->retired, NULL);
}

void rdsp_chain_reset_audio(rdsp_chain *c)
{
    atomic_store(&c->reset_req, true);
}

int rdsp_chain_latency_frames(const rdsp_chain *c)
{
    return atomic_load(&((rdsp_chain *)c)->latency_pub);
}

/* Flush tiny filter state to 0 (no subnormals after silence) and recover
   from non-finite state. */
static void tidy_biquad(rdsp_biquad *f)
{
    if (!isfinite(f->z1) || !isfinite(f->z2)) { rdsp_biquad_reset(f); return; }
    if (fabsf(f->z1) < TINY_STATE) f->z1 = 0.0f;
    if (fabsf(f->z2) < TINY_STATE) f->z2 = 0.0f;
}

/* Worker, at block start: take an offered engine if there is one and the
   retired slot is free. Returns the engine it displaced from installation
   (possibly NULL) and sets *swapped, or returns NULL with *swapped = 0. The
   displaced engine stays the caller's until it is stored into `retired`. */
static rdsp_nr_engine *take_offer(rdsp_chain *c, int *swapped)
{
    *swapped = 0;
    /* Relaxed peek as a hint; only this thread makes `pending` NULL, so if
       it saw an engine the exchange gets one. */
    if (!atomic_load_explicit(&c->pending, memory_order_relaxed)) return NULL;
    if (atomic_load(&c->retired)) return NULL;          /* previous one not collected yet */
    rdsp_nr_engine *e = atomic_exchange(&c->pending, NULL);
    if (e == c->nr) return NULL;                        /* re-offer of the installed engine (second line of defence) */

    rdsp_nr_engine *outgoing = c->nr;
    c->nr = e;
    c->nr_latency = 0;
    if (nr_active(c)) {
        int lat = e->latency_frames ? e->latency_frames(e->state) : 0;
        if (lat < 0) lat = 0;
        if (lat > RDSP_MAX_DELAY) lat = RDSP_MAX_DELAY;
        c->nr_latency = lat;
        if (e->set_strength) e->set_strength(e->state, c->cur.nr_strength);
        if (e->reset) e->reset(e->state);
    }
    *swapped = 1;
    return outgoing;
}

/* Also forgets the previous block's path: its history is gone, so the next
   block does not fade from it (nor run an outgoing engine for that fade). */
static void reset_audio(rdsp_chain *c)
{
    c->prev_path = PATH_NONE;
    memset(c->delay, 0, DELAY_LEN * sizeof(float));
    c->delay_pos = 0;
    if (nr_active(c) && c->nr->reset) c->nr->reset(c->nr->state);
    rdsp_crash_limiter_init(&c->crash, 12.0f);
    rdsp_bandpass_reset(&c->bp);
    rdsp_biquad_reset(&c->notch);
    rdsp_out_limiter_init(&c->out_lim, -1.0f, 100.0f);
}

/* Runs engine e on the dry block into dst; non-finite output becomes 0
   (last line of defence against a bad engine). */
static void run_engine(rdsp_chain *c, rdsp_nr_engine *e, float *dst)
{
    e->process(e->state, c->a, dst);
    for (int i = 0; i < RDSP_BLOCK; i++)
        if (!isfinite(dst[i])) dst[i] = 0.0f;
}

/* Compare path: the block written d frames before the current one. */
static void read_delayed(const rdsp_chain *c, int d, float *dst)
{
    int r = c->delay_pos - RDSP_BLOCK - d;
    if (r < 0) r += DELAY_LEN;
    for (int i = 0; i < RDSP_BLOCK; i++) {
        dst[i] = c->delay[r];
        if (++r == DELAY_LEN) r = 0;
    }
}

void rdsp_chain_process(rdsp_chain *c, const float *in, float *out)
{
    /* Pick up the latest settings. The relaxed peek is only a hint; the
       exchange that follows is what transfers ownership and contents. Only
       this thread clears DIRTY, so if the peek saw it the exchange gets a
       dirty slot. */
    int changed = 0;
    if (atomic_load_explicit(&c->mid, memory_order_relaxed) & DIRTY) {
        unsigned got = atomic_exchange(&c->mid, c->front);
        c->front = got & SLOT_MASK;
        rdsp_params n = sanitise(&c->slot[c->front]);
        apply(c, &n, 0);
        changed = 1;
    }
    /* Then the engine, so a new one is set up with the new strength. The
       outgoing one is retired only at the end of this block. */
    int swapped;
    rdsp_nr_engine *outgoing = take_offer(c, &swapped);
    if (changed || swapped) atomic_store(&c->latency_pub, current_latency(c));
    if (atomic_load_explicit(&c->reset_req, memory_order_relaxed) && atomic_exchange(&c->reset_req, false))
        reset_audio(c);

    const int N = RDSP_BLOCK;
    float *x = c->x, *a = c->a;

    /* Sanitise and input gain (shared by both paths). */
    for (int i = 0; i < N; i++) {
        float v = in[i];
        if (!isfinite(v) || fabsf(v) < TINY_IN) v = 0.0f;
        else if (v > MAX_IN) v = MAX_IN;
        else if (v < -MAX_IN) v = -MAX_IN;
        x[i] = v;
    }
    if (c->in_gain != 1.0f)
        for (int i = 0; i < N; i++) x[i] *= c->in_gain;

    /* Compare path's delay line is fed every block. */
    for (int i = 0; i < N; i++) {
        c->delay[c->delay_pos] = x[i];
        if (++c->delay_pos == DELAY_LEN) c->delay_pos = 0;
    }

    /* Dry path (runs in compare too). */
    memcpy(a, x, sizeof c->a);
    if (c->cur.crash_limiter_on) rdsp_crash_limiter_process(&c->crash, a, N);
    if (c->cur.bandpass_on) {
        rdsp_bandpass_process(&c->bp, a, N);
        for (int k = 0; k < 2; k++) { tidy_biquad(&c->bp.hp[k]); tidy_biquad(&c->bp.lp[k]); }
    }
    if (c->cur.notch_on) {
        rdsp_biquad_process(&c->notch, a, N);
        tidy_biquad(&c->notch);
    }
    for (int i = 0; i < N; i++)
        if (!isfinite(a[i])) a[i] = 0.0f;

    /* Which path is heard, and did it change since the previous block? An
       engine swap while noise reduction is heard, or a new compare delay
       while compare is held, counts as a change. The first block has no
       previous output to match. */
    int nr_on = c->cur.nr_on && nr_active(c);
    int path = c->cur.compare ? PATH_COMPARE : nr_on ? PATH_NR : PATH_DRY;
    int d = current_latency(c);
    int prev = c->prev_path;
    int fade = prev != PATH_NONE &&
               (prev != path || (path == PATH_NR && swapped) || (path == PATH_COMPARE && d != c->prev_delay));

    /* Noise reduction keeps running in compare, so it stays settled. When
       the previous block was noise reduction, the engine that produced it
       runs once more for the fade: the outgoing one first on a swap, or the
       installed one a last time when noise reduction was just turned off. */
    rdsp_nr_engine *prev_engine = swapped ? outgoing : c->nr;
    int old_from_b = fade && prev == PATH_NR && prev_engine == c->nr && nr_on;
    if (fade && prev == PATH_NR && !old_from_b && prev_engine && prev_engine->process)
        run_engine(c, prev_engine, c->b_old);
    if (nr_on) run_engine(c, c->nr, c->b);

    const float *now = path == PATH_NR ? c->b : path == PATH_DRY ? a : c->cmp;
    if (path == PATH_COMPARE) read_delayed(c, d, c->cmp);

    if (fade) {
        const float *then;
        if (prev == PATH_DRY) then = a;
        else if (prev == PATH_NR) then = old_from_b ? c->b : c->b_old;
        else { read_delayed(c, c->prev_delay, c->cmp_old); then = c->cmp_old; }
        for (int i = 0; i < N; i++) {
            float w = (float)(i + 1) / (float)N;
            out[i] = then[i] * (1.0f - w) + now[i] * w;
        }
    } else {
        memcpy(out, now, sizeof c->a);
    }

    if (c->out_gain != 1.0f)
        for (int i = 0; i < N; i++) out[i] *= c->out_gain;
    rdsp_out_limiter_process(&c->out_lim, out, N);

    c->prev_path = path;
    c->prev_delay = d;
    if (outgoing) atomic_store(&c->retired, outgoing);   /* after its last use */
}
