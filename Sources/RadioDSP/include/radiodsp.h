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

#ifdef __cplusplus
}
#endif

#endif
