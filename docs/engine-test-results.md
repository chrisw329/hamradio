# Engine hardware test results

Fill in at the radio. Command: `swift run radiomonitor-cli run` (add `--output "External Headphones"` for check 4). Also confirm the CLI needs no extra microphone prompt beyond the terminal's own.

Date: 2026-12-10 evening (PST), owner at the radio; Claude ran the commands.
Mac / macOS: Mac mini M4, macOS 26.6. Release build of `radiomonitor-cli`; checks 1–4 on build 9561af9, checks 5–8 and 10 on e262261 (after the final-review fixes).
Radio / Digirig: Xiegu G90 in U-D / L-D mode (needed for audio to reach the Digirig), AGC auto, preamp auto; Digirig "USB PnP Sound Device". Output: External Headphones jack → owner's speakers. Profile: Raw.
No extra microphone prompt appeared for the CLI.

## 1. Radio on, `swift run radiomonitor-cli run`: audio is heard within 2 s and `state=running` is printed.

Result: PASS (after two setup fixes)

Notes: At first the input peak was 0.002 (−54 dBFS) and nothing was audible; `sox` saw the same, so not the app. Causes: macOS had the Digirig's input volume at 0.0 (set to 0.6), and the G90 has to be in a digital mode (U-D/L-D) with AF volume up. Then input peak ≈0.4–0.5, audio heard, state=running.

## 2. Unplug the Digirig: `state=waitingForInput` within 2 s, no crash. Plug it back in: `state=running` within 5 s and audio returns.

Result: PASS

Notes: Unplug → state=waitingForInput; replug same port → starting → running with no restart. 79 underruns counted during the unplug (expected).

## 3. Plug the Digirig into a different USB port and start again: it is found.

Result: PASS

Notes: New port changed the UID (…1121000… → …1111000…); found by name and resumed. macOS reset the Digirig input volume to 0.0 on the new port (it still worked only because U-D line level is hot); set back to 0.6. Added to the Phase 4 plan: detect a zero input volume and offer to fix it.

## 4. Unplug the headphones (with `--output "External Headphones"`): `state=outputUnavailable`, and nothing plays from another output.

Result: PASS

Notes: Speakers pulled from the jack → state=outputUnavailable; owner confirmed nothing played from the Mac's own speaker; plugged back → running. On build 9561af9 the delay then sat at 59 ms (playbackFill 2048, 207 overruns): the backlog ratchet the final fix wave (1024 bound + re-centre) addresses; checks 5–8 ran on the fixed build.

## 5. Start WSJT-X while monitoring: it still receives audio from the Digirig.

Result: PASS

Notes: WSJT-X opened on the Digirig: waterfall active, monitor kept playing. Delay rose 27 → 43 ms while WSJT-X was open (playbackFill 1024–1280).

## 6. Set the Digirig to 44.1 kHz in Audio MIDI Setup and start: the device is set back to 48 kHz or the run fails with the 48 kHz message. Audio is never at the wrong pitch.

Result: PASS (done as check 10, while running)

Notes: See check 10.

## 7. Leave it running 30 minutes and paste the stats lines.

Result: PASS

Notes: 42 minutes (251 stats lines) after the last restart, including Claude retuning the G90 through flrig ~120 times for a CW scan: overruns 0, underruns unchanged at 328 (all from earlier events), captureFill 0, playbackFill 512–768.

## 8. Read `latencyMs` from the stats lines. Target: under 50 ms with no noise reduction. If over, record the breakdown (ring fills, device buffer sizes, device latencies).

Result: PASS

Notes: latencyMs 27 (183 lines) or 32 (68 lines) across the 42 minutes; no trend. Under the 50 ms target.

## 9. While monitoring with `--output default`, change the Mac's sound output in System Settings: audio moves to the new output within 2 s.

Result: PASS

Notes: Owner switched System Settings output from External Headphones to Mac mini Speakers and back. Each switch logged starting → running; owner heard audio move and come back. Afterwards: latencyMs 27, overruns 0, underruns 1.

## 10. While monitoring, change the Digirig to 44.1 kHz in Audio MIDI Setup: the engine recovers to 48 kHz or shows a failure; audio is never at the wrong pitch.

Result: PASS

Notes: Changed the Digirig to 44.1 kHz in Audio MIDI Setup while monitoring → state=reconnecting(attempt: 1) → engine set 48 kHz → running. Owner heard brief silence, then normal audio; never wrong pitch. Happened twice; recovered both times.

