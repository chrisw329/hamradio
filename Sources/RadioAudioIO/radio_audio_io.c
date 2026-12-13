/* Copyright (C) 2026 the Radio Monitor authors.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "radio_audio_io.h"

/* The generated module map for RadioDSP names its umbrella header "RadioDSP.h";
   on this case-insensitive file system that is radiodsp.h, and clang warns
   that the two spellings differ. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnonportable-include-path"
#include "radiodsp.h"
#pragma clang diagnostic pop

#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>
#include <limits.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <math.h>
#include <os/log.h>
#include <os/workgroup.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define RAIO_MAX_FRAMES   8192   /* largest callback we render in one go */
#define RAIO_BACKLOG_MAX  2048   /* capture fill above this is dropped and counts as an overrun */
#define RAIO_PLAYBACK_MAX 1024   /* playback fill above this starts discarding produced blocks */
#define RAIO_PREFILL      512    /* frames of silence queued before output starts; playback target */
#define RAIO_IO_BUFFER    256    /* requested device I/O buffer, frames */
#define RAIO_STOP_WAIT_NS 250000000LL   /* raio_stop waits this long for the worker before giving up */
#define RAIO_SETUP_WAIT_NS 50000000LL   /* start_worker waits this long for the worker's real-time setup report */

/* The worker's Mach time-constraint policy, sized to one RDSP_BLOCK (256
   frames) at RDSP_RATE (48 kHz): it needs about 2.5 ms of CPU in every
   5.333 ms, all of it within the period, and may be preempted. */
#define RAIO_RT_PERIOD_NS      5333333ULL
#define RAIO_RT_COMPUTATION_NS 2500000ULL
#define RAIO_RT_CONSTRAINT_NS  RAIO_RT_PERIOD_NS

/* Ownership: the rings and the chain belong to the caller. Control functions
   run on one control thread; the input callback (CoreAudio input thread), the
   output callback (CoreAudio output thread) and the worker touch only the
   rings, the preallocated buffers and the atomics below.

   Ring roles: capture  - producer input callback, consumer worker;
               playback - producer worker, consumer output callback.
   The control thread touches a ring (drain, prefill) only in raio_start after
   raio_stop has disposed both units and joined the worker, i.e. while both
   sides are quiescent; AudioComponentInstanceDispose and pthread_join order
   those accesses after the last callback/worker access. A worker that does
   not finish within RAIO_STOP_WAIT_NS is detached instead and the io is
   poisoned: raio_start returns before touching anything, and neither the io
   nor the rings and chain are ever freed, since that worker may still run. */
struct raio {
    rdsp_ring  *capture, *playback;
    rdsp_chain *chain;

    AudioUnit in_unit, out_unit;      /* control thread only (set before start, cleared after dispose) */
    pthread_t worker;
    int       worker_started;         /* control thread only */
    int       latency_frames;         /* control thread only */
    int       poisoned;               /* control thread only; set once, never cleared */
    /* The output device's I/O thread workgroup for the worker to join, or
       NULL. Control thread: set before pthread_create, released after the
       worker is joined (never on a poisoned io: the hung worker is still in
       it). The worker only reads it. */
    os_workgroup_t workgroup;
    OSStatus  workgroup_status;       /* control thread only: why workgroup is NULL in raio_start, else 0 */
    int       rt_logged;              /* control thread only: a real-time setup failure has been logged */
    mach_timebase_info_data_t timebase;   /* set in raio_create, then read-only */
    thread_time_constraint_policy_data_t rt_policy;   /* in Mach absolute-time units; read-only after create */
    atomic_bool worker_run;
    /* Set by the worker as its very last action (release); cleared by the
       control thread before each pthread_create. raio_stop polls it so that
       it only joins a worker that is known to be finishing. */
    atomic_bool worker_done;
    /* Set by the first successful input callback of a run, cleared by
       raio_stop_input after the input unit is disposed. Until it is set the
       output plays silence without touching the playback ring (so the
       pre-fill is still there when input audio starts), the worker does not
       run, and no underruns are counted. Relaxed: it orders nothing; the
       samples themselves are published by the rings' own release/acquire. */
    atomic_bool audio_flowing;
    /* The worker's real-time setup, reported for the control thread to log
       (the worker never logs): the thread_policy_set result, the
       os_workgroup_join result (0 also when there was no workgroup), then
       rt_reported (release) once both are stored. Cleared before each
       pthread_create. */
    atomic_int  rt_policy_kr;
    atomic_int  rt_join_rc;
    atomic_bool rt_reported;

