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
   Processed path: input gain, crash limiter, band-pass, notch, noise
   reduction, output gain, output limiter. Compare path: input gain, delay
   (equal to rdsp_chain_latency_frames), output gain, output limiter. Both
   paths run every block, so switching compare is instant and the noise
   reduction stays settled. Non-finite input samples become 0. */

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

/* A noise-reduction engine. All callbacks run on the worker thread. Any
   callback except process may be NULL; an engine without process is treated
   as absent (but still destroyed). latency_frames is read once on install
   and clamped to 0..RDSP_MAX_DELAY. */
typedef struct {
    void *state;
    int  (*latency_frames)(void *state);
    void (*set_strength)(void *state, float strength_0_100);
    void (*process)(void *state, const float *in, float *out);  /* exactly RDSP_BLOCK frames */
    void (*reset)(void *state);
    void (*destroy)(void *state);
} rdsp_nr_engine;

#define RDSP_MAX_DELAY 48000

typedef struct rdsp_chain rdsp_chain;
/* Allocates; returns NULL on failure. Starts with rdsp_params_default(). */
rdsp_chain *rdsp_chain_create(void);
/* Also destroys the installed engine. */
void rdsp_chain_destroy(rdsp_chain *c);
/* Any thread, any rate, also from several threads at once; lock-free and
   never blocks the worker. Takes effect at the start of the next block. */
void rdsp_chain_set_params(rdsp_chain *c, const rdsp_params *p);
/* Worker thread, between blocks. Destroys the previous engine; NULL = none.
   The chain owns the engine from here on and calls set_strength once now. */
void rdsp_chain_set_nr_engine(rdsp_chain *c, const rdsp_nr_engine *e);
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
