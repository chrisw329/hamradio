# Radio Monitor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (the owner asked for developer agents) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A macOS menu-bar app that plays the Xiegu G90's receive audio (via the Digirig) through the Mac with switchable noise filters, and never fails silently.

**Architecture:** A portable C filter core (`RadioDSP`) and a C CoreAudio layer (`RadioAudioIO`) sit under a Swift engine (`RadioEngine`) that owns device handling, a state machine and a watchdog. Input and output are separate CoreAudio units joined by lock-free ring buffers, with the filter chain on a worker thread between them. Neural noise reduction comes from the vendored WDSP library behind a small engine interface.

**Tech Stack:** C11, Swift 6, Swift Package Manager, Swift Testing, CoreAudio / AudioToolbox, SwiftUI `MenuBarExtra`, xcodegen, WDSP 2.11 + FFTW3 (GPL), sox and libsndfile for the spike.

**Spec:** `docs/superpowers/specs/2026-12-10-radio-monitor-app-design.md`. Read it first; this plan argues from it.

## How this plan is staged

| Phase | Tasks | Detail here | Waits on |
|---|---|---|---|
| 0. Spike: does NNR help on G90 audio? | 1 to 4 | exact | the owner at the radio (Tasks 1 and 4) |
| 1. Filter core (classic filters, engine-agnostic) | 5 to 8 | exact | nothing |
| 2. Live audio engine, usable from a terminal | 9 to 13 | exact | nothing |
| 3. Noise reduction in the chain | outline | phase level | spike result |
| 4. The app | outline | phase level | approved designs in `docs/design/` |
| 5. Finish and retire the old job | outline | phase level | phases 3 and 4 |

Phases 1 and 2 do not depend on the spike and can start in parallel with it. Phases 3 to 5 get their own task-level plans once the spike result and the designs exist.

## Global Constraints