    /* Statistics: monotonic, relaxed (read only for display / the watchdog). */
    _Atomic unsigned long long in_callbacks;
    _Atomic unsigned long long out_callbacks;      /* every output render callback */
    _Atomic unsigned long long blocks_processed;   /* every rdsp_chain_process call */
    _Atomic unsigned long long overruns;   /* input callback and worker */
    _Atomic unsigned long long underruns;
    atomic_uint in_peak, out_peak;         /* float bits; non-negative floats order like their bits */
    /* Time in rdsp_chain_process, in mach_absolute_time ticks, since the
       last raio_block_time_us: the longest block, the sum and the count. */
    _Atomic unsigned long long blk_max, blk_sum, blk_count;

    /* Preallocated callback buffers. in_buf: input callback only; out_buf: output callback only. */
    AudioBufferList in_abl;
    float in_buf[RAIO_MAX_FRAMES];
    float out_buf[RAIO_MAX_FRAMES];
};

/* ---- helpers shared by the audio threads (no allocation, locks, logging) */

static void peak_raise(atomic_uint *slot, float v)
{
    unsigned bits;
    memcpy(&bits, &v, sizeof bits);
    unsigned cur = atomic_load_explicit(slot, memory_order_relaxed);
    while (bits > cur &&
           !atomic_compare_exchange_weak_explicit(slot, &cur, bits, memory_order_relaxed, memory_order_relaxed)) {
    }
}

static float peak_take(atomic_uint *slot)
{
    unsigned bits = atomic_exchange_explicit(slot, 0u, memory_order_relaxed);
    float v;
    memcpy(&v, &bits, sizeof v);
    return v;
}

static float block_peak(const float *x, UInt32 n)
{
    float pk = 0.0f;
    for (UInt32 i = 0; i < n; i++) {
        float a = fabsf(x[i]);
        if (a > pk) pk = a;   /* NaN compares false and is skipped */
    }
    return pk;
}

/* ---- callbacks ---------------------------------------------------------- */

static OSStatus input_callback(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                               UInt32 bus, UInt32 frames, AudioBufferList *unused)
{
    (void)bus; (void)unused;
    raio *io = ref;
    if (frames == 0 || frames > RAIO_MAX_FRAMES) return kAudioUnitErr_TooManyFramesToProcess;
    io->in_abl.mNumberBuffers = 1;
    io->in_abl.mBuffers[0].mNumberChannels = 1;
    io->in_abl.mBuffers[0].mDataByteSize = frames * (UInt32)sizeof(float);
    io->in_abl.mBuffers[0].mData = io->in_buf;
    OSStatus st = AudioUnitRender(io->in_unit, flags, ts, 1, frames, &io->in_abl);
    if (st != noErr) return st;   /* no audio arrived: the counter does not move */

    int written = rdsp_ring_write(io->capture, io->in_buf, (int)frames);
    if (written < (int)frames) atomic_fetch_add_explicit(&io->overruns, 1, memory_order_relaxed);
    peak_raise(&io->in_peak, block_peak(io->in_buf, frames));
    atomic_fetch_add_explicit(&io->in_callbacks, 1, memory_order_relaxed);
    atomic_store_explicit(&io->audio_flowing, true, memory_order_relaxed);
    return noErr;
}

static OSStatus output_callback(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                                UInt32 bus, UInt32 frames, AudioBufferList *abl)
{
    (void)flags; (void)ts; (void)bus;
    raio *io = ref;
    atomic_fetch_add_explicit(&io->out_callbacks, 1, memory_order_relaxed);
    bool flowing = atomic_load_explicit(&io->audio_flowing, memory_order_relaxed);
    bool short_read = false;
    float pk = 0.0f;
    for (UInt32 done = 0; done < frames;) {
        UInt32 n = frames - done;
        if (n > RAIO_MAX_FRAMES) n = RAIO_MAX_FRAMES;
        int got = flowing ? rdsp_ring_read(io->playback, io->out_buf, (int)n) : 0;
        if (got < (int)n) {
            memset(io->out_buf + got, 0, (size_t)(n - (UInt32)got) * sizeof(float));
            short_read = true;
        }
        float p = block_peak(io->out_buf, (UInt32)got);
        if (p > pk) pk = p;
        /* Copy the mono sample to every channel of every buffer, whatever the layout. */
        for (UInt32 b = 0; b < abl->mNumberBuffers; b++) {
            AudioBuffer *buf = &abl->mBuffers[b];
            float *dst = buf->mData;
            UInt32 nch = buf->mNumberChannels ? buf->mNumberChannels : 1;
            if (!dst) continue;
            UInt32 cap = buf->mDataByteSize / ((UInt32)sizeof(float) * nch);
            for (UInt32 i = 0; i < n && done + i < cap; i++)
                for (UInt32 c = 0; c < nch; c++) dst[(done + i) * nch + c] = io->out_buf[i];
        }
        done += n;
    }
    if (short_read && flowing)
        atomic_fetch_add_explicit(&io->underruns, 1, memory_order_relaxed);
    peak_raise(&io->out_peak, pk);
    return noErr;
}