## 11. Pin the LG HDR WFHD display as output (`--output "LG HDR WFHD"`), then let the display sleep or switch its input: state goes to outputUnavailable within 1 s and recovers when the display returns.

Result: SKIPPED

Notes: The LG display has only a headphone jack, no speakers; owner chose to skip for now (2026-12-11). Pinned-device loss is already covered by check 4 (speakers unplugged → outputUnavailable → resumes).

## Drift decision (Step 3)

Add a fill-driven resampler task before Phase 4 if check 7 shows any of: more than one dropout event (an underrun burst, or a burst of overruns from one re-centre) per 10 minutes; `playbackFill` or `captureFill` trending in one direction across the 30 minutes; `latencyMs` at the end more than 10 ms above its value at the start. Otherwise record "no drift correction needed".

Decision: no drift correction needed.

Evidence: check 7 — no new dropouts in 42 minutes, fills flat, latencyMs 27–32 with no upward trend.

## Phase 3 checks (noise reduction on)

Plan: `docs/superpowers/plans/2026-12-11-live-noise-reduction.md`, Task 18. Command: `.build/release/radiomonitor-cli run --profile voice --nr premium|standard`, output following the Mac's default, radio in L-D on 40 m and 80 m nets. Each run was 10 minutes with no builds or tests running.

### Before the real-time worker (build 74ed751)

| Run | Model | Underruns | Overruns | latencyMs | CPU (one core) |
|---|---|---|---|---|---|
| 1 | Premium | 24 (one burst of 22 at ~460 s) | 2 | 73–84 | ~44% |
| 2 | Standard | 23 (four events) | 11 | 73–89 | ~23% |

Both models failed check 13, so the problem was not compute margin. A profile showed the worker spending about 42% of its time in NNR Premium, against rtf 0.22 offline: macOS was running the worker, a plain `QOS_CLASS_USER_INTERACTIVE` pthread, slowly between bursts. The owner did not hear the gaps ("its stayed smooth as far as i can tell"). Task 19 made the worker real-time (time-constraint policy, joined to the output device's audio workgroup) and added block timing to the stats line.

### After the real-time worker (build d4d7e14)

| Check | Premium | Standard | Result |
|---|---|---|---|
| 12. latencyMs < 150 | 84 | 84 | PASS |
| 13. ≤ 1 underrun and ≤ 1 overrun in 10 min | 0 and 0 | 0 and 0 | PASS |
| 14. CPU < 40% of one core | ~35% | ~22.5% | PASS |
| 15. Standard run | | as shown | PASS |
| Block time, mean | 1.7–1.9 ms | ~1.2 ms | |
| Block time, max | 8.5 ms | 3.9 ms | (block period 5.33 ms; playback cushion 10.7 ms) |

Owner verdict on live audio (2026-12-11, nets on 40 m and 80 m): Standard is the default; Premium stays available, labelled "Experimental". Standard also uses about two thirds of Premium's CPU and has a quarter of the worst-case block time.

### Overnight run (build d4d7e14, Standard)

The CLI monitor kept running from 2026-12-11 20:33 to 2026-12-12 11:55 (about 15.4 hours, stats every 10 s). Totals: 0 overruns, 10 underruns, spaced evenly about 75–95 minutes apart; latencyMs stayed 68–78 with no upward trend. The even spacing points at slow clock drift between the Digirig and the Mac's output rather than CPU load. This overturns the Phase 2 "no drift correction needed" decision, which rested on a 42-minute run. To look at before the Phase 5 soak.

## Phase 4 checks (menu-bar app)

Plan: `docs/superpowers/plans/2026-12-11-menu-bar-app.md`, Task 27. Release build of 78f19f8 run from `~/Applications/RadioMonitor.app` by the owner, 2026-12-12, radio on a live net.

| Check | Result |
|---|---|
| First run: explanation, microphone prompt, then Monitoring | PASS |
| Status reads "Not monitoring" when off and "Monitoring" when on; menu-bar icon changes | PASS |
| Input and output meters move | PASS |
| Profile switching | PASS |
| Band-pass knobs | PASS |
| Hold to compare | PASS |
| ⌃⌥⌘F bypass from another app | PASS |
| Close and reopen the panel: picks up as if it had stayed open | PASS |
| Standard ⇄ Premium switch in Settings | PASS; owner: Premium "almost sounds better on weak signals… just cleaner voice", more testing later |
| Unplug and replug the Digirig: recovers by itself | PASS |
| Login item, dark mode, accessibility title, switching the Mac's output | Not checked yet; carried to Phase 5 |
