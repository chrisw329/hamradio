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

/* Crash limiter: tracks the slow RMS of its own output and clamps any sample
   whose magnitude exceeds RMS * over_lin. It never applies gain, so samples
   under the threshold pass bit-exact. Tracker is primed from the first block.
   The tracked RMS is floored at 1e-4 (-80 dBFS) so digital silence cannot pin
   the threshold at zero. */
typedef struct { float over_lin, track_coeff, mean_sq; int primed; } rdsp_crash_limiter;
void rdsp_crash_limiter_init   (rdsp_crash_limiter *l, float over_db, float track_seconds); /* 12 dB, 1.0 s */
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