/* ---- worker ------------------------------------------------------------- */

int raio_playback_discard(int fill, int was_discarding)
{
    return was_discarding ? fill > RAIO_PREFILL : fill > RAIO_PLAYBACK_MAX;
}

static void max_raise(_Atomic unsigned long long *slot, unsigned long long v)
{
    unsigned long long cur = atomic_load_explicit(slot, memory_order_relaxed);
    while (v > cur &&
           !atomic_compare_exchange_weak_explicit(slot, &cur, v, memory_order_relaxed, memory_order_relaxed)) {
    }
}

static void *worker_main(void *arg)
{
    raio *io = arg;
    float blk[RDSP_BLOCK];
    int discarding = 0;   /* playback backlog latch, see raio_playback_discard */
    const struct timespec nap = { 0, 1000000 };   /* 1 ms */

    /* Real-time setup, on this thread: the time-constraint policy first, then
       the device's workgroup. Failures are only reported (start_worker logs
       them); the worker runs either way. */
    thread_time_constraint_policy_data_t policy = io->rt_policy;
    kern_return_t kr = thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY,
                                         (thread_policy_t)&policy, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
    os_workgroup_t wg = io->workgroup;   /* written before pthread_create */
    os_workgroup_join_token_s join_token;
    int join_rc = wg ? os_workgroup_join(wg, &join_token) : 0;
    atomic_store_explicit(&io->rt_policy_kr, (int)kr, memory_order_relaxed);
    atomic_store_explicit(&io->rt_join_rc, join_rc, memory_order_relaxed);
    atomic_store_explicit(&io->rt_reported, true, memory_order_release);

    while (atomic_load_explicit(&io->worker_run, memory_order_acquire)) {
        if (!atomic_load_explicit(&io->audio_flowing, memory_order_relaxed)) {
            nanosleep(&nap, NULL);
            continue;
        }
        int fill = rdsp_ring_fill(io->capture);
        if (fill > RAIO_BACKLOG_MAX) {
            /* fill is a snapshot; the producer can only add, so >= RDSP_BLOCK stays. */
            rdsp_ring_drop(io->capture, fill - RDSP_BLOCK);
            atomic_fetch_add_explicit(&io->overruns, 1, memory_order_relaxed);
            fill = RDSP_BLOCK;
        }
        if (fill < RDSP_BLOCK) {
            nanosleep(&nap, NULL);
            continue;
        }
        rdsp_ring_read(io->capture, blk, RDSP_BLOCK);
        uint64_t t0 = mach_absolute_time();
        rdsp_chain_process(io->chain, blk, blk);
        uint64_t ticks = mach_absolute_time() - t0;
        /* Stored before the block counts as processed; the release increment
           pairs with the acquire load in raio_blocks_processed, so a reader
           that has seen the count also sees this block's time. */
        max_raise(&io->blk_max, ticks);
        atomic_fetch_add_explicit(&io->blk_sum, ticks, memory_order_relaxed);
        atomic_fetch_add_explicit(&io->blk_count, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&io->blocks_processed, 1, memory_order_release);
        /* Playback backlog (zeros played during a hiccup, real audio queued behind):
           discard produced blocks until the fill is back at the pre-fill target, so
           latency re-centres instead of ratcheting up. */
        discarding = raio_playback_discard(rdsp_ring_fill(io->playback), discarding);
        if (discarding || rdsp_ring_write(io->playback, blk, RDSP_BLOCK) < RDSP_BLOCK)
            atomic_fetch_add_explicit(&io->overruns, 1, memory_order_relaxed);
    }
    if (wg && join_rc == 0) os_workgroup_leave(wg, &join_token);
    atomic_store_explicit(&io->worker_done, true, memory_order_release);
    return NULL;
}

