# Spike results

## nnr-spike measurements (synthetic, M4 Mac mini)

Input: 30 s, 48 kHz mono, 1 kHz tone (vol 0.1) mixed with white noise (vol 0.01). Default floor (-25 dB). One run each.

| model | create_ms | delay_frames | rtf |
|-------|-----------|--------------|--------|
| 0 | 54.020 | 2456 | 0.41216 |
| 1 | 54.300 | 2456 | 0.91212 |

Notes: model 1 costs about 2.2x model 0 and runs at rtf 0.91, close to real-time on one core; the
measured loop is `xnnr` only. Delay is 2456 frames (about 51 ms) for both.

## Engaged check

Passed. 1 kHz tone plus noise, `--model 0 --floor -40`: RMS (after 5 s) in 0.035473, out 0.000318,
ratio 0.009 (threshold 0.18). NNR is not passing audio through. Note this synthetic input is
noise-reduction friendly (the tone is removed as well), so it shows engagement, not speech quality.