- Platform: macOS 26.0 deployment target, arm64 only.
- Build with `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in every shell. Do not run `sudo xcode-select`.
- Audio inside the app is mono, 48 000 Hz, 32-bit float, in blocks of 256 frames (`RDSP_RATE`, `RDSP_BLOCK`).
- No Swift, Objective-C, memory allocation, locks or logging on CoreAudio callback threads.
- `RadioDSP` has no Apple or GPL dependencies. GPL code lives only in `Vendor/wdsp` and the target that wraps it.
- `Vendor/wdsp` is a verbatim copy; never edit files in it. Build flags go in the build files outside it.
- Licence of the project: GPL-3.0-or-later (decided 2026-12-10). The repository is private on GitHub.
- Do not touch `~/bin/radio-monitor`, its plist, or the disabled launchd job.
- Nothing is installed with Homebrew without the owner's go-ahead (`fftw`, `cmake` are needed for Task 2).
- Git repository with a private GitHub remote. Commit at the end of each task on a feature branch; do not push to `main` without the owner's OK. `.gitignore` already covers `Fixtures/raw/`, `Spike/build/`, `Spike/out/`, `.build/`.
- Tests are Swift Testing; run with `swift test --filter <SuiteName>`.

## Review Focus

Conditions the spec implies that are most likely to bite the owner, and the test that pins each:

1. The input stops delivering audio while the device still exists (what hung `sox`): expect "Reconnecting" within 2 s, no flicker back to "Monitoring" while it is still dead, and automatic recovery. Task 12 `stallTriggersReconnect` and `deadInputBacksOffWithoutFlapping`, Task 13 manual step 2.
2. The Digirig is plugged into a different USB port, so its UID changes: expect it to be found anyway. Task 10 `resolvesByNameWhenUIDChanges`.
3. The Digirig is set to 44.1 kHz in Audio MIDI Setup: expect the app to set 48 kHz or refuse with a clear reason, never wrong-pitch audio. Task 12 `rateFailureIsReported`, Task 13 manual step 6.
4. A full-scale static crash, or NaN from a misbehaving stage: expect bounded, finite output. Task 6 `crashIsClamped`, Task 7 `nanInputProducesSilence`.
5. The output device disappears (headphones unplugged): expect "Output not available", no switch to another output. Task 11 transition row, Task 12 `outputLostStops`.

---

## Phase 0: Spike

Throwaway code in `Spike/`. Only `Vendor/wdsp`, `Fixtures/` and `docs/spike-results.md` are kept.

### Task 1: Record test audio from the G90 (needs the owner)

**Files:**
- Create: `Fixtures/raw/<name>.wav`, `Fixtures/NOTES.md`

**Produces:** 48 kHz mono 16-bit WAV files that Tasks 3, 4 and 8 read.

- [ ] **Step 1:** With the radio on and tuned, record each fixture for 90 seconds:

```bash
sox -t coreaudio "USB PnP Sound Device" -c 1 -r 48000 -b 16 Fixtures/raw/voice-strong.wav trim 0 90
```

macOS will ask to let the terminal use the microphone; allow it. Nothing is played while recording.

| File | What to tune to |
|---|---|
| `voice-strong.wav` | A readable SSB voice on a noisy band (40 m or 80 m) |
| `voice-weak.wav` | An SSB voice that is hard to copy |
| `voice-weak-rfgain.wav` | The same kind of signal with RF gain backed off until the AGC is not riding the noise |
| `noise-only.wav` | A clear frequency, band noise only |
| `crashes.wav` | Static crashes, if there are any that day (optional) |
| `cw.wav` | A CW signal, G90 filter left wide |

- [ ] **Step 2:** In `Fixtures/NOTES.md` record for each file: band and frequency, mode, AGC setting, RF gain, filter width, noise blanker on or off.
- [ ] **Step 3: Verify.** `soxi Fixtures/raw/voice-strong.wav` shows `Channels : 1` and `Sample Rate : 48000`. `sox Fixtures/raw/voice-strong.wav -n stat 2>&1 | grep "Maximum amplitude"` is between 0.05 and 0.99 (not silent, not clipped).

### Task 2: Vendor WDSP and build it by itself

**Files:**
- Create: `Vendor/wdsp/**` (copy), `Vendor/README.md`, `Spike/CMakeLists.txt`

**Produces:** the CMake target `aether::wdsp` and the header `Vendor/wdsp/include/aether_wdsp.h`.

- [ ] **Step 1:** With the owner's go-ahead: `brew install fftw cmake`.
- [ ] **Step 2:** Copy `third_party/wdsp/` from <https://github.com/aethersdr/AetherSDR> at commit `85f72a3fc42e74830f541f803551fb577b64a9a7` into `Vendor/wdsp/`. Use a partial clone (`--filter=blob:none --no-checkout`, then `sparse-checkout set third_party/wdsp`, then check out that commit); the model sources are 57 MB.
- [ ] **Step 3:** Write `Vendor/README.md`: source repository, the AetherSDR commit above, WDSP upstream revision `e69de50d1d702216098019013899ad87534c64e0`, licences (WDSP GPL-2.0-or-later, port layer GPL-3.0), and "do not edit".
- [ ] **Step 4:** Write `Spike/CMakeLists.txt`:

```cmake
cmake_minimum_required(VERSION 3.25)
project(nnr_spike C)
find_package(PkgConfig REQUIRED)
pkg_check_modules(FFTW3 REQUIRED fftw3)
pkg_check_modules(SNDFILE REQUIRED sndfile)
add_subdirectory(${CMAKE_SOURCE_DIR}/../Vendor/wdsp wdsp)
add_executable(nnr-spike nnr_spike.c)
target_include_directories(nnr-spike PRIVATE ${SNDFILE_INCLUDE_DIRS})
target_link_directories(nnr-spike PRIVATE ${SNDFILE_LIBRARY_DIRS} ${FFTW3_LIBRARY_DIRS})
target_link_libraries(nnr-spike PRIVATE aether::wdsp ${SNDFILE_LIBRARIES} ${FFTW3_LIBRARIES})
```

- [ ] **Step 5: Verify.** With a one-line placeholder `nnr_spike.c` (`int main(void){return 0;}`): `cmake -S Spike -B Spike/build && cmake --build Spike/build --target aether_wdsp` exits 0 and `Spike/build/wdsp/libaether_wdsp.a` exists. Expect a long compile for the model files.
- [ ] **Step 6:** If it does not build, do not patch `Vendor/`. Record the error in `docs/spike-results.md` and stop; that is a spike finding.

### Task 3: `nnr-spike`, a WAV-in WAV-out NNR tool

**Files:**
- Create: `Spike/nnr_spike.c`, `Spike/check.sh`

**Interfaces:**
- Consumes: `aether_wdsp.h` (`create_nnr`, `xnnr`, `setModel_nnr`, `getModel_nnr`, `getDelay_nnr`, `destroy_nnr`); libsndfile.
- Produces: `nnr-spike <in.wav> <out.wav> [--model 0|1] [--floor <dB>]`, defaults model 0 and floor −25. It prints exactly four lines: `model=<int>` (the slot WDSP reports after `setModel_nnr`), `create_ms=<float>`, `delay_frames=<int>`, `rtf=<float>` (processing seconds divided by audio seconds).

- [ ] **Step 1:** Implement, following AetherSDR's `src/core/NnrFilter.cpp`: `create_nnr(1, 0, 256, in, out, 48000, floor_db, 1)`; buffers are interleaved doubles of 256 complex samples with the signal in I and 0.0 in Q; call `xnnr(nnr, 0)` once per 256-frame block; take the output from I. Reject input that is not 48 kHz mono with exit code 2. Time `create_nnr` separately from processing.
- [ ] **Step 2:** Write `Spike/check.sh` with three checks:
  - **Engaged:** make 10 s of a 1 kHz tone (`sox -n -r 48000 -c 1 -b 16 tone.wav synth 10 sine 1000 vol 0.1`) mixed with white noise at `vol 0.01`; run `--model 0 --floor -40`; compare `RMS amplitude` from `sox <f> -n trim 5 stat` for input and output. Expected: output at least 15 dB lower (ratio ≤ 0.18). If not, NNR may be passing audio through unchanged; stop and record it.
  - **Silence in, silence out:** 5 s of digital silence gives `Maximum amplitude` below 0.001.
  - **Length:** output frame count equals input frames rounded down to a multiple of 256.
- [ ] **Step 3: Verify.** `bash Spike/check.sh` prints `PASS` three times.

### Task 4: Listening test and decision (needs the owner)

**Files:**
- Create: `Spike/out/*.wav`, `docs/spike-results.md`

- [ ] **Step 1:** For every voice fixture, run models 0 and 1 at floors −15, −25 and −40, writing `Spike/out/<fixture>.m<model>.f<floor>.wav`. For each, also write `<same>.ab.wav` that alternates 8 s of the raw recording with the same 8 s filtered (shift the filtered file by `delay_frames` so the passages line up).
- [ ] **Step 2:** Record in `docs/spike-results.md`: `create_ms`, `delay_frames` and `rtf` per model, measured on this Mac.
- [ ] **Step 3:** The owner listens to the `.ab.wav` files and says, per fixture and setting, better, same or worse than raw. Record their words.
- [ ] **Step 4: Decide.** Go, if all hold:
  - Standard `rtf` ≤ 0.25.
  - `delay_frames` ≤ 3840 (80 ms).
  - The owner prefers filtered over raw on `voice-strong` and on at least one of the weak-voice fixtures, at some setting.
  - Standard is not choppy.

  Also record whether Premium is choppy and whether `create_ms` exceeds 1000 (the app then needs wisdom caching or a visible Starting state).
- [ ] **Step 5:** On no-go, run the same fixtures through the fallbacks in this order and repeat Step 3: AUSoundIsolation (`AVAudioUnitEffect`, component `aufx/vois/appl`), RNNoise 0.2, DeepFilterNet3. Record the winner; Phase 3 builds that one.

---

## Phase 1: Filter core

### Task 5: Package and biquad filters

**Files:**
- Create: `Package.swift`, `Sources/RadioDSP/include/radiodsp.h`, `Sources/RadioDSP/biquad.c`, `Tests/RadioDSPTests/TestSignals.swift`, `Tests/RadioDSPTests/BiquadTests.swift`

**Interfaces:**
- Produces (in `radiodsp.h`):

```c
#define RDSP_RATE  48000
#define RDSP_BLOCK 256

typedef struct { float b0, b1, b2, a1, a2, z1, z2; } rdsp_biquad;
void rdsp_biquad_set_highpass(rdsp_biquad *f, float hz, float q);
void rdsp_biquad_set_lowpass (rdsp_biquad *f, float hz, float q);
void rdsp_biquad_set_notch   (rdsp_biquad *f, float hz, float q);
void rdsp_biquad_reset  (rdsp_biquad *f);
void rdsp_biquad_process(rdsp_biquad *f, float *io, int frames);

typedef struct { rdsp_biquad hp[2], lp[2]; } rdsp_bandpass;
void rdsp_bandpass_set    (rdsp_bandpass *f, float low_hz, float high_hz);
void rdsp_bandpass_reset  (rdsp_bandpass *f);
void rdsp_bandpass_process(rdsp_bandpass *f, float *io, int frames);
```

- Produces (in `TestSignals.swift`): `func sine(hz: Float, amplitude: Float, seconds: Float) -> [Float]`, `func uniformNoise(rmsDb: Float, seconds: Float, seed: UInt64) -> [Float]`, `func rmsDb(_ x: ArraySlice<Float>) -> Float`, `func steadyGainDb(hz: Float, _ process: (inout [Float]) -> Void) -> Float` (1 s sine at amplitude 0.5; gain measured over the last 0.5 s).
- `Package.swift`: package `RadioCore`, `swift-tools-version: 6.2`, `platforms: [.macOS(.v26)]`, `cLanguageStandard: .c11`, C target `RadioDSP`, test target `RadioDSPTests`.
- In the tests below, `gain(low, high, at:)` and `notchGain(hz, q:, at:)` are local helpers in `BiquadTests.swift` built on `steadyGainDb`.

Approach: RBJ cookbook coefficients at `RDSP_RATE`. `set_*` changes coefficients without clearing state. The band-pass is a 4th-order Butterworth high-pass followed by a 4th-order Butterworth low-pass (section Q values 0.54119610 and 1.30656296). `rdsp_bandpass_set` clamps `low_hz` to 20…10 000 and `high_hz` to `low_hz + 50`…20 000.

- [ ] **Step 1: Write the failing tests** (`BiquadTests`):

```swift
@Test func bandpassPassesMidband()  { #expect(abs(gain(300, 2700, at: 1000)) <= 1.0) }
@Test func bandpassRejectsHum()     { #expect(gain(300, 2700, at: 100)  <= -30) }
@Test func bandpassRejectsHiss()    { #expect(gain(300, 2700, at: 6000) <= -25) }
@Test func notchRemovesCarrier()    { #expect(notchGain(1000, q: 30, at: 1000) <= -30) }
@Test func notchLeavesNeighbours()  { #expect(abs(notchGain(1000, q: 30, at: 800)) <= 1.0) }
@Test func invertedEdgesStayFinite() { /* rdsp_bandpass_set(&f, 5000, 100); 1 kHz sine out: all samples finite */ }
```

- [ ] **Step 2:** `swift test --filter BiquadTests`. Expected: build failure, `rdsp_bandpass_set` undefined.
- [ ] **Step 3:** Implement `biquad.c`.
- [ ] **Step 4:** `swift test --filter BiquadTests`. Expected: 6 tests pass.
- [ ] **Step 5:** Commit.

### Task 6: Crash limiter and output limiter

**Files:**
- Create: `Sources/RadioDSP/limiter.c`, `Tests/RadioDSPTests/LimiterTests.swift`
- Modify: `Sources/RadioDSP/include/radiodsp.h`

**Interfaces:**
- Produces:

```c
#define RDSP_CRASH_WINDOW_BLOCKS 16   /* 16 x 256 frames = 85 ms */
typedef struct { float over_lin; float block_ms[RDSP_CRASH_WINDOW_BLOCKS]; int next, count; } rdsp_crash_limiter;
void rdsp_crash_limiter_init   (rdsp_crash_limiter *l, float over_db);                       /* use 12 dB */
void rdsp_crash_limiter_process(rdsp_crash_limiter *l, float *io, int frames);

