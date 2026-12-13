/* Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#ifndef RADIODSP_H
#define RADIODSP_H

#ifdef __cplusplus
extern "C" {
#endif

#define RDSP_RATE  48000
#define RDSP_BLOCK 256

typedef struct { float b0, b1, b2, a1, a2, z1, z2; } rdsp_biquad;

/* set_* change coefficients only; filter state is not cleared. */
void rdsp_biquad_set_highpass(rdsp_biquad *f, float hz, float q);
void rdsp_biquad_set_lowpass (rdsp_biquad *f, float hz, float q);
void rdsp_biquad_set_notch   (rdsp_biquad *f, float hz, float q);
void rdsp_biquad_reset  (rdsp_biquad *f);
void rdsp_biquad_process(rdsp_biquad *f, float *io, int frames);

/* 4th-order Butterworth high-pass followed by 4th-order Butterworth low-pass. */
typedef struct { rdsp_biquad hp[2], lp[2]; } rdsp_bandpass;
void rdsp_bandpass_set    (rdsp_bandpass *f, float low_hz, float high_hz);
void rdsp_bandpass_reset  (rdsp_bandpass *f);
void rdsp_bandpass_process(rdsp_bandpass *f, float *io, int frames);

/* Crash limiter: estimates the normal level as the median of the mean
   squares of the last RDSP_CRASH_WINDOW_BLOCKS input blocks (each process call
   is one block, current block included; fewer while the history fills),
   floored at 1e-4 RMS (-80 dBFS), and clamps any sample above
   sqrt(median) * over_lin. It never applies gain, so samples under the
   threshold pass bit-exact. A key-up or onset after silence is clipped for at
   most about half the window; crashes shorter than that are fully clamped. */
#define RDSP_CRASH_WINDOW_BLOCKS 16   /* 16 x 256 frames = 85 ms */
typedef struct { float over_lin; float block_ms[RDSP_CRASH_WINDOW_BLOCKS]; int next, count; } rdsp_crash_limiter;
void rdsp_crash_limiter_init   (rdsp_crash_limiter *l, float over_db);                       /* 12 dB */
void rdsp_crash_limiter_process(rdsp_crash_limiter *l, float *io, int frames);

/* Output limiter: gain drops instantly to hold the ceiling, then recovers to
   1.0 with a one-pole release. Gain never exceeds 1.0; at gain 1.0 samples
   pass bit-exact. */
typedef struct { float ceiling_lin, gain, release_coeff; } rdsp_out_limiter;
void rdsp_out_limiter_init   (rdsp_out_limiter *l, float ceiling_db, float release_ms);      /* -1 dBFS, 100 ms */
void rdsp_out_limiter_process(rdsp_out_limiter *l, float *io, int frames);

/* ---- The chain ----------------------------------------------------------
   Dry path: input gain, crash limiter, band-pass, notch. Noise-reduction
   path: the dry path through the engine. Compare path: input gain, delay
   (equal to rdsp_chain_latency_frames). The selected path then goes through
   output gain and the output limiter. The dry path, the engine (when noise
   reduction is on) and the compare delay line run every block, so the
   engine stays settled while compare is held. Non-finite input samples
   become 0.

   Switching is click-free: on a block where the heard path changes (noise
   reduction on/off, compare on/off, an engine swap while noise reduction is
   heard, or a new compare delay while compare is held) the output crossfades
   linearly from the old path to the new one across that one block. Turning
   noise reduction on resets the engine, so the fade-in starts with the
   engine's start-up silence. */

typedef struct {
    float input_gain_db;     /* -24..24,  default 0    */
    int   crash_limiter_on;  /*           default 1    */
    int   bandpass_on;       /*           default 1    */
    float bandpass_low_hz;   /*           default 300  */
    float bandpass_high_hz;  /*           default 2700 */
    int   notch_on;          /*           default 0    */
    float notch_hz;          /*           default 1000 (Q fixed at 30) */
    int   nr_on;             /*           default 0    */
    float nr_strength;       /* 0..100,   default 38   */
    float output_gain_db;    /* -60..12,  default 0    */
    int   compare;           /* 1 = unfiltered audio, delay-matched; default 0 */
} rdsp_params;
rdsp_params rdsp_params_default(void);

/* A noise-reduction engine: a heap object (malloc'd rdsp_nr_engine).
   Offering one to a chain transfers ownership to the chain.
   latency_frames, set_strength, reset and process run on the worker, inside
   rdsp_chain_process; destroy runs on whichever thread frees the engine,
   never the worker. Any callback except process may be NULL; an engine
   without process is treated as absent (but still destroyed).
   latency_frames is read once on install and clamped to 0..RDSP_MAX_DELAY.
   On install the chain calls set_strength (current strength) and reset;
   afterwards set_strength when the strength changes and reset when noise
   reduction is switched back on. */
