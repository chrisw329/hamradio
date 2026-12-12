# Live Noise Reduction (Phase 3) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Put WDSP NNR (Premium by default) into the live filter chain so the owner hears neural noise reduction on the radio, can switch it on and off and change strength and model without clicks, and a hung noise-reduction engine can never freeze the app.

**Architecture:** This continues `docs/superpowers/plans/2026-12-10-radio-monitor-app.md` (Tasks 1–13 are done on branch `feat/core`; task numbers continue at 14). The vendored WDSP compiles as a SwiftPM C target `CWDSP`. A small GPL C target `RadioNNR` wraps it as an `rdsp_nr_engine`. The chain's engine hand-off changes from "call on the worker" to an atomic pending/retired pair, so the control side creates and frees engines and the worker only swaps pointers. The Swift `Engine` owns model choice, creation off the main actor, and the status shown to the user.

**Tech Stack:** C11, Swift 6, SwiftPM, Swift Testing, WDSP 2.11 (vendored), FFTW 3 (Homebrew static `libfftw3.a`).

**Spec:** `docs/superpowers/specs/2026-12-10-radio-monitor-app-design.md`. Owner decisions on 2026-12-11 supersede it where they differ: NNR is a go; the default model is **Premium**; the app follows the Mac's sound output. `docs/spike-results.md` has the measurements this plan relies on (delay 2456 frames, create ≈ 44 ms, rtf 0.10 Standard / 0.22 Premium in Release).

## Global Constraints