typedef struct { float ceiling_lin, gain, release_coeff; } rdsp_out_limiter;
void rdsp_out_limiter_init   (rdsp_out_limiter *l, float ceiling_db, float release_ms);       /* use -1 dBFS, 100 ms */
void rdsp_out_limiter_process(rdsp_out_limiter *l, float *io, int frames);
```

Approach: the crash limiter estimates the normal level as the median of the mean squares of the last `RDSP_CRASH_WINDOW_BLOCKS` input blocks (including the current one; fewer while the history fills), floored at 1e-4 RMS, and clamps any sample above sqrt(median) × `over_lin`. A median of recent input, not a slow average of its own output, so a station keying up or audio after silence is clipped for at most about half the window (~40 ms), while crashes shorter than that are fully clamped. (Changed 2026-12-10 after review measured 0.2-0.4 s of clipping on key-up with the original slow-tracker design; see ledger.) The output limiter drops gain instantly to hold the ceiling and recovers over `release_ms`, reaching exactly 1.0 again (bit-exact pass-through) once recovered.

- [ ] **Step 1: Write the failing tests** (`LimiterTests`):

```swift
@Test func crashIsClamped()        // 2 s Gaussian noise at -30 dBFS RMS + 5 ms of ±1.0 at t=1.5 s: max |out| in the burst <= 0.2
@Test func keyUpIsNotMangled()     // Gaussian noise at -40 dBFS RMS for 1 s, then 1 kHz sine at -10 dBFS RMS: no sample altered later than 60 ms after the step
@Test func recoversAfterSilence()  // 100 ms of zeros, then 1 kHz sine at -23 dBFS: no sample altered later than 60 ms after the onset
@Test func outLimiterReturnsToBitExact() // one sample at 1.0, then 1 kHz sine at amplitude 0.1: out == in exactly for t >= 2 s
@Test func steadyToneUntouched()   // 2 s 1 kHz sine at -30 dBFS: out == in within 1e-6 for t >= 0.5 s
@Test func startsWithoutFadeIn()   // 1 kHz sine at -20 dBFS: RMS of out over 50-100 ms within 1 dB of in
@Test func ceilingHolds()          // 1 kHz sine amplitude 1.0, ceiling -1 dB: max |out| <= 0.8914
@Test func quietAudioUntouched()   // amplitude 0.1 through the output limiter: out == in within 1e-6
```

- [ ] **Step 2:** `swift test --filter LimiterTests`. Expected: build failure.
- [ ] **Step 3:** Implement `limiter.c`.
- [ ] **Step 4:** `swift test --filter LimiterTests`. Expected: 8 tests pass.
- [ ] **Step 5:** Commit.

### Task 7: The chain, its settings, and the noise-reduction interface

**Files:**
- Create: `Sources/RadioDSP/chain.c`, `Tests/RadioDSPTests/ChainTests.swift`
- Modify: `Sources/RadioDSP/include/radiodsp.h`

**Interfaces:**
- Consumes: Task 5 and Task 6 types.
- Produces:

```c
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