typedef struct {
    void *state;
    int  (*latency_frames)(void *state);
    void (*set_strength)(void *state, float strength_0_100);
    void (*process)(void *state, const float *in, float *out);  /* exactly RDSP_BLOCK frames */
    void (*reset)(void *state);
    void (*destroy)(void *state);
} rdsp_nr_engine;

#define RDSP_MAX_DELAY 48000

/* Calls destroy(state) if set, then free(e). NULL is ignored. Never call it
   on the worker. */
void rdsp_nr_engine_free(rdsp_nr_engine *e);

typedef struct rdsp_chain rdsp_chain;
/* Allocates; returns NULL on failure. Starts with rdsp_params_default(). */
rdsp_chain *rdsp_chain_create(void);
/* The worker must have stopped. Frees the installed, pending and retired engines. */
void rdsp_chain_destroy(rdsp_chain *c);
/* Any thread, any rate; lock-free for up to 7 concurrent writers and never
   blocks the worker. Takes effect at the start of the next block. */
void rdsp_chain_set_params(rdsp_chain *c, const rdsp_params *p);

/* Engine hand-off. Engines are created and freed off the worker; the worker
   only swaps pointers.
   rdsp_chain_offer_nr_engine: one control thread at a time, never the
   worker; e must not be NULL. Puts e in the pending slot and returns the
   engine it displaced there (offered earlier, never taken by the worker;
   the caller frees it), or NULL. To remove noise reduction, offer an engine
   whose process is NULL. Offering the engine you last offered again is a
   no-op and returns NULL. Offering any other engine that is currently
   installed or pending is unsupported: only ever offer freshly created
   engines.
   At the start of a block, if an engine is pending and the retired slot is
   empty, the worker installs it; the engine it replaces moves to the
   retired slot at the end of that block. It runs that block first (for the
   crossfade) only when the previous block was on the noise-reduction path.
   rdsp_chain_take_retired_nr_engine: the same control thread. Returns an
   engine the worker has swapped out, or NULL; the caller frees it with
   rdsp_nr_engine_free. Until it is taken, further offers wait. */
rdsp_nr_engine *rdsp_chain_offer_nr_engine(rdsp_chain *c, rdsp_nr_engine *e);
rdsp_nr_engine *rdsp_chain_take_retired_nr_engine(rdsp_chain *c);

/* Any thread. At the start of the next block the worker clears the compare
   delay line, resets the installed engine and the filter states, and does
   not crossfade from the previous path, so no audio from before plays. */
void rdsp_chain_reset_audio(rdsp_chain *c);

/* Worker thread; exactly RDSP_BLOCK frames. in and out may be the same buffer. */
void rdsp_chain_process(rdsp_chain *c, const float *in, float *out);
/* Any thread. Engine latency when NR is on and an engine is installed,
   otherwise 0, as of the last processed block. */
int  rdsp_chain_latency_frames(const rdsp_chain *c);

/* ---- Ring buffer --------------------------------------------------------
   Lock-free single-producer single-consumer queue of float frames (mono).
   Exactly one thread may call write; exactly one (other) thread may call
   read and drop. write, read, fill and drop never allocate, lock or block,
   so they are safe on realtime audio threads. */

typedef struct rdsp_ring rdsp_ring;
/* Allocates; capacity is rounded up to a power of two. Returns NULL if
   capacity_frames <= 0 or on failure. Not for realtime threads. */
rdsp_ring *rdsp_ring_create(int capacity_frames);
/* Both sides must have stopped using the ring. NULL is ignored. */
void rdsp_ring_destroy(rdsp_ring *r);
/* Producer only. Returns frames written; short (possibly 0) when full. */
int  rdsp_ring_write(rdsp_ring *r, const float *src, int frames);
/* Consumer only. Returns frames read; short (possibly 0) when empty. */
int  rdsp_ring_read(rdsp_ring *r, float *dst, int frames);
/* Either side: a snapshot of the frames queued. It may be stale by the time the
   caller acts: the producer can only see it shrink, the consumer only grow. */
int  rdsp_ring_fill(const rdsp_ring *r);
/* Consumer only. Discards the oldest min(frames, fill) frames. */
void rdsp_ring_drop(rdsp_ring *r, int frames);

#ifdef __cplusplus
}
#endif

#endif
