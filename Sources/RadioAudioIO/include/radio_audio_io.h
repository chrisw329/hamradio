/* Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#ifndef RADIO_AUDIO_IO_H
#define RADIO_AUDIO_IO_H


#ifdef __cplusplus
extern "C" {
#endif

/* Live audio I/O: one HAL input unit on the radio interface and one HAL output
   unit on the speakers, joined by two rings with the filter chain on a worker
   thread in between:

     input callback -> capture ring -> worker (rdsp_chain_process) -> playback ring -> output callback

   Audio is mono float32 at RDSP_RATE. The two render callbacks only render,
   copy and count: no allocation, locks, logging or Objective-C/Swift.

   The worker is a real-time thread: it sets a Mach time-constraint policy for
   one 256-frame block at 48 kHz and joins the output device's I/O workgroup
   (both on itself, leaving the workgroup before it returns). A failure of
   either is logged once per io from the control thread and is not fatal.

   Threads: create, destroy, start, stop, stop_input, is_poisoned,
   test_start_worker and device_latency_frames must be called from one
   control thread (the engine's main actor). The counters and peaks may be
   read from any thread. The rings and the chain are owned by the caller and
   must outlive the raio. */

/* From radiodsp.h (repeated typedefs are valid C11). Not included here: the
   build's generated module map names that header "RadioDSP.h", and including
   it by its on-disk name trips -Wnonportable-include-path. */
typedef struct rdsp_ring rdsp_ring;
typedef struct rdsp_chain rdsp_chain;

#define RAIO_ERR_RATE (-1)   /* input device could not be set to 48 kHz */
#define RAIO_ERR_HUNG (-2)   /* raio_start on a poisoned io (see raio_stop) */

typedef struct raio raio;

/* Returns NULL on allocation failure. */
raio *raio_create(rdsp_ring *capture, rdsp_ring *playback, rdsp_chain *chain);
/* Stops everything first. NULL is ignored. On a poisoned io (also one that
   this stop poisons) it returns without freeing anything: the hung worker may
   still touch the io, and the caller must leak the rings and the chain too. */
void  raio_destroy(raio *io);
/* Always a full restart: stops anything still running, empties both rings,
   pre-fills the playback ring with 512 frames of silence, then starts the
   worker, the output unit and the input unit.
   Returns 0, RAIO_ERR_RATE, RAIO_ERR_HUNG (poisoned io: nothing is touched),
   or the failing OSStatus (everything is stopped again on failure). */
int   raio_start(raio *io, unsigned int input_device_id, unsigned int output_device_id);
/* Stops both units, then tells the worker to stop and waits up to 250 ms for
   it to finish its current block. If it does, joins it. If not (hung inside
   the chain, e.g. in a noise-reduction engine), detaches it and marks the io
   poisoned: raio_start then fails with RAIO_ERR_HUNG and raio_destroy frees
   nothing. Idempotent. */
void  raio_stop(raio *io);
/* Nonzero once raio_stop has given up on a hung worker; never cleared. */
int   raio_is_poisoned(const raio *io);
/* Tests only. Starts the worker alone (no audio units, rings untouched) with
   audio already flowing, so it processes whatever is written to the capture
   ring. No output device, so the worker joins no workgroup. Stop it with raio_stop. Returns 0, an errno from pthread_create, or
   RAIO_ERR_HUNG on a poisoned io. */
int   raio_test_start_worker(raio *io);
/* Stops only the input unit; output and worker keep running (silence). */
void  raio_stop_input(raio *io);

/* Successful input callbacks since create; never reset. */
unsigned long long raio_input_callback_count(const raio *io);
/* Output render callbacks since create (silent ones included); never reset.
   The engine's watchdog uses it to notice an output that stopped calling back. */
unsigned long long raio_output_callback_count(const raio *io);
/* Blocks the worker has run through the filter chain since create; never
   reset. The worker idles until input audio is flowing, so this only moves
   once it is. */
unsigned long long raio_blocks_processed(const raio *io);
/* Capture ring full in the input callback, capture backlog over 2048 frames
   dropped by the worker, or a processed block discarded by the playback
   backlog rule (raio_playback_discard), one per block. */
unsigned long long raio_capture_overruns(const raio *io);
/* Output callbacks that found fewer frames than requested, counted only once
   input audio is flowing (from the first successful input callback of a run
   until raio_stop_input/raio_stop). Before that the output plays silence and
   leaves the 512-frame pre-fill in place. */
unsigned long long raio_playback_underruns(const raio *io);
float raio_input_peak(raio *io);    /* peak since the previous call */
float raio_output_peak(raio *io);
/* Latency both devices report (device + safety offset + stream latency +
   I/O buffer), in RDSP_RATE frames, as of the last successful start; 0 when
   stopped. */
int   raio_device_latency_frames(const raio *io);
/* Time the worker spent in rdsp_chain_process per block since the previous
   call, in microseconds: the longest block and the mean (0 and 0 when no
   block ran). Reads and resets. Control thread. */
void  raio_block_time_us(raio *io, int *max_us, int *mean_us);

/* The worker's playback backlog rule, pure (exposed for tests). Called with the
   playback ring fill before each processed block is written, and the previous
   result. Returns nonzero to discard the block: it starts when the fill is
   over 1024 frames and keeps on until the fill is back at the 512-frame
   pre-fill target. */
int   raio_playback_discard(int fill, int was_discarding);

#ifdef __cplusplus
}
#endif

#endif