/* ---- device properties (control thread) --------------------------------- */

static AudioObjectPropertyAddress addr(AudioObjectPropertySelector sel, AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress a = { sel, scope, kAudioObjectPropertyElementMain };
    return a;
}

static UInt32 get_u32(AudioObjectID obj, AudioObjectPropertySelector sel, AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress a = addr(sel, scope);
    UInt32 v = 0, size = sizeof v;
    if (AudioObjectGetPropertyData(obj, &a, 0, NULL, &size, &v) != noErr) return 0;
    return v;
}

static OSStatus get_rate(AudioObjectID dev, Float64 *rate)
{
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    UInt32 size = sizeof *rate;
    return AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, rate);
}

/* The input side does no rate conversion: the device itself must run at 48 kHz. */
static int ensure_input_rate(AudioObjectID dev)
{
    Float64 rate = 0;
    OSStatus st = get_rate(dev, &rate);
    if (st != noErr) return (int)st;
    if (rate == RDSP_RATE) return 0;
    os_log(OS_LOG_DEFAULT, "radio_audio_io: input device at %.0f Hz, setting %d Hz", rate, RDSP_RATE);
    Float64 want = RDSP_RATE;
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    if (AudioObjectSetPropertyData(dev, &a, 0, NULL, sizeof want, &want) != noErr) return RAIO_ERR_RATE;
    /* The change is asynchronous: wait up to 1 s for it to show. */
    const struct timespec tick = { 0, 10000000 };
    for (int i = 0; i < 100; i++) {
        if (get_rate(dev, &rate) == noErr && rate == RDSP_RATE) return 0;
        nanosleep(&tick, NULL);
    }
    return RAIO_ERR_RATE;
}

static void request_io_buffer(AudioObjectID dev, const char *which)
{
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal);
    UInt32 frames = RAIO_IO_BUFFER;
    OSStatus st = AudioObjectSetPropertyData(dev, &a, 0, NULL, sizeof frames, &frames);
    if (st != noErr)
        os_log(OS_LOG_DEFAULT, "radio_audio_io: %{public}s device refused a %d-frame buffer (status %d); keeping %u",
               which, RAIO_IO_BUFFER, (int)st, get_u32(dev, kAudioDevicePropertyBufferFrameSize,
                                                         kAudioObjectPropertyScopeGlobal));
}

/* The device's I/O thread workgroup (+1 reference, the caller releases it),
   or NULL with the failing status in *status. */
static os_workgroup_t io_workgroup(AudioObjectID dev, OSStatus *status)
{
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyIOThreadOSWorkgroup, kAudioObjectPropertyScopeGlobal);
    os_workgroup_t wg = NULL;
    UInt32 size = sizeof wg;
    *status = AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, &wg);
    if (*status != noErr) return NULL;
    if (!wg) *status = kAudioHardwareUnspecifiedError;
    return wg;
}

/* Device latency + safety offset + first stream's latency + I/O buffer, in RDSP_RATE frames. */
static int device_latency(AudioObjectID dev, AudioObjectPropertyScope scope)
{
    UInt32 total = get_u32(dev, kAudioDevicePropertyLatency, scope)
                 + get_u32(dev, kAudioDevicePropertySafetyOffset, scope)
                 + get_u32(dev, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal);
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyStreams, scope);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &size) == noErr && size >= sizeof(AudioStreamID)) {
        AudioStreamID *streams = malloc(size);
        if (streams) {
            if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, streams) == noErr && size >= sizeof(AudioStreamID))
                total += get_u32(streams[0], kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal);
            free(streams);
        }
    }
    Float64 rate = 0;
    if (get_rate(dev, &rate) != noErr || rate <= 0) rate = RDSP_RATE;
    return (int)((Float64)total * RDSP_RATE / rate + 0.5);
}

/* ---- audio units (control thread) --------------------------------------- */

static AudioStreamBasicDescription float_format(UInt32 channels)
{
    AudioStreamBasicDescription f;
    memset(&f, 0, sizeof f);
    f.mSampleRate = RDSP_RATE;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    f.mBytesPerPacket = sizeof(float);
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = sizeof(float);
    f.mChannelsPerFrame = channels;
    f.mBitsPerChannel = 32;
    return f;
}

