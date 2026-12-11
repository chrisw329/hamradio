#include "radiodsp.h"
#include <math.h>
#include <stdatomic.h>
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

#define NSLOTS 9u
#define DIRTY  0x100u
#define SLOT_MASK 0xFFu

#define DELAY_LEN (RDSP_MAX_DELAY + RDSP_BLOCK)   /* write-then-read needs D + block */
#define NOTCH_Q 30.0f
#define TINY_IN 1e-30f
#define TINY_STATE 1e-20f
#define MAX_IN 1000.0f      /* +60 dBFS; keeps filter state finite */

struct rdsp_chain {
    rdsp_params slot[NSLOTS];
    atomic_uint mid;         /* slot index | DIRTY */
    atomic_uint free_mask;   /* bit i set = slot i free for a writer */
    unsigned front;          /* worker-owned slot index */

    atomic_int latency_pub;  /* published for rdsp_chain_latency_frames */

    /* Worker-only state below. */
    rdsp_params cur;         /* sanitised active params */
    float in_gain, out_gain;
    rdsp_crash_limiter crash;
    rdsp_bandpass bp;
    rdsp_biquad notch;
    rdsp_out_limiter out_lim;

    rdsp_nr_engine nr;
    int nr_installed;        /* nr.process != NULL */
    int nr_latency;          /* clamped, read once on install */

    float *delay;            /* DELAY_LEN frames */
    int delay_pos;           /* next write index */

    float x[RDSP_BLOCK];     /* sanitised, input-gained block */
    float a[RDSP_BLOCK];     /* processed path */
    float b[RDSP_BLOCK];     /* engine output */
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
        if (n->nr_on && !o->nr_on && c->nr_installed && c->nr.reset) c->nr.reset(c->nr.state);
        if (n->nr_strength != o->nr_strength && c->nr_installed && c->nr.set_strength)
            c->nr.set_strength(c->nr.state, n->nr_strength);
    }
    *o = *n;
}

static int current_latency(const rdsp_chain *c)
{
    return (c->cur.nr_on && c->nr_installed) ? c->nr_latency : 0;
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

    rdsp_crash_limiter_init(&c->crash, 12.0f);
    rdsp_out_limiter_init(&c->out_lim, -1.0f, 100.0f);
    rdsp_bandpass_reset(&c->bp);
    rdsp_biquad_reset(&c->notch);
    apply(c, &d, 1);
    return c;
}

static void drop_engine(rdsp_chain *c)
{
    if (c->nr.destroy) c->nr.destroy(c->nr.state);
    memset(&c->nr, 0, sizeof c->nr);
    c->nr_installed = 0;
    c->nr_latency = 0;
}

void rdsp_chain_destroy(rdsp_chain *c)
{
    if (!c) return;
    drop_engine(c);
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

void rdsp_chain_set_nr_engine(rdsp_chain *c, const rdsp_nr_engine *e)
{
    drop_engine(c);
    if (e) {
        c->nr = *e;
        c->nr_installed = c->nr.process != NULL;
        if (c->nr_installed) {
            int lat = c->nr.latency_frames ? c->nr.latency_frames(c->nr.state) : 0;
            if (lat < 0) lat = 0;
            if (lat > RDSP_MAX_DELAY) lat = RDSP_MAX_DELAY;
            c->nr_latency = lat;
            if (c->nr.set_strength) c->nr.set_strength(c->nr.state, c->cur.nr_strength);
        }
    }
    atomic_store(&c->latency_pub, current_latency(c));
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

void rdsp_chain_process(rdsp_chain *c, const float *in, float *out)
{
    /* Pick up the latest settings. The relaxed peek is only a hint; the
       exchange that follows is what transfers ownership and contents. Only
       this thread clears DIRTY, so if the peek saw it the exchange gets a
       dirty slot. */
    if (atomic_load_explicit(&c->mid, memory_order_relaxed) & DIRTY) {
        unsigned got = atomic_exchange(&c->mid, c->front);
        c->front = got & SLOT_MASK;
        rdsp_params n = sanitise(&c->slot[c->front]);
        apply(c, &n, 0);
        atomic_store(&c->latency_pub, current_latency(c));
    }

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

    /* Processed path (runs in compare too). */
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
    if (c->cur.nr_on && c->nr_installed) {
        c->nr.process(c->nr.state, a, c->b);
        memcpy(a, c->b, sizeof c->a);
    }
    for (int i = 0; i < N; i++)            /* last line of defence (e.g. a bad engine) */
        if (!isfinite(a[i])) a[i] = 0.0f;

    /* Select the path into out. */
    if (c->cur.compare) {
        int d = current_latency(c);
        int r = c->delay_pos - N - d;          /* start of the block written d frames ago */
        if (r < 0) r += DELAY_LEN;
        for (int i = 0; i < N; i++) {
            out[i] = c->delay[r];
            if (++r == DELAY_LEN) r = 0;
        }
    } else {
        memcpy(out, a, sizeof c->a);
    }

    if (c->out_gain != 1.0f)
        for (int i = 0; i < N; i++) out[i] *= c->out_gain;
    rdsp_out_limiter_process(&c->out_lim, out, N);
}
