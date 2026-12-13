# Demo video plan

Where it goes (owner, 2026-12-12): Facebook and TikTok first, maybe YouTube later.

## Format

- Vertical 9:16, 1080 × 1920, 30 fps, H.264 with AAC audio. TikTok and Facebook Reels both take this as is.
- 30–45 seconds. A YouTube version, if wanted, is a 16:9 re-cut of the same footage.
- Burned-in captions on every step, because many people watch with the sound off at first. The audio is the point, so the first caption asks for sound.
- The screen is cropped to the panel and the menu-bar icon, scaled up so it reads on a phone. Other menu-bar icons are blurred or cropped out.

## Shot list

| # | Seconds | Screen | Caption |
|---|---|---|---|
| 1 | 0–3 | Panel closed, icon Off | "Turn the sound on: this is a weak HF signal" |
| 2 | 3–6 | Click the icon, panel opens, Start | "Radio Monitor: one click to hear your rig on the Mac" |
| 3 | 6–16 | Weak SSB signal, noise reduction off | "Noise reduction off" |
| 4 | 16–28 | Same signal, noise reduction on (Standard) | "Neural noise reduction on" |
| 5 | 28–32 | Press ⌃⌥⌘F twice | "One shortcut to bypass the filters" |
| 6 | 32–38 | Unplug the Digirig, icon shows attention, plug back, audio resumes | "Unplug, replug: it picks back up" |
| 7 | 38–42 | Icon and name | "Free and open source · Xiegu G90 + Digirig · KK7FYC" |

## Audio

- Steps 3 and 4 must be the same stretch of signal, so the comparison is fair: hold Compare in the panel, or record raw input once and play it through both settings.
- Other stations' call signs must not be heard or shown. The owner's own call sign, KK7FYC, may appear (owner, 2026-12-12).
- Recordings never go into git (`Fixtures/raw/` is ignored).

## How the first video was made (v2, approved 2026-12-12)

The first draft, from a weak POTA signal, did not work: the voice was barely above the noise, so noise reduction took some of the voice too, and the "on" part also played 7–13 dB quieter. The owner judged it a poor example.

The approved v2 is 34 s and does only steps 3 and 4, as one same-stretch comparison:

1. Record 20 minutes of a net, raw, from the Digirig (`sox`, 48 kHz, 24-bit).
2. Run the whole recording through `radiodsp-cli` twice: `--profile voice --nr off`, and `--profile voice --nr standard --strength 38`. Trim 2456 samples off the start of the NR version (its latency).
3. Transcribe both with `whisper-cli` (large-v3-turbo, with `-mc 0` and Silero voice detection, which stop the repeated-line loops). Use the transcript to find stretches with no call signs or names, then check the chosen stretch again with large-v3.
4. Play the chosen 17 s with NR off, 0.7 s of silence, then the same 17 s with NR on. Match each half to −16 LUFS, then limit at −1 dBFS.
5. Video: the panel and icon footage from an earlier take, cut so the NR switch flips in the gap. The panel's small In/Out meters come from that take, not from the net.

Whisper understood the two versions about equally well. It is no judge of how pleasant the audio is to listen to; only the owner's listening decides that.

Signals that make a good demo: speech that can be followed without the filter but with plenty of hiss. In the net recording, the voice stood 10–16 dB above the noise; the weak POTA signal stood only 1–1.5 dB above it.