static OSStatus new_hal_unit(AudioUnit *out)
{
    AudioComponentDescription d = { kAudioUnitType_Output, kAudioUnitSubType_HALOutput,
                                    kAudioUnitManufacturer_Apple, 0, 0 };
    AudioComponent c = AudioComponentFindNext(NULL, &d);
    if (!c) return kAudioHardwareUnspecifiedError;
    return AudioComponentInstanceNew(c, out);
}

static void dispose_unit(AudioUnit *u)
{
    if (!*u) return;
    /* Errors are ignored: the device may already be gone. */
    AudioOutputUnitStop(*u);
    AudioUnitUninitialize(*u);
    AudioComponentInstanceDispose(*u);
    *u = NULL;
}

#define TRY(expr) do { st = (expr); if (st != noErr) return st; } while (0)

static OSStatus setup_input(raio *io, AudioDeviceID dev)
{
    OSStatus st;
    TRY(new_hal_unit(&io->in_unit));
    AudioUnit u = io->in_unit;
    UInt32 on = 1, off = 0, max_frames = RAIO_MAX_FRAMES;
    /* EnableIO must be set before the device. */
    TRY(AudioUnitSetProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, sizeof on));
    TRY(AudioUnitSetProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, sizeof off));
    TRY(AudioUnitSetProperty(u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, sizeof dev));
    AudioStreamBasicDescription f = float_format(1);
    TRY(AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &f, sizeof f));
    TRY(AudioUnitSetProperty(u, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                             &max_frames, sizeof max_frames));
    AURenderCallbackStruct cb = { input_callback, io };
    TRY(AudioUnitSetProperty(u, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &cb, sizeof cb));
    TRY(AudioUnitInitialize(u));
    return noErr;
}

static OSStatus setup_output(raio *io, AudioDeviceID dev)
{
    OSStatus st;
    TRY(new_hal_unit(&io->out_unit));
    AudioUnit u = io->out_unit;
    UInt32 on = 1, off = 0, max_frames = RAIO_MAX_FRAMES;
    TRY(AudioUnitSetProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &on, sizeof on));
    TRY(AudioUnitSetProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &off, sizeof off));
    TRY(AudioUnitSetProperty(u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, sizeof dev));
    /* Device-side format of element 0: we only take its channel count. The
       unit converts 48 kHz to the device rate if they differ. */
    AudioStreamBasicDescription hw;
    UInt32 size = sizeof hw;
    TRY(AudioUnitGetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &hw, &size));
    AudioStreamBasicDescription f = float_format(hw.mChannelsPerFrame ? hw.mChannelsPerFrame : 2);
    TRY(AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f));
    TRY(AudioUnitSetProperty(u, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                             &max_frames, sizeof max_frames));
    AURenderCallbackStruct cb = { output_callback, io };
    TRY(AudioUnitSetProperty(u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb));
    TRY(AudioUnitInitialize(u));
    return noErr;
}

/* ---- public API --------------------------------------------------------- */

/* Mach absolute-time ticks are numer/denom nanoseconds each. */
static uint64_t ns_to_ticks(const raio *io, uint64_t ns)
{
    return ns * io->timebase.denom / io->timebase.numer;
}

static uint64_t ticks_to_ns(const raio *io, uint64_t ticks)
{
    return ticks * io->timebase.numer / io->timebase.denom;
}

raio *raio_create(rdsp_ring *capture, rdsp_ring *playback, rdsp_chain *chain)
{
    if (!capture || !playback || !chain) return NULL;
    raio *io = calloc(1, sizeof *io);
    if (!io) return NULL;
    io->capture = capture;
    io->playback = playback;
    io->chain = chain;
    atomic_init(&io->worker_run, false);
    atomic_init(&io->worker_done, false);
    atomic_init(&io->audio_flowing, false);
    atomic_init(&io->in_callbacks, 0);
    atomic_init(&io->out_callbacks, 0);
    atomic_init(&io->blocks_processed, 0);
    atomic_init(&io->overruns, 0);
    atomic_init(&io->underruns, 0);
    atomic_init(&io->in_peak, 0u);
    atomic_init(&io->out_peak, 0u);
    atomic_init(&io->rt_policy_kr, 0);
    atomic_init(&io->rt_join_rc, 0);
    atomic_init(&io->rt_reported, false);
    atomic_init(&io->blk_max, 0);
    atomic_init(&io->blk_sum, 0);
    atomic_init(&io->blk_count, 0);
    mach_timebase_info(&io->timebase);
    io->rt_policy.period      = (uint32_t)ns_to_ticks(io, RAIO_RT_PERIOD_NS);
    io->rt_policy.computation = (uint32_t)ns_to_ticks(io, RAIO_RT_COMPUTATION_NS);
    io->rt_policy.constraint  = (uint32_t)ns_to_ticks(io, RAIO_RT_CONSTRAINT_NS);
    io->rt_policy.preemptible = TRUE;
    return io;
}

