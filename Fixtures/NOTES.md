# Test recordings (G90 via Digirig, 2026-12-10 evening, PST)

All 48 kHz mono 16-bit, 90 s, recorded with `sox -t coreaudio "USB PnP Sound Device"`. The WAV files are in `Fixtures/raw/` and are not committed.

Common settings: G90 in a digital sideband mode, U-D (USB-Digital) or L-D (LSB-Digital), which is needed for audio to reach the Digirig, AGC auto, preamp auto, noise blanker as the owner had it (not changed), macOS input volume for the Digirig 60%.

| File | Frequency | What | Notes |
|---|---|---|---|
| voice-strong.wav | 3.808 MHz | Strong SSB voice, 80 m, L-D mode, RF gain 15 per flrig (second take) | peak 0.31, RMS 0.041 |
| voice-strong-take1.wav | 14.226 MHz | Readable SSB voice, 20 m, U-D mode (first take; owner may have retuned near the end) | peak 0.50, RMS 0.087 |
| voice-weak.wav | 14.243 MHz | Weak SSB voice, 20 m, U-D mode | peak 0.60, RMS 0.080 (AGC evens out the level) |
| voice-weak-rfgain.wav | 3.729 MHz | Weak SSB voice, 80 m, L-D mode, RF gain backed off to 30 on the radio (flrig still read 15) | peak 0.21, RMS 0.023 |
| noise-only.wav | 3.7564 MHz | Band noise only, 80 m, L-D mode, RF gain back to normal | peak 0.41, RMS 0.049 |
| cw.wav | dial 7.0358 MHz (signal ≈7.0351) | Keyed CW on 40 m, found by Claude scanning via flrig while the owner was away; radio left in LSB(-D), 703 Hz tone | peak 0.39, RMS 0.055; tone 18.9 dB over the band median |

No static-crash recording (no QRN that evening).