- All Global Constraints of the 2026-12-10 plan still apply (macOS 26.0, arm64, `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, mono 48 000 Hz float32 blocks of 256, no allocation/locks/logging on CoreAudio callback threads, Swift Testing, commit per task on `feat/core`, never push `main`).
- `RadioDSP` stays free of Apple and GPL dependencies. GPL code lives only in `Vendor/wdsp` (target `CWDSP`) and `Sources/RadioNNR`.
- `Vendor/wdsp` is never edited. All build flags live in `Package.swift`.
- The worker thread never allocates, frees, locks or calls into FFTW planning. Engines are created and freed only on non-worker threads, and every NNR create and destroy holds one process-wide lock (FFTW's planner is not thread-safe).
- NNR buffers are interleaved double (I = signal, Q = 0), `create_nnr(1, 0, 256, in, out, 48000, floor_db, 1)`, `in != out`.
- Strength 0…100 maps linearly onto mask floor −10…−50 dB: `floor_db = -10 - 0.4 * strength`. Default strength 38 (−25.2 dB).
- Model slots: Standard = 0, Premium = 1. Default model: Standard (owner, 2026-12-11; Premium is offered as "Experimental"). CW slots (2, 3) are not used.
- Noise reduction is voice-only: the CW, AM and Raw profiles keep `nrOn: false`.
- Delay budget with noise reduction on: `latencyMs` under 150.
- Timing-sensitive tests (wall-clock bounds) live in suites marked `.serialized` and are run alone with `--no-parallel`; they are never part of a `--sanitize=thread` run.
- Subagents never start, stop or rebuild-over a running `radiomonitor-cli`, and never play audio; the controller owns the live monitor and the hardware checks.

## Review Focus

1. Premium's slowest block is longer than the playback cushion (512-frame pre-fill, 10.7 ms), giving periodic dropouts even though the average CPU is fine. Task 16 `premiumWorstBlockFits`; Task 18 check 13.
2. Turning noise reduction on or off, or changing model while it is on, clicks (the NR path is 51 ms behind the dry path). Task 15 `nrToggleHasNoStep`, `engineSwapWhileOnHasNoStep`.
3. The engine cannot be created (FFTW or model failure): audio must keep flowing with noise reduction off and the status must say why. Task 17 `factoryFailureKeepsAudio`.
4. The worker hangs inside NNR: stopping must return quickly, the app must report it, and nothing may free memory the hung thread still uses. Task 14 `hungWorkerStopIsBounded`.
5. Rapid model switching (offers faster than the worker takes them): every engine freed exactly once, none on the worker. Task 15 `rapidOffersFreeEveryEngineOnce`.

---

### Task 14: Bounded worker stop (ruling R18)

**Files:**
- Modify: `Sources/RadioAudioIO/radio_audio_io.c`, `Sources/RadioAudioIO/include/radio_audio_io.h`
- Modify: `Sources/RadioEngine/AudioIO.swift` (`CoreAudioIO.deinit`), `Sources/RadioEngine/Engine.swift` (reason text)
- Test: `Tests/RadioEngineTests/WorkerStopTests.swift` (suite `.serialized`)

**Interfaces:**
- Produces (header):
  - `#define RAIO_ERR_HUNG (-2)`: `raio_start` on a poisoned io; it touches nothing and returns this.
  - `int raio_is_poisoned(const raio *io);`
  - `int raio_test_start_worker(raio *io);`: tests only. Starts the worker alone (no audio units) with audio already flowing, so the worker processes whatever is written to the capture ring. Returns 0 or an errno.
  - `raio_stop`: sets `worker_run` false, then waits up to 250 ms (1 ms sleeps) for an atomic `worker_done` that the worker sets as its last action. Then `pthread_join`. On timeout: `pthread_detach`, mark poisoned, return. `raio_destroy` on a poisoned io returns without freeing anything.
- `CoreAudioIO.deinit`: if `raio_is_poisoned(io)`, leak `io`, the chain and both rings (the hung thread may still touch them).
- `Engine`: `start` returning `RAIO_ERR_HUNG` → `ioFailed(reason: "Audio processing stopped responding. Quit and reopen Radio Monitor.")`.

- [ ] **Step 1: Write the failing tests** in `WorkerStopTests.swift`, against the real `raio` with rings and a chain made in the test:
  - `hungWorkerStopIsBounded`: install a fake NR engine (offered through the existing `rdsp_chain_set_nr_engine` before the worker starts; Task 15 replaces that call later) whose `process` spins with `usleep(1000)` until a test-global atomic flag is released. Set `nr_on = 1`, `raio_test_start_worker`, write 256 frames to the capture ring, wait until the engine reports it has been entered. Then time `raio_stop`: `#expect(elapsed < 0.6)`, `#expect(raio_is_poisoned(io) == 1)`, `#expect(raio_start(io, 0, 0) == RAIO_ERR_HUNG)`. Release the flag. Do not destroy the io, chain or rings.
  - `normalWorkerStopsCleanly`: no engine. `raio_test_start_worker`, write 1024 frames, wait until `raio_blocks_processed >= 4`, `raio_stop` takes under 0.3 s, `raio_is_poisoned == 0`, and `raio_destroy` succeeds.
- [ ] **Step 2: Run** `swift test --no-parallel --filter WorkerStopTests`. Expected: FAIL (symbols missing).
- [ ] **Step 3: Implement** the header items above in `radio_audio_io.c`. `worker_done` is cleared before `pthread_create` in both start paths.
- [ ] **Step 4: Implement** the `CoreAudioIO.deinit` and `Engine` reason changes. Add an `EngineTests` case `hungStartFails`: the fake `AudioIO` returns -2 from `start` → state `.failed(reason:)` with the exact text above.
- [ ] **Step 5: Run** `swift test`. Expected: all pass (previous 42 engine + 27 DSP tests, plus the new ones).
- [ ] **Step 6: Commit** `fix(audio-io): bounded worker stop; poison io on a hung worker (R18)`.

### Task 15: Engine hand-off across threads, and click-free switching

**Files:**
- Modify: `Sources/RadioDSP/include/radiodsp.h`, `Sources/RadioDSP/chain.c`, `Sources/RadioAudioIO/radio_audio_io.c` (one call to `rdsp_chain_reset_audio` in `raio_start`)
- Modify: `Tests/RadioDSPTests/ChainTests.swift` (move existing engine tests to the new API), `Tests/RadioEngineTests/WorkerStopTests.swift` (the install call)
- Test: `Tests/RadioDSPTests/ChainEngineTests.swift`

**Interfaces:**
- Removes: `rdsp_chain_set_nr_engine`.
- Produces (header; replace the engine section's comments accordingly):
  - Engines are heap objects (`malloc`'d `rdsp_nr_engine`). Offering one transfers ownership to the chain.
  - `void rdsp_nr_engine_free(rdsp_nr_engine *e);`: calls `destroy(state)` if set, then `free(e)`. NULL is ignored. Never call it on the worker.
  - `rdsp_nr_engine *rdsp_chain_offer_nr_engine(rdsp_chain *c, rdsp_nr_engine *e);`: one control thread at a time, never the worker. Puts `e` in an atomic pending slot and returns the engine it displaced there (offered earlier, never taken by the worker; the caller frees it), or NULL. `e` must not be NULL. To remove noise reduction, offer an engine whose `process` is NULL.
  - `rdsp_nr_engine *rdsp_chain_take_retired_nr_engine(rdsp_chain *c);`: same control thread. Returns an engine the worker has swapped out, or NULL. The caller frees it with `rdsp_nr_engine_free`, off the worker.
  - Worker, at block start, after picking up params: if the pending slot is non-NULL **and** the retired slot is NULL, exchange pending with NULL. If the new pointer equals the installed one, ignore it (offering the installed engine again is a no-op, not a use-after-free). Otherwise the installed engine moves to retired, the new one is installed: read `latency_frames` once (clamped 0…`RDSP_MAX_DELAY`), call `set_strength(current strength)` and `reset`.
  - `rdsp_chain_destroy` frees the installed, pending and retired engines (the caller has stopped the worker).
  - Header text must say that `set_strength`, `reset` and `process` run on the worker inside `rdsp_chain_process`, and that `set_params` is lock-free for up to 7 concurrent writers.
- Click-free switching (spec 6.4 sub-states; Review Focus 2). The chain's output is one of three paths: **dry** (the processed path before noise reduction), **nr** (engine output), **compare** (delay-matched raw, as today). On a block where the selected path differs from the previous block's, or where the engine was swapped while noise reduction is on, the output is a linear crossfade across that one block from the old path's buffer to the new one: `out[i] = old[i] * (1 - w) + new[i] * w` with `w = (i + 1) / 256`. Both buffers are computed for that block. When turning noise reduction off, the engine runs one last block. When swapping engines while on, the outgoing engine runs this block, then the incoming one, and only then is the outgoing one retired. Turning on resets the engine, so its first ~51 ms are silence: the fade goes dry → silence → delayed audio, which is intended. A change of the compare delay while `compare` is held (NR toggled or engine swapped during compare) is also a path change and is crossfaded the same way.
- `void rdsp_chain_reset_audio(rdsp_chain *c);`: any thread; sets an atomic flag the worker acts on at the next block start: clears the compare delay line, resets the installed engine (`reset`) and the filter states. `raio_start` calls it before starting the worker, so no pre-restart audio plays after a replug or an output switch.

- [ ] **Step 1: Write the failing tests** in `ChainEngineTests.swift`. Fake engines are `malloc`'d `rdsp_nr_engine`s whose state counts calls (as in `ChainTests.swift`'s `FakeEngineState`), plus a `destroyCalls` counter:
  - `offeredEngineInstallsOnNextBlock`: offer → `latency_frames` not yet read → one `rdsp_chain_process` → `processCalls == 1` (with `nr_on`), `rdsp_chain_latency_frames == fake latency`.
  - `swapRetiresOldEngine`: install A, offer B, process one block → `take_retired == A`, A's `destroyCalls == 0` until the test frees it.
  - `pendingWaitsWhileRetiredUntaken`: install A, offer B, process (A retired), offer C, process → C is not installed (B still runs) until `take_retired` is called, then the next block installs C.
  - `offerDisplacesUntakenPending`: offer A, offer B before any block → the second offer returns A.
  - `reofferingInstalledEngineIsIgnored`: install A, offer A again, process → `take_retired == NULL`, A still processes.
  - `rapidOffersFreeEveryEngineOnce`: one writer thread offers 200 engines (freeing what each offer returns, and draining retired each time), while the worker thread processes 2000 blocks. Then destroy the chain → the sum of `destroyCalls` across all 200 engines is exactly 200, and none was destroyed on the worker (record `pthread_self` in `destroy`).
  - `setStrengthCalledOnChange` (Task 7 deferral): changing `nr_strength` calls `set_strength` once with the new value, and not again when other params change.
  - `resetOnReEnable` (Task 7 deferral): `nr_on` 1 → 0 → 1 calls `reset` once more.
  - `compareDelayAcrossWrap` (Task 7 deferral): with latency 2456, run enough blocks to wrap the delay line twice; the compare output equals the input from 2456 frames earlier, bit-exact (peak ≤ 0.5, gains 0 dB).
  - `multiWriterParams` (Task 7 deferral): 4 threads `set_params` 10 000 times each while the worker processes. Writer k only ever writes `nr_strength = k * 10 + 1`; a fake engine records every `set_strength` value and the test checks each one is a value some writer wrote. Afterwards the test thread sets one final params value, and after one block it is the one applied.
  - `nrToggleHasNoStep`: 200 Hz sine at 0.5 in, all stages off except NR, fake engine with latency 0 whose output is all zeros. Toggle `nr_on` 0 → 1 → 0. Over the whole output, `max |out[i] - out[i-1]| < 0.02` (a hard switch would jump up to 0.5).
  - `engineSwapWhileOnHasNoStep`: the same signal; engine A passes input through, engine B outputs zeros; swap A → B while on → same bound.
  - `compareToggleHasNoStep`: the same bound when toggling `compare` with NR on (pass-through engine, latency 2456), and when toggling `nr_on` while `compare` is held.
  - `resetAudioClearsHistory`: feed 1 s of a 0.5 sine with compare on and latency 2456, call `rdsp_chain_reset_audio`, feed zeros: every output sample of the next 2456 frames is 0, and the engine's `resetCalls` went up by 1.
- [ ] **Step 2: Run** `swift test --filter ChainEngineTests`. Expected: FAIL.
- [ ] **Step 3: Implement** the hand-off and crossfade in `chain.c`. Move the existing tests in `ChainTests.swift` (`compareMatchesEngineDelay`, `nrOnWithoutEngineIsOff`) and Task 14's test to the offer API.
- [ ] **Step 4: Run** `swift test`. Expected: all pass.
- [ ] **Step 5: Run** `swift test --sanitize=thread --filter "ChainEngineTests|ChainTests"` (no timing suites). Expected: no reports.
- [ ] **Step 6: Commit** `feat(dsp): cross-thread NR engine hand-off with click-free switching`.

### Task 16: Build WDSP in the package, and the NNR engine

**Files:**
- Modify: `Package.swift`
- Create: `Sources/RadioNNR/include/radionnr.h`, `Sources/RadioNNR/nnr_engine.c`
- Test: `Tests/RadioNNRTests/NNRTests.swift` (suite `NNRTests`) and `Tests/RadioNNRTests/NNRTimingTests.swift` (suite `NNRTiming`, `.serialized`)
- Modify: `Vendor/README.md` (outside the verbatim copy: note how the package builds it, and point at `wdsp/AETHERSDR-PATCHES.md`, a parked Task 2 minor)

**Interfaces:**
- `Package.swift`:
  - Target `CWDSP` at `path: "Vendor/wdsp"`, `sources: ["upstream", "port/wdsp_port.c"]`, `exclude: ["upstream/snoop.c"]` plus the non-source files SwiftPM complains about, `publicHeadersPath: "include"`.
  - `cSettings`: header search paths `upstream` and `port/include`, and `.unsafeFlags(["-std=gnu11", "-O3", "-w", "-include", "wdsp_port.h"])`. That mirrors `Vendor/wdsp/CMakeLists.txt`'s non-Windows branch, and `-O3` keeps it fast in debug test builds.
  - `linkerSettings: [.unsafeFlags(["/opt/homebrew/lib/libfftw3.a"])]`: static, so the app carries no Homebrew dylib.
  - Target `RadioNNR` depends on `CWDSP` and `RadioDSP`, with `-O3`. Test target `RadioNNRTests`.
  - If the package build of `CWDSP` cannot be made to work within two attempts at the flags, fall back to building `libaether_wdsp.a` with the existing CMake (`Spike/CMakeLists.txt` pattern) from a script `scripts/build-wdsp.sh` and linking it through `unsafeFlags`. Record the choice as a ruling.
- `radionnr.h` (GPL-3.0-or-later header comment):
  - `#define RDSP_NNR_STANDARD 0` and `#define RDSP_NNR_PREMIUM 1`.
  - `rdsp_nr_engine *rdsp_nnr_create(int model);`: `malloc`'d engine, or NULL if allocation fails, `create_nnr` fails, or `setModel_nnr` returns a slot other than `model`. Not for the worker. It holds the process-wide NNR lock (a static `pthread_mutex_t`) around `create_nnr`, and the engine's `destroy` holds the same lock around `destroy_nnr`.
  - Callbacks: `latency_frames` → `getDelay_nnr`; `set_strength(s)` → `setMaskFloor_nnr(-10 - 0.4 * s)`; `reset` → `flush_nnr`; `process` converts 256 floats to interleaved doubles in a preallocated input buffer, calls `xnnr(nnr, 0)`, and copies I out of a separate output buffer.

- [ ] **Step 1: Write the failing tests** in `NNRTests.swift`:
  - `createsBothModels`: Standard and Premium create non-NULL, `latency_frames == 2456`, then free.
  - `carrierDrops15dB`: a steady 1 kHz sine at 0.3 for 3 s through Premium at strength 38. RMS of the last 1 s of output ≤ input RMS − 15 dB.
  - `outputFiniteOnFixtures` (enabled only if `Fixtures/raw/voice-strong.wav` exists): the first 10 s of every `Fixtures/raw/*.wav` through each model, all samples finite. Use the WAV reader `radiodsp-cli` uses, or AVAudioFile in the test.
  - In `NNRTiming`: `rtfFits`: 10 s of white noise at 0.1. Standard total time ≤ 0.25 × 10 s and Premium ≤ 0.35 × 10 s, measured in the test build.
  - In `NNRTiming`: `premiumWorstBlockFits`: over the same 10 s, the slowest single `process` call with Premium is under 8 ms. Print the max and the mean; record both in `docs/spike-results.md` under a "Live engine" heading.
  - `concurrentCreateIsSafe`: 4 threads each create and free 3 engines concurrently. All succeed (exercises the lock).
- [ ] **Step 2: Run** `swift test --filter NNRTests`. Expected: FAIL.
- [ ] **Step 3: Add** the targets to `Package.swift` and get `swift build` clean.
- [ ] **Step 4: Implement** `nnr_engine.c`.
- [ ] **Step 5: Run** `swift test --skip NNRTiming` (all pass), then `swift test --no-parallel --filter NNRTiming` alone (all pass). If `premiumWorstBlockFits` fails, do not change the bound and do not change buffer sizes: report DONE_WITH_CONCERNS with the measured max; the controller decides with the hardware check (Task 18 check 13).
- [ ] **Step 5a: App-build smoke test.** In a scratch directory outside the repo, write a minimal xcodegen `project.yml` for a macOS 26 app target `NNRSmoke` that depends on the local package (`packages: RadioCore: path: <repo root>`) product `RadioNNR` (add a `.library(name: "RadioNNR", targets: ["RadioNNR"])` product), with a `main.swift` that calls `rdsp_nnr_create(1)` and frees it. `xcodegen generate` then `xcodebuild -scheme NNRSmoke build`. Expected: BUILD SUCCEEDED, and `otool -L` on the built binary lists no `libfftw3` dylib. If Xcode rejects the `unsafeFlags`, take the CMake fallback above. Record the result in the report; delete the scratch directory.
- [ ] **Step 6: Commit** `feat(nnr): build WDSP in the package; NNR as an rdsp_nr_engine`.

### Task 17: Noise reduction in the engine and both command-line tools

**Files:**
- Modify: `Package.swift` (`RadioEngine` depends on `RadioNNR`)
- Create: `Sources/RadioEngine/NoiseReduction.swift`
- Modify: `Sources/RadioEngine/AudioIO.swift`, `Sources/RadioEngine/Engine.swift`, `Sources/radiomonitor-cli/main.swift`, `Sources/radiodsp-cli/main.swift`
- Test: `Tests/RadioEngineTests/NoiseReductionTests.swift`

**Interfaces:**
- `NoiseReduction.swift`:
  - `public enum NRModel: String, Codable, Sendable, CaseIterable { case standard, premium }`, with `displayName` `"NNR Standard"` / `"NNR Premium"` and `slot` 0 / 1. `public static let defaultModel = NRModel.premium`.
  - `public enum NRStatus: Equatable, Sendable { case loading(NRModel), ready(NRModel), failed(reason: String) }`.
  - `protocol NREngineFactory: Sendable { func make(_ model: NRModel) -> EngineBox? }`. `EngineBox` is a `@unchecked Sendable` wrapper of `UnsafeMutablePointer<rdsp_nr_engine>`. `struct NNRFactory: NREngineFactory` calls `rdsp_nnr_create`.
- `AudioIO` protocol gains `func offerNREngine(_ e: EngineBox) -> EngineBox?` and `func takeRetiredNREngine() -> EngineBox?`. `CoreAudioIO` forwards them to the chain.
- `Engine`:
  - `public var nrModel: NRModel` (default `.premium`).
  - `public private(set) var nrStatus: NRStatus`.
  - `public var onNRStatusChange: ((NRStatus) -> Void)?`.
  - `init(..., nrFactory: NREngineFactory = NNRFactory())` on both initialisers.
  - On the first `start()`, and whenever `nrModel` changes: status `.loading(model)`, then create in `Task.detached`. Back on the main actor, drop the result if a newer request superseded it (a generation counter; free the dropped engine off-main). Otherwise offer it, free whatever the offer displaced off-main, and set `.ready(model)`. On a NULL result: `.failed(reason: "Noise reduction could not start")`. Audio keeps flowing, because the chain treats `nr_on` without an engine as off.
  - Each watchdog tick drains `takeRetiredNREngine()` and frees off-main.
  - `stop()` does not free the installed engine (it stays warm for the next start).
- `radiomonitor-cli run`:
  - `--nr off|standard|premium` (default `premium`). `off` forces `nr_on = 0` whatever the profile says.
  - `--strength 0..100` overrides the profile's strength.
  - Prints `nr=<status>` on each status change.
  - The "not available yet" note goes.
- `radiodsp-cli`: the same two flags. It creates the engine synchronously with `rdsp_nnr_create`, offers it before the first block, and frees retired and leftover engines at the end. Usage text is updated, including the parked Task 8 minor: "overrides enable".

- [ ] **Step 1: Write the failing tests** in `NoiseReductionTests.swift`, with the fake `AudioIO` from `EngineTests` extended to record offers, and a fake factory:
  - `startLoadsDefaultPremium`: `start()` → status `.loading(.premium)` → (await) `.ready(.premium)`, and the fake io received exactly one offer.
  - `modelChangeOffersNewEngine`: ready Premium, set `.standard` → second offer, status `.ready(.standard)`.
  - `staleCreationIsDropped`: the factory is slow for Premium. Switch to Standard before it returns → only Standard is offered, and the Premium engine is freed.
  - `factoryFailureKeepsAudio`: the factory returns nil → `.failed(reason: "Noise reduction could not start")`, and the engine state still reaches `.running` with the fake io.
  - `retiredEnginesAreFreed`: the fake io hands back a retired engine → after one `watchdogTick()` and an await, that engine's destroy count is 1.
- [ ] **Step 2: Run** `swift test --filter NoiseReductionTests`. Expected: FAIL.
- [ ] **Step 3: Implement** `NoiseReduction.swift`, the `AudioIO` additions and the `Engine` changes.
- [ ] **Step 4: Implement** the CLI flags.
- [ ] **Step 5: Run** `swift test`. Expected: all pass. Then run `swift build -c release` (the controller stops its live monitor before this task is dispatched), and `.build/release/radiodsp-cli` on `Fixtures/raw/voice-weak.wav` with `--nr premium` and with `--nr off`. Expected: both write a file, and the NR one is quieter on its first 2 s of noise.
- [ ] **Step 6: Commit** `feat(engine): live NNR with model choice and status; CLI --nr/--strength`.

### Task 19: Real-time worker thread, and block timing in the stats (added after hardware run 1)

Hardware run 1 (Premium, 10.7 min) failed check 13 with 24 underruns and 2 overruns, mostly in one burst. Live, the worker spent about 44% of its time in NNR, against rtf 0.22 offline. The worker is a plain pthread at `QOS_CLASS_USER_INTERACTIVE`, which macOS is free to run slowly or on an efficiency core between bursts.

**Files:**
- Modify: `Sources/RadioAudioIO/radio_audio_io.c`, `Sources/RadioAudioIO/include/radio_audio_io.h`, `Sources/RadioEngine/AudioIO.swift` (`EngineStats`, `stats()`), `Sources/radiomonitor-cli/main.swift` (stats line)
- Test: `Tests/RadioEngineTests/WorkerStopTests.swift` (suite `.serialized`)

**Interfaces:**
- The worker becomes a real-time thread. On the worker thread itself, at start:
  - set the Mach time-constraint policy sized to one 256-frame block at 48 kHz (period 5.333 ms; computation about 2.5 ms; constraint the full period; preemptible);
  - join the output device's audio workgroup (`kAudioDevicePropertyIOThreadOSWorkgroup` → `os_workgroup_join`), and leave it on the worker thread before the worker returns.

  Confirm every API name and type in the macOS 26 SDK headers before using it. If no output device is involved (`raio_test_start_worker`), skip joining. A failure to set the policy or join is logged once from the control thread (`os_log`, never on the worker) and is not fatal.
- Task 14's bounded stop, detach and poison must behave exactly as before. A hung worker never leaves the workgroup, and that is acceptable because it is leaked.
- Block timing: the worker measures each `rdsp_chain_process` call with `mach_absolute_time`, with no allocation or locks. It keeps the max since the last read, plus a running sum and count, in atomics. `void raio_block_time_us(raio *io, int *max_us, int *mean_us);` reads both values and resets them (control thread).
- `EngineStats` gains `blockMaxUs: Int` and `blockMeanUs: Int`. The CLI stats line appends `blockMaxUs=… blockMeanUs=…`.

- [ ] **Step 1: Write the failing tests.**
  - `blockTimesAreReported`: `raio_test_start_worker` with a fake engine that spins for about 1 ms per block. Write 2560 frames, wait for 10 blocks. `raio_block_time_us` gives a max ≥ 900 and a mean ≥ 900, and a second read straight after gives max 0.
  - The existing `hungWorkerStopIsBounded` and `normalWorkerStopsCleanly` still pass unchanged.
- [ ] **Step 2: Run** `swift test --no-parallel --filter WorkerStopTests`. Expected: the new test fails.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test --no-parallel --filter WorkerStopTests` and `swift test --skip WorkerStopTests --skip NNRTiming`. Expected: all pass. Do not run `radiomonitor-cli run`, and do not build release; the controller does both.
- [ ] **Step 5: Commit** `perf(audio-io): real-time worker in the device's audio workgroup; block timing in stats`.

### Task 18: Hardware check with noise reduction on (the controller runs this, not a subagent; the radio must be on in U-D or L-D with signals present)

**Files:**
- Modify: `docs/engine-test-results.md` (new section "Phase 3 checks"), `docs/superpowers/specs/2026-12-10-radio-monitor-app-design.md` (Voice profile row: model is a global setting, default Premium, 2026-12-11), and the 2026-12-10 plan's Phase 3 outline (point to this plan) and Task 12 watchdog text (parked: describe the input/output/worker watchdog actually built).

- [ ] **Step 1 (after Task 19):** `swift build -c release`, then run `.build/release/radiomonitor-cli run --profile voice --nr premium` on the live radio.
  - **Check 12:** `latencyMs` < 150.
  - **Check 13:** over 10 minutes, `underruns` grows by at most 1 and `overruns` by at most 1.
  - **Check 14:** `ps -o %cpu` for the process is < 40.
  - **Check 15:** the same run with `--nr standard`.

  Record the numbers.
- [ ] **Step 2 (owner, optional):** the owner listens for a minute with `--nr premium`, then with `--nr off`, and says whether it sounds like the tour. Record the verdict.
- [ ] **Step 3:** Update the spec and the old plan as listed above.
- [ ] **Step 4: Commit** `test: Phase 3 hardware checks with NNR on` and push `feat/core`.
