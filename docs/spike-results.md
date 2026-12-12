# Spike results

## nnr-spike measurements (synthetic, M4 Mac mini)

Input: 30 s, 48 kHz mono, 1 kHz tone (vol 0.1) mixed with white noise (vol 0.01). Default floor (-25 dB). One run each.

| model | create_ms | delay_frames | rtf |
|-------|-----------|--------------|--------|
| 0 | 48.211 | 2456 | 0.11587 |
| 1 | 45.101 | 2456 | 0.22948 |

Release build (-O). The first numbers (rtf 0.412 / 0.912, create 54 ms) were from an unoptimised build
(empty CMAKE_BUILD_TYPE) and should be disregarded.

Notes: model 1 costs about 2x model 0 (rtf 0.23, well under real-time on one core); the
measured loop is `xnnr` only. Delay is 2456 frames (about 51 ms) for both.

## Engaged check

Passed. 1 kHz tone plus noise, `--model 0 --floor -40`: RMS (after 5 s) in 0.035473, out 0.000318,
ratio 0.009 (threshold 0.18). NNR is not passing audio through. Note this synthetic input is
noise-reduction friendly (the tone is removed as well), so it shows engagement, not speech quality.

## Real G90 recordings (2026-12-10 evening, M4 Mac mini, Release build)

Recordings are described in `Fixtures/NOTES.md`. Measured with `Spike/build/nnr-spike` and `Spike/make_ab.sh`.

**Speed and delay** (every voice fixture): Standard rtf 0.100–0.102, Premium rtf 0.223–0.226, delay_frames 2456 (51 ms), create_ms ≈ 43–44.

**Level change, after the first 5 s** (RMS out vs in):

| Fixture | Model | Floor −15 dB | Floor −25 dB | Floor −40 dB |
|---|---|---|---|---|
| noise-only | Standard | −15.1 dB | −20.0 dB | −20.6 dB |
| noise-only | Premium | −15.4 dB | −21.0 dB | −21.9 dB |
| cw | Standard | −13.9 dB | −17.0 dB | −17.4 dB |
| cw | Premium | −15.6 dB | −22.0 dB | −23.6 dB |

So NNR removes 15–22 dB of real band noise, and, as expected for a voice model, it also removes CW (14–24 dB). The CW profile must keep it off.

**Listening test:** A/B files are `Spike/out/<fixture>.m<model>.f<floor>.ab.wav` (8 s raw, then the same 8 s filtered, repeating; starts with raw). Owner's verdicts (2026-12-11, guided tour `Spike/out/tour.wav`, floor −25 dB, on the station speakers):
- voice-strong (3.808 L-D): filtered **much better**.
- voice-weak (14.243 U-D): filtered **better** ("great").
- voice-weak-rfgain (3.729, RF 30): no separate verdict given.
- Standard vs Premium, head-to-head on voice-weak (`Spike/out/h2h_weak.wav`): **Premium preferred**. No choppiness reported for either.

**Go criteria so far:** Standard rtf ≤ 0.25 ✔; delay ≤ 3840 frames ✔; owner prefers filtered on voice-strong and one weak fixture ✔; Standard not choppy ✔ (none reported). Premium rtf 0.22 also fits and was preferred.

**Decision: GO.** NNR goes into the app. Default model: Premium; Standard stays selectable as the lighter option. NR stays off in the CW profile (it removes 14–24 dB of CW).

## Live engine

`rdsp_nnr_create` (Sources/RadioNNR), WDSP built in the package at `-O3`, measured by the
`NNRTiming` suite in a debug test build (`swift test --no-parallel --filter NNRTiming`), M4 Mac
mini, 10 s of white noise at 0.1, blocks of 256 frames, strength 38 (floor −25.2 dB). Three runs:

| | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| Standard rtf | 0.100 | 0.099 | 0.099 |
| Premium rtf | 0.218 | 0.219 | 0.220 |
| Premium `process`, max | 3.710 ms | 3.631 ms | 3.668 ms |
| Premium `process`, mean | 1.167 ms | 1.167 ms | 1.172 ms |

A block of 256 frames lasts 5.33 ms; the bound is 8 ms for the slowest Premium block. The
worst block is about 3× the mean, consistent with the Premium model's hop (256 samples at
the 16 kHz network rate = 768 frames at 48 kHz): the network runs on roughly every third block.