void raio_destroy(raio *io)
{
    if (!io) return;
    raio_stop(io);
    if (io->poisoned) return;   /* the hung worker may still use io: leak it */
    free(io);
}

void raio_stop_input(raio *io)
{
    /* Dispose first: once it returns no input callback can run, so nothing
       sets the flag again after it is cleared. */
    dispose_unit(&io->in_unit);
    atomic_store_explicit(&io->audio_flowing, false, memory_order_relaxed);
}

static long long now_ns(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000000000LL + t.tv_nsec;
}

void raio_stop(raio *io)
{
    raio_stop_input(io);
    dispose_unit(&io->out_unit);
    if (io->worker_started) {
        atomic_store_explicit(&io->worker_run, false, memory_order_release);
        const struct timespec nap = { 0, 1000000 };   /* 1 ms */
        const long long deadline = now_ns() + RAIO_STOP_WAIT_NS;
        bool done;
        while (!(done = atomic_load_explicit(&io->worker_done, memory_order_acquire)) && now_ns() < deadline)
            nanosleep(&nap, NULL);
        /* One last look: a worker that finished during the final nap is joined, not poisoned. */
        if (!done) done = atomic_load_explicit(&io->worker_done, memory_order_acquire);
        if (done) {
            pthread_join(io->worker, NULL);
        } else {
            /* Hung (e.g. inside a noise-reduction engine): never wait on it again. */
            pthread_detach(io->worker);
            io->poisoned = 1;
            os_log_error(OS_LOG_DEFAULT, "radio_audio_io: worker did not stop within 250 ms; detached, io poisoned");
        }
        io->worker_started = 0;
    }
    /* The worker has left the workgroup (or never started). A hung worker is
       still in it: leak it with the rest. */
    if (io->workgroup && !io->poisoned) {
        os_release(io->workgroup);
        io->workgroup = NULL;
    }
    io->workgroup_status = 0;
    io->latency_frames = 0;
}

int raio_is_poisoned(const raio *io) { return io->poisoned; }

/* Waits briefly for the new worker's real-time setup report and logs a
   failure, once per io. A report that is late is not waited for. */
static void log_rt_setup(raio *io)
{
    if (io->rt_logged) return;
    const struct timespec nap = { 0, 1000000 };   /* 1 ms */
    const long long deadline = now_ns() + RAIO_SETUP_WAIT_NS;
    bool reported;
    while (!(reported = atomic_load_explicit(&io->rt_reported, memory_order_acquire)) && now_ns() < deadline)
        nanosleep(&nap, NULL);
    if (!reported) return;
    int kr = atomic_load_explicit(&io->rt_policy_kr, memory_order_relaxed);
    int join_rc = atomic_load_explicit(&io->rt_join_rc, memory_order_relaxed);
    if (kr == KERN_SUCCESS && join_rc == 0 && io->workgroup_status == noErr) return;
    os_log_error(OS_LOG_DEFAULT, "radio_audio_io: worker real-time setup failed (0 = ok): thread_policy_set %d, "
                 "output device workgroup status %d, os_workgroup_join %d; the worker runs without what failed",
                 kr, (int)io->workgroup_status, join_rc);
    io->rt_logged = 1;
}

/* Clears worker_done, sets worker_run and starts the worker. Returns the pthread_create result. */
static int start_worker(raio *io)
{
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INTERACTIVE, 0);
    atomic_store_explicit(&io->worker_done, false, memory_order_relaxed);
    atomic_store_explicit(&io->rt_reported, false, memory_order_relaxed);
    atomic_store_explicit(&io->worker_run, true, memory_order_release);
    int rc = pthread_create(&io->worker, &attr, worker_main, io);
    pthread_attr_destroy(&attr);
    if (rc == 0) io->worker_started = 1;
    else atomic_store_explicit(&io->worker_run, false, memory_order_relaxed);
    if (rc == 0) log_rt_setup(io);
    return rc;
}

