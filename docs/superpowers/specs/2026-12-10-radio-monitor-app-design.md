# Radio Monitor: design

Date: 2026-12-10. Status: licence decided; designs pending; nothing is built yet.
Build plan: `docs/superpowers/plans/2026-12-10-radio-monitor-app.md`.

"Radio Monitor" is a working name (it matches the old `radio-monitor` command). Change it freely.

## 1. What this is and why

A small Mac app that lives in the menu bar. It takes the receive audio from the radio (Xiegu G90, through the Digirig's USB sound card) and plays it through the Mac, with noise filters in between that can be switched and adjusted from the menu-bar icon.

It replaces the old `radio-monitor` command, which piped the audio straight through with `sox` and had no filters.

What the owner asked for, in their words: "an icon to start stop and change filters", "noise filters", and the "NNR" filter from a video about AetherSDR.

Why, as far as stated or evident:

- One click to turn the radio audio on and off, instead of a terminal command.
- Hear weak voice signals through band noise and static better than raw passthrough allows.
- Added by me, from what was found on 2026-12-10: the old job hung silently for four days while reporting "Running". The new app must never be silently dead.

## 2. What exists today

- The old job is stopped and disabled (`launchctl disable gui/<uid>/com.chris.radio-monitor`). Its script (`~/bin/radio-monitor`) and plist are still on disk, untouched.
- The Digirig appears to macOS as "USB PnP Sound Device" (C-Media): 1 input channel, 48 000 Hz.
- Outputs present on the Mac: "External Headphones" (the 3.5 mm jack, which the old job used), "Mac mini Speakers", "LG HDR WFHD" (monitor), and the Shure MVX2U.
- Rig control is flrig; WSJT-X, AetherSDR, CHIRP and MacLoggerDX are installed.
- WSJT-X and similar programs read the Digirig input directly. This app only makes its own copy for listening, so it does not change what they decode.
- The Mac is an M4 Mac mini on macOS 26.6 with Xcode 27.2, xcodegen and one Apple Development signing identity.

## 3. Goals, non-goals, anti-goals

**Goals for the first version**

1. Start and stop the passthrough from the menu bar, with the state visible on the icon.
2. Switch between filter profiles (Voice, CW, AM, Raw) and adjust them from the menu-bar panel.
3. Neural noise reduction (NNR) for voice, if the spike in section 8 says it works on G90 audio.
4. Classic filters that work regardless: band-pass, notch, a limiter for static crashes, an output limiter.
5. Hold-to-compare, so filtered and unfiltered audio can be compared instantly.
6. A global keyboard shortcut to bypass the filters temporarily (owner request, 2026-12-11). It works when the app is not in front, and is a toggle by default: press once to hear unfiltered audio, press again to return. It uses the same delay-matched path as hold-to-compare, so there is no jump. The key can be changed in Settings. Default ⌃⌥⌘F; toggle confirmed by the owner 2026-12-11.
6. Never silently dead: notice a lost or stalled input within 2 seconds, show it, and resume on its own when the Digirig returns.
7. Choose the input and output device, and remember the choice.

**Not in the first version**

- The NUC that monitors and transcribes emergency frequencies. The filter code is kept portable so it can be reused there later (section 5.1).
- flrig integration (for example switching profile automatically when the radio changes mode). Planned as a later phase.
- Recording, spectrum or waterfall display, transmit audio, more than one radio.
- A virtual audio device that feeds filtered audio to other programs.
- Sharing the app with other people or the App Store (see section 7 for what that would require).

**Anti-goals: it has failed if any of these is true, even if it "works"**

- It can be dead while looking alive.
- A filter makes a weak signal worse and there is no instant way to hear the raw audio.
- The delay is long enough to be annoying. Budget: under 150 ms from Digirig to speaker with noise reduction on. Target with it off: under 50 ms, to be measured in the engine test (buffers alone account for roughly 30 ms).
- It changes what digital-mode software receives.

## 4. Research findings that shape the design

Each item says how it is known.

**NNR is WDSP's, not AetherSDR's** (read in source, 2026-12-10)

- "NNR" is the Neural Noise Reduction block in WDSP 2.11, the OpenHPSDR DSP library by Warren Pratt NR0V: <https://github.com/TAPR/OpenHPSDR-wdsp>. AetherSDR wraps it.
- Licence: GPL-2.0-or-later. The trained models ship as C source files with the same licence header, so they can be reused on GPL terms.
- Four models are built in: Standard and Premium for voice (slots 0 and 1), Standard and Premium for CW (slots 2 and 3).
- It is trained on real off-air HF noise with speech passed through an SSB transmit chain (WDSP Guide, via the research agent; not read by me).
- It is a voice model: it removes a steady carrier by about 28 dB, so it must be off for CW and digital modes. AetherSDR switches it off automatically in those modes.
- It can be called standalone on ordinary 48 kHz audio. AetherSDR does exactly that in `src/core/NnrFilter.cpp`: `create_nnr(1, 0, 256, in, out, 48000, maskFloorDb, 1)`, then `xnnr(nnr, 0)` per 256-frame block, with interleaved doubles (signal in I, zero in Q).
- The operator control is "strength" 0..100, mapped linearly onto a mask floor of −10 dB (least suppression) to −50 dB (most). WDSP's default is −25 dB, which is strength 37.5.
- WDSP needs FFTW3 and, off Windows, a portability layer. AetherSDR carries a snapshot that builds on macOS: `third_party/wdsp` (`upstream/`, `port/`, `include/aether_wdsp.h`, 178 files) at AetherSDR commit `85f72a3fc42e74830f541f803551fb577b64a9a7`, which pins WDSP upstream revision `e69de50d1d702216098019013899ad87534c64e0`. The installed AetherSDR.app (26.12.2) on this Mac runs it.

**Not yet measured; the spike must measure them**

- Delay. The source comment says 51 ms for NNR alone at 48 kHz. AetherSDR's user manual says "about 192 ms", which the research agent attributes to its 24 kHz path with extra resamplers.
- CPU. Published figures are about 10 to 13% of one core for Standard and two to three times that for Premium, on unstated or x86 hardware.
- Start-up time. `create_nnr` plans FFTW transforms for all four model slots when it is created.
- Sound quality on this radio. Two documented risks: NNR "can sound worse than no noise reduction at all" when the receiver's AGC is riding the noise floor (and the G90's AGC sits before the Digirig); and AetherSDR has an open report that the Premium model sounds choppy (issue #5989).

**The app only ever gets finished audio** (research agent's reasoning; I agree)

- The audio from the Digirig has already been through the G90's filter and AGC. A static crash arrives already stretched, with the AGC having ducked the gain. Software can soften the click but cannot restore what the AGC removed.
- So the G90's own noise blanker and AGC settings come first. The app's crash limiter is a modest helper, and WDSP's noise blankers (which work on wideband IQ) do not apply.

**Mac audio** (research agent, verified on this Mac unless marked)

- One AVAudioEngine cannot use two different devices for input and output: setting them failed with error −10851.
- Recommended structure: one CoreAudio input unit on the Digirig, one output unit on the speakers, joined by a lock-free ring buffer. This is how Apple's CAPlayThrough sample, BackgroundMusic and eqMac do it.
- When a device is unplugged, CoreAudio simply stops calling the app, with no error. That is consistent with how `sox` hung. Reported from a search snippet, not verified by running audio.
- The Digirig's device UID contains its USB port location, so it changes if the Digirig moves to another port. Store name and manufacturer as a fallback.
- Clock drift between the Digirig and the output is unknown. Both report the same clock domain, which may mean none; treat that as unproven.
- Line-in counts as "microphone" for macOS privacy. Signing with the Apple Development identity should make the permission survive rebuilds; ad-hoc signing does not. (From an Apple engineer's forum post; not tested here.)
- SwiftUI's `MenuBarExtra` with `.window` style gives a popover-style panel with normal controls and a state-driven icon. It cannot tell a left click from a right click.
- Apple's Swift guidance in the newest SDK headers is that Swift is not supported on realtime audio threads, so the audio callbacks are written in C.

**Other noise reducers** (research agent's survey)

| Engine | Licence | Delay | Notes |
|---|---|---|---|
| WDSP NNR | GPL-2.0+ | ~51 ms (unmeasured) | The only openly licensed, HF-trained model found that can be embedded. First choice. |
| Apple AUSoundIsolation | system component | 56 ms self-reported | No dependencies, very cheap. Quality on SSB untested. First fallback. |
| RNNoise 0.2 | BSD-3 | ~20 ms (unverified) | Tiny and fast. Reported weak at poor signal-to-noise. |
| DeepFilterNet3 | MIT / Apache-2.0 | 40 ms | Good general denoiser, not HF-trained. Needs a Rust toolchain to build. |
| libspecbleach | LGPL-2.1 | ~11 ms | Classic spectral method, more controls. |
| RM Noise | proprietary service | 200 ms+ | Sends audio to servers; cannot be embedded. Ruled out. |

## 5. Approaches

1. **Native Mac menu-bar app with a small C filter core. Chosen.** It is the only option that gives NNR, a proper icon and panel, and reliable handling of the Digirig being unplugged.
2. **Keep `sox`, add filters and a menu-bar script.** Cheapest, but `sox` still hangs, NNR is not available as a `sox` effect, and changing filters would mean restarting the stream.
3. **Use an existing program.** AetherSDR's NNR works on FlexRadio, KiwiSDR and Web-888 audio; I found no way to feed it a sound card. General audio hosts have no NNR plug-in. RM Noise is a cloud service.
4. **A cross-platform app** (Qt, Electron, Python) so the NUC could run the same program. Worse menu-bar and audio-device behaviour on the Mac. Keeping the filter core in portable C gets the reuse without that cost.

The owner handed over the technical choices, so option 1 is my call, not something they picked.

## 6. The design

### 6.1 Pieces

| Piece | Language | What it does |
|---|---|---|
| `RadioDSP` | portable C, no Apple dependencies | The filter chain: biquad filters, limiters, the noise-reduction interface, a ring buffer. This is the part the NUC can reuse. |
| `CWDSP` | vendored C (WDSP + AetherSDR's port layer) | Supplies NNR. Compiled whole, as AetherSDR does; extracting a subset is unproven. |
| `RadioAudioIO` | C, CoreAudio | The input and output units and their realtime callbacks. No Swift runs on audio threads. |
| `RadioEngine` | Swift | Device list, the state machine, the watchdog, the worker thread that runs the filter chain. |
| `RadioMonitor.app` | Swift, SwiftUI | Menu-bar icon, panel, settings window. |
| `radiodsp-cli`, `radiomonitor-cli` | Swift | Run a WAV file through the filters; run the live engine from a terminal. Used for testing before any UI exists. |

### 6.2 Signal path

```
Digirig input (mono, 48 kHz)
  -> input callback -> capture ring
  -> worker thread, 256-frame blocks (5.3 ms):
       input trim -> crash limiter -> band-pass -> notch
       -> noise reduction (none | NNR Standard | NNR Premium)
       -> volume -> output limiter
  -> playback ring -> output callback -> chosen output (mono copied to both channels)
```

- Everything inside the app is mono, 48 000 Hz, 32-bit float, in blocks of 256 frames. NNR needs a multiple of 16 kHz, so 44.1 kHz is not acceptable on the input; the engine sets the Digirig to 48 kHz and refuses to run otherwise.
- Noise reduction runs on a worker thread between two ring buffers, not in the audio callback, because it is not known whether NNR allocates memory while running.
- Noise-reduction engines sit behind one small interface, so others can be added and so a build without GPL code stays possible.
- Hold-to-compare plays the unfiltered audio delayed by the same amount as the filtered path and at the same volume, so there is no jump in time or loudness when switching.
- The output limiter is last, so the volume control cannot push the output past the ceiling.
- Band-pass and notch are plain biquads in `RadioDSP`. WDSP is used for NNR only.

### 6.3 Profiles

A profile is a named set of filter settings. Starting values below are my proposals, to be tuned by ear.

| Profile | Band-pass | Noise reduction | Notch | Crash limiter |
|---|---|---|---|---|
| Voice | 300 to 2700 Hz | NNR, strength 38 (model is a global setting; default Standard, with Premium offered and labelled "Experimental": owner, 2026-12-11, after live listening) | off | on |
| CW | 400 Hz wide, centred on 700 Hz (centre adjustable) | off | off | on |
| AM | 150 to 3500 Hz | off | off | on |
| Raw | off | off | off | off |

- The owner can change any control; changes stick to the current profile. Saving new named profiles is in scope for the settings window.
- Noise reduction is voice-only. In the CW and Raw profiles its controls are shown as unavailable, with a reason, not hidden.

### 6.4 States

These are forced by the engineering and each needs a visible form.

| State | Meaning |
|---|---|
| Off | Not monitoring. |
| Starting | Opening devices and loading the noise-reduction model. Duration unknown until the spike measures it. |
| Monitoring | Audio is flowing. Sub-states: noise reduction on, noise reduction off, comparing (raw audio while held). |
| Waiting for radio interface | The Digirig is not connected. Resumes on its own. |
| Reconnecting | The input stopped delivering audio. Retrying after 2, 4, 8, then every 10 seconds. |
| Output not available | The chosen output device is missing. |
| Permission needed | macOS has not granted (or has denied) audio input access. |
| Problem | Something failed to start; shows the reason. If only noise reduction failed, audio still passes with it off. |

### 6.5 Behaviour decisions (my calls)

- The app opens in the Off state. "Open at login" and "Start monitoring when the app opens" are settings, both off by default, since the owner asked that the old job not start by itself.
- Output device: follow the Mac's sound output by default (decided, section 9). When following the Mac's sound output, a change of that output while monitoring moves the audio to the new one.
- The radio interface itself is never an output. The Digirig's two output channels are the radio's transmit audio, so it is left out of the output picker, and if the Mac's sound output is set to it the app shows "Output not available" with that reason.
- A dead input shows "Reconnecting" until audio is actually arriving again; it does not flicker back to "Monitoring" on each retry.
- Clicking the icon opens the panel; the on/off switch is the first control in it. That is two clicks to start or stop. One-click toggling would need the older `NSStatusItem` API; the design pass can ask for it if it matters.
- Settings are stored in the app's preferences. Devices are remembered by UID, with name and manufacturer as the fallback.
- No Dock icon.

### 6.6 What is left to the builder

Exact filter orders and time constants beyond what the plan pins, the lock-free hand-off of settings to the worker thread, internal file layout inside each piece, and how drift is corrected if the engine test shows any.

## 7. Licence

- Using WDSP (GPL-2.0-or-later), AetherSDR's port layer (GPL-3.0) and FFTW (GPL-2.0-or-later) makes the app GPL-3.0-or-later.
- For personal use on their own Mac this places no obligations on the owner (GPL FAQ, "NoDistributionRequirements").
- If the app is ever given to anyone else, the whole app must be offered with source under the GPL, and it could not go on the Mac App Store.
- The About section credits WDSP and Warren Pratt NR0V, and AetherSDR for the port layer.

## 8. Risks, and the spike that settles the biggest one

Before the app is built, a short throwaway test answers one question: **does NNR make G90 audio better, on this Mac, with acceptable delay?**

- Record a few minutes of real G90 audio through the Digirig (voice, weak voice, noise only, static crashes, CW).
- Build the vendored WDSP by itself and run the recordings through NNR offline.
- Measure delay, start-up time and CPU. The owner listens to before and after.

It is a hard go or no-go, judged by ear. If no-go, the same recordings are used to try the fallbacks in order: AUSoundIsolation, RNNoise, DeepFilterNet3. The rest of the app does not depend on which engine wins.

Other risks:

| Risk | How it is handled |
|---|---|
| Clock drift between Digirig and output causes clicks over time | Log ring-buffer fill in the engine test; re-centre on under/overrun; add a resampler only if drift shows. |
| Unplug behaviour differs from what was read | The watchdog does not rely on any error being reported; a 30-minute manual test with unplug and replug is part of the engine phase. |
| Privacy permission resets on every rebuild | Sign with the Apple Development identity from the first build. |
| Vendored WDSP does not build outside AetherSDR's build system | Task 2 of the spike; fallbacks above. |
| Start-up takes seconds because of FFTW planning | Measured in the spike; the Starting state exists for it. |

Prerequisites not yet on this Mac (nothing was installed while planning): `fftw` and `cmake` from Homebrew. Xcode is installed but `xcode-select` points at the Command Line Tools, so builds set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` instead of changing the system setting.

## 9. Decisions that are the owner's

1. **Licence. Decided 2026-12-10: yes.** The project is GPL-3.0-or-later, kept in a private GitHub repository for now.
2. **Default output.** *Decided by the owner 2026-12-11: follow the Mac's sound output.* Follow whatever the Mac's sound output is set to, with a picker to pin a specific device. The old job always used the headphone jack. If a pinned device disappears, the app waits and says so; it does not switch to another output by itself.

## 10. Design brief (for the design pass)

Design these surfaces. Put the results in `docs/design/`.

**1. Menu-bar icon.** Monochrome template image that reads at menu-bar size in light and dark. It needs distinct forms for: Off; Starting; Monitoring with noise reduction on; Monitoring with noise reduction off; needs attention (waiting for the radio interface, reconnecting, output not available, permission needed, problem). Optional: a hint of live audio level.

**2. Menu-bar panel.** Opens from the icon. Contents, roughly in priority order:

- On/off switch and one status line (state, active noise reduction, measured delay).
- Input and output level meters.
- Profile selector: Voice, CW, AM, Raw, plus saved custom profiles.
- Noise reduction: on/off, strength slider (0 to 100) with a mark at the default (38). Shown as unavailable with a reason in CW and Raw.
- Band-pass: low and high edge (a range control).
- Notch: on/off and frequency.
- Crash limiter: on/off.
- Hold to compare (press and hold to hear the unfiltered audio).
- Volume.
- Output device picker: "Follow the Mac's sound output" plus each output device, never the radio interface itself.
- Settings and Quit.

A rough arrangement, only to show the content, not the look:

```
+--------------------------------------+
| Radio Monitor                [ ON ]  |
| Monitoring - NNR Standard - 78 ms    |
| in  ||||||||....    out ||||||......  |
+--------------------------------------+
| Profile   [Voice] [CW] [AM] [Raw]    |
| Noise reduction               [on]   |
|   Strength  -------|-o---------- 38  |
| Band-pass   300 |=========| 2700 Hz  |
| Notch       [off]  1000 Hz           |
| Crash limiter [on]                   |
| [ Hold to compare ]                  |
+--------------------------------------+
| Volume  ------------o----            |
| Output  External Headphones  v       |
| Settings...                    Quit  |
+--------------------------------------+
```

Every state in section 6.4 needs a version of this panel, including the empty ones ("Waiting for radio interface", "Permission needed" with a button that opens System Settings).

**3. Settings window.** Devices (input, output, "follow the Mac's sound output"); Profiles (rename, save, delete, reset to defaults); Noise reduction (model Standard or Premium, advanced values); General (open at login, start monitoring when the app opens); About (version, credits, licence).

**4. First run.** A short explanation before macOS asks for audio input access, and the state when the Digirig is not found.

**5. App icon.**

Constraints for the designs:

- Start or stop in at most two clicks.
- The panel is a fixed-width popover-style window using standard macOS controls.
- State must never be shown by colour alone.
- The delay figure and model name are real values supplied by the engine, not decoration.
