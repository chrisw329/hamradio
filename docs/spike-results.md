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