typedef struct {
    void *state;
    int  (*latency_frames)(void *state);
    void (*set_strength)(void *state, float strength_0_100);
    void (*process)(void *state, const float *in, float *out);  /* exactly RDSP_BLOCK frames */
    void (*reset)(void *state);
    void (*destroy)(void *state);
} rdsp_nr_engine;

typedef struct rdsp_chain rdsp_chain;
rdsp_chain *rdsp_chain_create(void);
void rdsp_chain_destroy(rdsp_chain *c);
void rdsp_chain_set_params(rdsp_chain *c, const rdsp_params *p);        /* any thread, lock-free */
void rdsp_chain_set_nr_engine(rdsp_chain *c, const rdsp_nr_engine *e);  /* worker thread, between blocks; NULL = none; chain owns it */
void rdsp_chain_process(rdsp_chain *c, const float *in, float *out);    /* worker thread; RDSP_BLOCK frames */
int  rdsp_chain_latency_frames(const rdsp_chain *c);
```

Approach: order is input gain, crash limiter, band-pass, notch, noise reduction, output gain, output limiter (the limiter is last so the volume control cannot push past the ceiling). Settings cross threads through a lock-free hand-off (for example an atomic index over two preallocated copies) and take effect at the next block. `nr_on` with no engine installed behaves as off. `compare` skips the filters and noise reduction: it takes the input delayed by the engine's `latency_frames()` (delay line up to 48 000 frames) and still applies output gain and the output limiter, so both sides of a comparison are at the same volume. Non-finite input samples are replaced with 0 before any stage.

- [ ] **Step 1: Write the failing tests** (`ChainTests`):

```swift
@Test func compareIsBitExactWithNoEngine()  // compare=1: out == in exactly
@Test func allStagesOffIsTransparent()      // every *_on = 0, gains 0, amplitude 0.5 sine: out == in within 1e-6
@Test func defaultsFilter()                 // defaults: 1 kHz within ±1.5 dB, 100 Hz <= -30 dB
@Test func outputGainApplies()              // output_gain_db = -6: RMS ratio 0.501 ± 0.01
@Test func nanInputProducesSilence()        // block with NaN and inf: every out sample finite and |out| <= 1
@Test func compareMatchesEngineDelay()      // fake engine, latency 512, outputs zeros; compare=1; impulse at frame 0 appears at frame 512
@Test func nrOnWithoutEngineIsOff()         // nr_on=1, no engine: same output as nr_on=0
@Test func paramsCrossThreads()             // 10 000 set_params on one thread while another processes 2 000 blocks: all output finite
```

- [ ] **Step 2:** `swift test --filter ChainTests`. Expected: build failure.
- [ ] **Step 3:** Implement `chain.c`.
- [ ] **Step 4:** `swift test --filter ChainTests`, then `swift test --sanitize=thread --filter ChainTests`. Expected: 8 tests pass, no data-race report.
- [ ] **Step 5:** Commit.

### Task 8: Profiles and `radiodsp-cli`

**Files:**
- Create: `Sources/RadioEngine/Profile.swift`, `Sources/radiodsp-cli/main.swift`, `Tests/RadioEngineTests/ProfileTests.swift`
- Modify: `Package.swift` (Swift target `RadioEngine` depending on `RadioDSP`; executable `radiodsp-cli`; test target `RadioEngineTests`)

**Interfaces:**
- Consumes: `rdsp_params`, `rdsp_chain_*`.
- Produces:

```swift
public struct Profile: Codable, Equatable, Sendable {
    public var name: String
    public var bandpassOn: Bool
    public var bandpassLowHz: Float
    public var bandpassHighHz: Float
    public var notchOn: Bool
    public var notchHz: Float
    public var crashLimiterOn: Bool
    public var nrOn: Bool
    public var nrStrength: Float
    public static let builtIn: [Profile]
    public func params(inputGainDb: Float, outputGainDb: Float, compare: Bool) -> rdsp_params
}
```

- Built-in values, from spec section 6.3: Voice (band-pass on 300–2700, NR on, strength 38, crash limiter on); CW (band-pass on 500–900, NR off, crash limiter on); AM (band-pass on 150–3500, NR off, crash limiter on); Raw (everything off). Notch off at 1000 Hz in all four.
- CLI: `radiodsp-cli <in.wav> <out.wav> [--profile voice|cw|am|raw] [--bandpass <low>,<high>] [--notch <hz>] [--no-crash-limiter] [--gain <dB>] [--compare]`. Default profile `voice`. Reads and writes with `AVAudioFile`, output in the input's format. Prints `latency_frames=<int>` and `rtf=<float>`. Exit code 2 with a message if the input is not 48 kHz mono.

- [ ] **Step 1: Write the failing tests** (`ProfileTests`):

```swift
@Test func builtInNames()      { #expect(Profile.builtIn.map(\.name) == ["Voice", "CW", "AM", "Raw"]) }
@Test func voiceValues()       // 300, 2700, nrOn true, nrStrength 38, crashLimiterOn true
@Test func cwValues()          // 500, 900, nrOn false
@Test func rawTurnsEverythingOff()  // params(...): bandpass_on, notch_on, crash_limiter_on, nr_on all 0
@Test func roundTripsThroughJSON()
```

- [ ] **Step 2:** `swift test --filter ProfileTests`. Expected: build failure.
- [ ] **Step 3:** Implement `Profile.swift` and the CLI.
- [ ] **Step 4:** `swift test --filter ProfileTests`. Expected: 5 tests pass.
- [ ] **Step 5: Verify the CLI.** `swift run radiodsp-cli Fixtures/raw/voice-strong.wav /tmp/raw.wav --profile raw`, then `sox -m -v 1 Fixtures/raw/voice-strong.wav -v -1 /tmp/raw.wav -n stat 2>&1 | grep "Maximum amplitude"` prints `0.000000`. If Task 1 has not run yet, use a `sox`-generated 48 kHz mono file.
- [ ] **Step 6:** Commit.

---

## Phase 2: Live audio engine

### Task 9: Ring buffer

**Files:**
- Create: `Sources/RadioDSP/ring.c`, `Tests/RadioDSPTests/RingTests.swift`
- Modify: `Sources/RadioDSP/include/radiodsp.h`

**Interfaces:**
- Produces:

```c
typedef struct rdsp_ring rdsp_ring;
rdsp_ring *rdsp_ring_create(int capacity_frames);   /* rounded up to a power of two */
void rdsp_ring_destroy(rdsp_ring *r);
int  rdsp_ring_write(rdsp_ring *r, const float *src, int frames);  /* frames written; short when full  */
int  rdsp_ring_read (rdsp_ring *r, float *dst, int frames);        /* frames read; short when empty    */
int  rdsp_ring_fill (const rdsp_ring *r);
void rdsp_ring_drop (rdsp_ring *r, int frames);                    /* reader side only */
```

Approach: single producer, single consumer, C11 atomics, no locks.

- [ ] **Step 1: Write the failing tests** (`RingTests`): `wrapsAround`, `shortWriteWhenFull`, `shortReadWhenEmpty`, `dropDiscardsOldest`, `survivesTwoThreads` (a writer pushes the values 0…4 799 999 in chunks of 480 while a reader checks they arrive strictly in order).
- [ ] **Step 2:** `swift test --filter RingTests`. Expected: build failure.
- [ ] **Step 3:** Implement `ring.c`.
- [ ] **Step 4:** `swift test --filter RingTests`, then with `--sanitize=thread`. Expected: 5 tests pass, no data-race report.
- [ ] **Step 5:** Commit.

### Task 10: Device list and device matching

**Files:**
- Create: `Sources/RadioEngine/AudioDevice.swift`, `Sources/RadioEngine/CoreAudioDeviceCatalog.swift`, `Sources/radiomonitor-cli/main.swift`, `Tests/RadioEngineTests/DeviceResolveTests.swift`
- Modify: `Package.swift` (executable `radiomonitor-cli`)

**Interfaces:**
- Produces:

```swift
public struct AudioDevice: Equatable, Sendable {
    public let id: UInt32            // AudioDeviceID, valid for this session only
    public let uid: String
    public let name: String
    public let manufacturer: String
    public let inputChannels: Int
    public let outputChannels: Int
    public let sampleRate: Double
}
public struct DeviceRef: Codable, Equatable, Sendable {
    public var uid: String
    public var name: String
    public var manufacturer: String
}
public enum OutputChoice: Codable, Equatable, Sendable { case systemDefault, device(DeviceRef) }
public protocol DeviceCatalog: AnyObject {
    func devices() -> [AudioDevice]
    func defaultOutputUID() -> String?
    var onChange: (@Sendable () -> Void)? { get set }
}
public func resolve(_ ref: DeviceRef, in devices: [AudioDevice], needsInput: Bool) -> AudioDevice?
public final class CoreAudioDeviceCatalog: DeviceCatalog
```

Approach: `resolve` matches by UID first; failing that, by name and manufacturer, and only if exactly one device with the needed direction matches. `CoreAudioDeviceCatalog` listens for `kAudioHardwarePropertyDevices`, `kAudioHardwarePropertyDefaultOutputDevice` and `kAudioHardwarePropertyServiceRestarted` and calls `onChange`.

- [ ] **Step 1: Write the failing tests** (`DeviceResolveTests`): `resolvesByUID`, `resolvesByNameWhenUIDChanges`, `ambiguousNameReturnsNil` (two devices share name and manufacturer, UID matches neither), `ignoresDevicesWithoutInput` (`needsInput: true` skips an output-only device of the same name), `missingDeviceReturnsNil`.
- [ ] **Step 2:** `swift test --filter DeviceResolveTests`. Expected: build failure.
- [ ] **Step 3:** Implement the types, the catalog, and `radiomonitor-cli devices`, which prints one line per device: `name | manufacturer | in <n> | out <n> | <rate> | <uid>`.
- [ ] **Step 4:** `swift test --filter DeviceResolveTests`. Expected: 5 tests pass.
- [ ] **Step 5: Verify.** With the Digirig plugged in, `swift run radiomonitor-cli devices` includes a line starting `USB PnP Sound Device | C-Media Electronics Inc. | in 1 | out 2 | 48000`.
- [ ] **Step 6:** Commit.

### Task 11: Engine state machine

**Files:**
- Create: `Sources/RadioEngine/EngineState.swift`, `Tests/RadioEngineTests/EngineStateTests.swift`

**Interfaces:**
- Produces:

```swift
public enum EngineState: Equatable, Sendable {
    case off, starting, running, waitingForInput
    case reconnecting(attempt: Int)
    case outputUnavailable, permissionNeeded
    case failed(reason: String)
}
public enum EngineEvent: Equatable, Sendable {
    case start, stop
    case permissionGranted, permissionDenied
    case ioStarted, ioFailed(reason: String)
    case inputStalled, inputLost, inputAvailable
    case outputLost, outputAvailable
    case selectionChanged          // the device that should be in use differs from the one in use
    case retryTimerFired
}
public enum EngineEffect: Equatable, Sendable {
    case requestPermission, startIO, stopIO, stopInputOnly
    case scheduleRetry(afterSeconds: Double), cancelRetry
}
public func engineReduce(_ state: EngineState, _ event: EngineEvent) -> (EngineState, [EngineEffect])
public func retryDelay(attempt: Int) -> Double    // 1 -> 2, 2 -> 4, 3 -> 8, 4 and above -> 10
```

Transitions (any pair not listed leaves the state unchanged with no effects):

| State | Event | Next state | Effects |
|---|---|---|---|
| any | `stop` | `off` | `stopIO`, `cancelRetry` |
| `off`, `permissionNeeded`, `failed` | `start` | `starting` | `requestPermission` |
| `starting` | `permissionGranted` | `starting` | `startIO` |
| `starting` | `permissionDenied` | `permissionNeeded` | none |
| `starting` | `ioStarted` | `running` | none |
| `starting`, `running` | `ioFailed(r)` | `failed(r)` | `stopIO` |
| `starting`, `running` | `inputLost` | `waitingForInput` | `stopInputOnly` |
| `starting`, `running` | `outputLost` | `outputUnavailable` | `stopIO` |
| `starting`, `running` | `inputStalled` | `reconnecting(1)` | `stopInputOnly`, `scheduleRetry(2)` |
| `running` | `selectionChanged` | `starting` | `startIO` |
| `reconnecting(n)` | `retryTimerFired` | `reconnecting(n)` | `startIO` |
| `reconnecting(n)` | `ioStarted` | `running` | `cancelRetry` |
| `reconnecting(n)` | `inputStalled` | `reconnecting(n+1)` | `stopInputOnly`, `scheduleRetry(retryDelay(n+1))` |
| `reconnecting(n)` | `ioFailed` | `reconnecting(n+1)` | `scheduleRetry(retryDelay(n+1))` |
| `reconnecting(n)` | `inputLost` | `waitingForInput` | `stopInputOnly`, `cancelRetry` |
| `reconnecting(n)` | `outputLost` | `outputUnavailable` | `stopIO`, `cancelRetry` |
| `starting` | `selectionChanged` | `starting` | `startIO` |
| `waitingForInput` | `inputAvailable` | `starting` | `startIO` |
| `outputUnavailable` | `outputAvailable` | `starting` | `startIO` |
| `failed` | `inputAvailable` | `starting` | `startIO` |

`ioStarted` means audio is actually arriving: the engine (Task 12) sends it only after the input callback counter has advanced following a start, never merely because the units started. That is what keeps a present-but-dead input in `reconnecting` with a growing attempt number instead of flapping back to `running`.

- [ ] **Step 1: Write the failing tests** (`EngineStateTests`): one parameterised test with a case per table row asserting the exact next state and effects; `retryDelays` (`[1,2,3,4,9].map(retryDelay) == [2,4,8,10,10]`); `neverRestartsWithoutDevice` (from `waitingForInput`, the events `retryTimerFired`, `inputStalled` and `ioFailed` produce no `startIO`); `unlistedPairsAreNoOps` (`off` + `inputStalled` gives `off` and no effects).
- [ ] **Step 2:** `swift test --filter EngineStateTests`. Expected: build failure.
- [ ] **Step 3:** Implement `engineReduce` and `retryDelay`.
- [ ] **Step 4:** `swift test --filter EngineStateTests`. Expected: all pass.
- [ ] **Step 5:** Commit.

### Task 12: CoreAudio input and output, worker thread, watchdog

**Files:**
- Create: `Sources/RadioAudioIO/include/radio_audio_io.h`, `Sources/RadioAudioIO/radio_audio_io.c`, `Sources/RadioEngine/AudioIO.swift`, `Sources/RadioEngine/Engine.swift`, `Tests/RadioEngineTests/EngineTests.swift`
- Modify: `Package.swift` (C target `RadioAudioIO` depending on `RadioDSP`, linking `CoreAudio` and `AudioToolbox`; `RadioEngine` gains a dependency on it)

**Interfaces:**
- Consumes: `rdsp_ring`, `rdsp_chain`, `DeviceCatalog`, `resolve`, `engineReduce`.
- Produces (C):

```c
#define RAIO_ERR_RATE (-1)   /* input device could not be set to 48 kHz */

typedef struct raio raio;
raio *raio_create(rdsp_ring *capture, rdsp_ring *playback);
void  raio_destroy(raio *io);
int   raio_start(raio *io, unsigned int input_device_id, unsigned int output_device_id); /* 0, RAIO_ERR_RATE, or an OSStatus */
void  raio_stop(raio *io);
void  raio_stop_input(raio *io);
unsigned long long raio_input_callback_count(const raio *io);
unsigned long long raio_capture_overruns(const raio *io);
unsigned long long raio_playback_underruns(const raio *io);
float raio_input_peak(raio *io);    /* peak since the previous call */
float raio_output_peak(raio *io);
```

- Produces (Swift):

```swift
protocol AudioIO: AnyObject {
    func start(inputID: UInt32, outputID: UInt32) -> Int32
    func stop()
    func stopInput()
    var inputCallbackCount: UInt64 { get }
}
public protocol PermissionProviding: Sendable { func request() async -> Bool }
public struct EngineStats: Equatable, Sendable {
    public var captureFill: Int, playbackFill: Int
    public var overruns: UInt64, underruns: UInt64
    public var latencyMs: Int
}
@MainActor public final class Engine {
    public init(catalog: DeviceCatalog, permission: PermissionProviding)          // uses the real CoreAudio I/O
    init(catalog: DeviceCatalog, permission: PermissionProviding, io: AudioIO)    // internal; tests inject a fake
    public private(set) var state: EngineState
    public var onStateChange: ((EngineState) -> Void)?
    public var input: DeviceRef?
    public var output: OutputChoice
    public func start()
    public func stop()
    public func setParams(_ p: rdsp_params)
    public func levels() -> (input: Float, output: Float)
    public func stats() -> EngineStats
    func watchdogTick()          // internal, called every 250 ms and by tests
}
```

Approach, the parts the signatures do not determine:

- Input unit: `kAudioUnitSubType_HALOutput` with input enabled on element 1 and output disabled on element 0; device set with `kAudioOutputUnitProperty_CurrentDevice`; client format mono float32 at 48 000 Hz. If the device's nominal rate is not 48 000, set it; if that fails return `RAIO_ERR_RATE`.
- Output unit: a second HAL output unit on the output device; client format 48 000 Hz float32; the mono signal is copied to every output channel.
- Input callback: render into a preallocated buffer, write to the capture ring, count a short write as an overrun, bump the callback counter. Output callback: read the playback ring, zero-fill what is missing and count an underrun.
- Both units request 256-frame I/O buffers (`kAudioDevicePropertyBufferFrameSize`); if a device refuses, keep its default and log it.
- Worker thread (user-interactive priority): while the capture ring holds at least 256 frames, run `rdsp_chain_process` and write to the playback ring; otherwise sleep at most 2 ms. No signalling from the callbacks. It pre-fills the playback ring with 512 frames of silence on start.
- Backlog is bounded on both sides, so a clock mismatch in either direction shows up as a count instead of as growing delay: if the capture ring exceeds 2048 frames the worker drops it down to 256 and counts an overrun; if the playback ring holds more than 1024 frames the worker discards the blocks it produces, one overrun each, until the ring is back at the 512-frame pre-fill target (`raio_playback_discard`), so latency re-centres after a hiccup instead of ratcheting up.
- `raio_start` first stops anything still running, then starts both units, so the `startIO` effect is always a full restart (including after `stopInputOnly`).
- Before `startIO`, the engine resolves both devices; a missing input feeds `.inputLost` and a missing output feeds `.outputLost` instead of starting. `OutputChoice.systemDefault` resolves through `defaultOutputUID()`.
- `EngineStats.latencyMs` is the sum of both ring fills, the chain's `rdsp_chain_latency_frames`, and the latencies the two devices report, converted to milliseconds.
- An output that resolves to the same device as the input is treated as missing (the Digirig's outputs are the radio's transmit audio), so it feeds `.outputLost`.
- Watchdog: `watchdogTick()` every 250 ms. After a start returns 0 (in `starting` or `reconnecting`): feed `.ioStarted` on the first tick where `inputCallbackCount` has advanced, or `.inputStalled` if it has not advanced after four ticks (1 s). In `running`: feed `.inputStalled` if the count has not changed over two ticks.
- Catalog `onChange`: re-resolve and feed `.inputLost`, `.inputAvailable`, `.outputLost` or `.outputAvailable` as appropriate. If both devices still resolve but either differs from the one in use (for example the Mac's default output changed while following it), feed `.selectionChanged`. Setting `input` or `output` while running does the same.
- `raio_start` returning `RAIO_ERR_RATE` becomes `ioFailed(reason: "The radio interface must run at 48 kHz")`.
- Every 10 s, off the audio threads, log the `EngineStats`.

- [ ] **Step 1: Write the failing tests** (`EngineTests`, with a fake `AudioIO`, a fake `DeviceCatalog` and a fake `PermissionProviding`):

```swift
@Test func startsWhenEverythingIsPresent()   // start; fake counter advances; one watchdogTick() -> .running; fake start() called once with the resolved IDs
@Test func staysStartingUntilAudioArrives()  // start() returned 0 but the counter has not moved: state is still .starting after one tick
@Test func deniedPermissionNeverStartsIO()   // -> .permissionNeeded; fake start() never called
@Test func missingInputWaits()               // no input device -> .waitingForInput; start() never called
@Test func stallTriggersReconnect()          // running; counter frozen; two watchdogTick() -> .reconnecting(attempt: 1); stopInput() called
@Test func deadInputBacksOffWithoutFlapping() // counter never advances: four ticks -> .reconnecting(1); retry fires, four ticks -> .reconnecting(2); state is never .running
@Test func unplugGoesToWaiting()             // catalog drops the input and fires onChange -> .waitingForInput
@Test func replugResumes()                   // input returns, onChange, counter advances, tick -> .running
@Test func outputLostStops()                 // catalog drops the output -> .outputUnavailable; stop() called; start() not called for another device
@Test func outputSameAsInputIsRefused()      // output resolves to the input device -> .outputUnavailable; start() never called
@Test func defaultOutputChangeRestarts()     // following the system default; default UID changes, onChange -> start() called again with the new output ID
@Test func rateFailureIsReported()           // fake start() returns -1 -> .failed(reason: "The radio interface must run at 48 kHz")
@Test func stopAlwaysReturnsToOff()
```

- [ ] **Step 2:** `swift test --filter EngineTests`. Expected: build failure.
- [ ] **Step 3:** Implement `radio_audio_io.c`, a `CoreAudioIO` class wrapping it as `AudioIO`, and `Engine`.
- [ ] **Step 4:** `swift test --filter EngineTests`. Expected: 13 tests pass.
- [ ] **Step 5:** Commit.

### Task 13: `radiomonitor-cli run`, and the hardware test

**Files:**
- Modify: `Sources/radiomonitor-cli/main.swift`
- Create: `docs/engine-test-results.md`

**Interfaces:**
- Consumes: `Engine`, `CoreAudioDeviceCatalog`, `Profile`.
- Produces: `radiomonitor-cli run [--input <name>] [--output <name>|default] [--profile voice|cw|am|raw]`. Defaults: input `USB PnP Sound Device`, output `default`, profile `voice`. Prints `state=<state>` on every change and one stats line every 10 s. Ctrl-C stops cleanly.
- The CLI's `PermissionProviding` returns true without asking (a tool run from a terminal is covered by the terminal's own permission; confirm this holds in Step 2). The app will use `AVCaptureDevice.requestAccess(for: .audio)` in Phase 4.

- [ ] **Step 1:** Implement the `run` subcommand.
- [ ] **Step 2: Hardware test,** recording each result in `docs/engine-test-results.md`:
  1. Radio on, `swift run radiomonitor-cli run`: audio is heard within 2 s and `state=running` is printed.
  2. Unplug the Digirig: `state=waitingForInput` within 2 s, no crash. Plug it back in: `state=running` within 5 s and audio returns.
  3. Plug the Digirig into a different USB port and start again: it is found.
  4. Unplug the headphones (with `--output "External Headphones"`): `state=outputUnavailable`, and nothing plays from another output.
  5. Start WSJT-X while monitoring: it still receives audio from the Digirig.
  6. Set the Digirig to 44.1 kHz in Audio MIDI Setup and start: the device is set back to 48 kHz or the run fails with the 48 kHz message. Audio is never at the wrong pitch.
  7. Leave it running 30 minutes and paste the stats lines.
  8. Read `latencyMs` from the stats lines. Target: under 50 ms with no noise reduction (the spec's target). If it is over, record the breakdown (ring fills, device buffer sizes, device latencies).
  9. While monitoring with `--output default`, change the Mac's sound output in System Settings: audio moves to the new output within 2 s.
- [ ] **Step 3: Decide on drift.** Add a task for a fill-driven resampler before Phase 4 if step 7 shows any of: more than one overrun or underrun per 10 minutes; `playbackFill` or `captureFill` trending in one direction across the 30 minutes; `latencyMs` at the end more than 10 ms above its value at the start. Otherwise record "no drift correction needed".
- [ ] **Step 4:** Commit. At this point the terminal command is a working replacement for the old `sox` job.

---

## Phase 3: Noise reduction in the chain (outline; plan in detail after the spike)

> Planned in detail and built: `docs/superpowers/plans/2026-12-11-live-noise-reduction.md` (Tasks 14–19). The watchdog actually built (Task 12 final fix wave) watches the input callbacks, the output callbacks and the worker's processed blocks; a stall in any of them while running leads to reconnecting or a failure with a reason.

- FIRST (required by final review, ruling R18): `raio_stop` must not block forever on a hung worker. Worker sets an atomic `worker_done` before returning; `raio_stop` waits up to ~250 ms, then joins, or on timeout detaches and marks the io poisoned (`raio_start` returns an error, `raio_destroy` leaks rather than frees). Test with a fake engine whose `process` never returns.
- NR engine hand-off (final review I2): an atomic pending-engine slot the worker swaps in at block start, and an atomic retired-engine slot the control thread drains and destroys under the same FFTW lock used for creation (FFTW plan destruction is not thread-safe either). Installing the same engine twice is a use-after-free: forbid it. Crossfade on NR on/off and on compare, since NR adds a 2456-frame path delay.
- Carry the Task 7 deferred tests: set_strength on change, destroy on swap, reset on re-enable, multi-writer, delay across the ring wrap.
- Update the Task 12 watchdog/AudioIO text to the output/worker watchdog actually built (final fix wave).

- Add a separate target that wraps the winning engine as an `rdsp_nr_engine`, keeping GPL code out of `RadioDSP`. For NNR: `rdsp_nr_engine *rdsp_nnr_create(int model_slot)`, built on `create_nnr` exactly as the spike did, with the build method (CMake static library or a package C target) chosen from what the spike learned.
- Create the engine off the worker thread and hand it over with `rdsp_chain_set_nr_engine`. FFTW's planner is not thread-safe; hold one lock around creation.
- `set_strength` maps 0…100 linearly onto a mask floor of −10…−50 dB.
- If the engine cannot be created, audio keeps flowing with noise reduction off and the app shows the reason (the "Problem" state in spec section 6.4).
- Tests: a steady 1 kHz carrier drops at least 15 dB; `latency_frames` equals `getDelay_nnr`; every fixture produces finite output at `rtf` ≤ 0.25; switching the engine on and off does not click (short fade).
- Hardware check: `latencyMs` with noise reduction on is under 150 ms (the spec's budget).
- Extend `radiodsp-cli` and `radiomonitor-cli` with `--nr standard|premium|off` and `--strength`.

## Phase 4: The app (outline; plan in detail after the designs are approved)

- `App/project.yml` for xcodegen: bundle ID `com.chris.RadioMonitor`, `LSUIElement` true, `NSMicrophoneUsageDescription` "Radio Monitor plays your radio's receive audio through this Mac.", entitlement `com.apple.security.device.audio-input`, hardened runtime, signed with the Mac's Apple Development identity, deployment target 26.0, depending on the local `RadioCore` package.
- An observable `AppModel` on the main actor that owns the `Engine` and exposes what the panel in spec section 10 shows: state, on/off, profiles and the selected one, the current profile's editable values, volume, compare, input and output levels, delay in ms, noise-reduction engine name, device choices, and the two start-up settings.
- `MenuBarExtra` with `.menuBarExtraStyle(.window)`; the label view renders the icon for the current state; the panel and settings window are built from the approved designs.
- Every state in spec section 6.4 has a panel view, including "Permission needed" with a button that opens System Settings.
- Tests: `AppModel` against a fake engine (profile switch sends the right `rdsp_params`; editing a control updates the stored profile; hold-to-compare sets and clears `compare`).

- Found in the first hardware test: macOS can leave the radio interface's input volume at 0 (it did on first use and again on a new USB port), which makes the radio silent while everything reports "Monitoring". The app reads `kAudioDevicePropertyVolumeScalar` (input scope) on the radio interface at start and on device changes; if it is 0 or very low, the panel says so and offers a one-click fix that sets it to 60%.
- The G90 must be in U-D mode for receive audio to reach the Digirig; the first-run and "no audio" help text should say so.

## Phase 5: Finish (outline)

- Demo for gauging interest (owner, 2026-12-11): screenshots of the icon, panel (monitoring and a needs-attention state) and Settings, and a short screen-recorded video with the radio audio captured, showing on/off, a weak signal with noise reduction off then on, the bypass shortcut, and unplug/replug recovery. Check frames for personal details before sharing. If people want the app itself, it must be offered with source under the GPL (spec section 7).
- Repo ready to go public, done with the demo stage (owner, 2026-12-11; the owner decides when to flip it public):
  - a README with what it does, screenshots, the video link, requirements (G90 or any rig with a USB sound interface, macOS 26, Apple silicon), build steps and credits;
  - a `COPYING` file with the GPL-3.0 text, and licence headers checked;
  - a scan of the whole history for secrets and personal details (commit author email, paths with the username, the station call sign, anything in docs/);
  - recordings stay out of git (`Fixtures/raw/` is ignored);
  - remove or rewrite the internal process notes that would confuse a visitor;
  - a release build attached to a GitHub release, with notes on Gatekeeper (the app is signed for development, not notarised).

- Persist settings and profiles; "Open at login" through `SMAppService.mainApp`, off by default; "Start monitoring when the app opens", off by default.
- Install to `/Applications`; confirm the audio-input permission survives a rebuild.
- A 24-hour soak test with at least one unplug and replug.
- Clock drift (overnight CLI run 2026-12-11/12): 10 underruns in 15.4 hours, evenly spaced about 80 minutes apart, latency flat. Decide whether to add drift correction before the soak (`docs/engine-test-results.md`, "Overnight run").
- Hand checks left from the Phase 4 run-through: open at login, dark mode (after the fix wave), the VoiceOver title, switching the Mac's sound output (including the Digirig becoming the Mac's output), and NR on/off and strength rows for the results table.
- Engine side of review M4: `Engine.resolvedOutput` refuses only the selected input device as an output. Make it also refuse the radio interface by name and manufacturer, so the Digirig can never be played to when another input is selected (receive-only).
- Deferred from the Phase 4 final review, for the owner: whether ⌥-only and ⌃-only global shortcuts should be refused; a visible hint when the bypass shortcut fails to register at launch.
- With the owner's go-ahead only: remove `~/bin/radio-monitor`, `~/Library/LaunchAgents/com.chris.radio-monitor.plist` and `/tmp/radio-monitor.launchd.log`.

## Next version (owner, 2026-12-12)

- First feature: the notch card becomes **Off / Manual / Auto**. Manual shows a frequency slider (default 1000 Hz, about 200–3000 Hz), saved per profile. Auto uses WDSP's automatic notch (`anf`, already compiled into `CWDSP`) to find and follow steady tones; it starts off and is not offered in CW, because it would remove the CW signal. Closes the spec §10 gap ("Notch: on/off and frequency"). Judge Auto by ear on a net with a carrier before keeping it.

## Later (not planned)

- Premium NNR: revisit if filters change or other models are added (owner, 2026-12-11: the difference from Standard is small to their ear, so it stays "Experimental" for now).
- flrig: read the radio's mode over flrig's XML-RPC interface and switch profile automatically. The method names and port must be checked against a running flrig; it was not running when this was written.
- NNR's CW models (they expect 200–3000 Hz input with the narrow filter applied afterwards).
- More engines behind the same interface: AUSoundIsolation, RNNoise, DeepFilterNet3, libspecbleach.
- Reusing `RadioDSP` on the NUC for the monitoring and transcription project.