int raio_test_start_worker(raio *io)
{
    if (io->poisoned) return RAIO_ERR_HUNG;
    raio_stop(io);
    if (io->poisoned) return RAIO_ERR_HUNG;
    atomic_store_explicit(&io->audio_flowing, true, memory_order_relaxed);
    int rc = start_worker(io);
    if (rc != 0) atomic_store_explicit(&io->audio_flowing, false, memory_order_relaxed);
    return rc;
}

int raio_start(raio *io, unsigned int input_device_id, unsigned int output_device_id)
{
    if (io->poisoned) return RAIO_ERR_HUNG;   /* first: a hung worker may still use the rings */
    raio_stop(io);
    if (io->poisoned) return RAIO_ERR_HUNG;   /* this stop found the hang */

    /* Both sides are quiescent now (see struct comment): empty the rings. */
    rdsp_ring_drop(io->capture, rdsp_ring_fill(io->capture));
    rdsp_ring_drop(io->playback, rdsp_ring_fill(io->playback));

    int st = ensure_input_rate(input_device_id);
    if (st != 0) return st;
    request_io_buffer(input_device_id, "input");
    request_io_buffer(output_device_id, "output");

    if ((st = setup_input(io, input_device_id)) != noErr) goto fail;
    if ((st = setup_output(io, output_device_id)) != noErr) goto fail;

    /* Pre-fill: the output starts consuming it at the first input callback
       (see audio_flowing), giving the worker a 512-frame cushion. Written here, before the worker exists; pthread_create orders
       it before the worker's own writes, so the ring keeps one producer. */
    static const float silence[RAIO_PREFILL];
    rdsp_ring_write(io->playback, silence, RAIO_PREFILL);

    /* No audio from before this start (replug, output switch) may play. */
    rdsp_chain_reset_audio(io->chain);
    /* Released by raio_stop once the worker has left it. */
    io->workgroup = io_workgroup(output_device_id, &io->workgroup_status);
    if (start_worker(io) != 0) { st = kAudioHardwareUnspecifiedError; goto fail; }

    if ((st = AudioOutputUnitStart(io->out_unit)) != noErr) goto fail;
    if ((st = AudioOutputUnitStart(io->in_unit)) != noErr) goto fail;

    io->latency_frames = device_latency(input_device_id, kAudioObjectPropertyScopeInput)
                       + device_latency(output_device_id, kAudioObjectPropertyScopeOutput);
    return 0;

fail:
    raio_stop(io);
    return st;
}

unsigned long long raio_input_callback_count(const raio *io)
{
    return atomic_load_explicit(&((raio *)io)->in_callbacks, memory_order_relaxed);
}

unsigned long long raio_output_callback_count(const raio *io)
{
    return atomic_load_explicit(&((raio *)io)->out_callbacks, memory_order_relaxed);
}

unsigned long long raio_blocks_processed(const raio *io)
{
    return atomic_load_explicit(&((raio *)io)->blocks_processed, memory_order_acquire);
}

unsigned long long raio_capture_overruns(const raio *io)
{
    return atomic_load_explicit(&((raio *)io)->overruns, memory_order_relaxed);
}

unsigned long long raio_playback_underruns(const raio *io)
{
    return atomic_load_explicit(&((raio *)io)->underruns, memory_order_relaxed);
}

float raio_input_peak(raio *io)  { return peak_take(&io->in_peak); }
float raio_output_peak(raio *io) { return peak_take(&io->out_peak); }

int raio_device_latency_frames(const raio *io) { return io->latency_frames; }

void raio_block_time_us(raio *io, int *max_us, int *mean_us)
{
    /* Three separate exchanges: a block finishing in between can land its
       sum in this read and its count in the next. Display only. */
    uint64_t max = atomic_exchange_explicit(&io->blk_max, 0, memory_order_relaxed);
    uint64_t sum = atomic_exchange_explicit(&io->blk_sum, 0, memory_order_relaxed);
    uint64_t count = atomic_exchange_explicit(&io->blk_count, 0, memory_order_relaxed);
    uint64_t max_ns = ticks_to_ns(io, max);
    uint64_t mean_ns = count ? ticks_to_ns(io, sum / count) : 0;
    *max_us = max_ns / 1000 > INT_MAX ? INT_MAX : (int)(max_ns / 1000);
    *mean_us = mean_ns / 1000 > INT_MAX ? INT_MAX : (int)(mean_ns / 1000);
}
