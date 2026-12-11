# Engine hardware test results

Fill in at the radio. Command: `swift run radiomonitor-cli run` (add `--output "External Headphones"` for check 4). Also confirm the CLI needs no extra microphone prompt beyond the terminal's own.

Date: 
Mac / macOS: 
Radio / Digirig: 

## 1. Radio on, `swift run radiomonitor-cli run`: audio is heard within 2 s and `state=running` is printed.

Result: 

Notes: 

## 2. Unplug the Digirig: `state=waitingForInput` within 2 s, no crash. Plug it back in: `state=running` within 5 s and audio returns.

Result: 

Notes: 

## 3. Plug the Digirig into a different USB port and start again: it is found.

Result: 

Notes: 

## 4. Unplug the headphones (with `--output "External Headphones"`): `state=outputUnavailable`, and nothing plays from another output.

Result: 

Notes: 

## 5. Start WSJT-X while monitoring: it still receives audio from the Digirig.

Result: 

Notes: 

## 6. Set the Digirig to 44.1 kHz in Audio MIDI Setup and start: the device is set back to 48 kHz or the run fails with the 48 kHz message. Audio is never at the wrong pitch.

Result: 

Notes: 

## 7. Leave it running 30 minutes and paste the stats lines.

Result: 

Notes: 

## 8. Read `latencyMs` from the stats lines. Target: under 50 ms with no noise reduction. If over, record the breakdown (ring fills, device buffer sizes, device latencies).

Result: 

Notes: 

## 9. While monitoring with `--output default`, change the Mac's sound output in System Settings: audio moves to the new output within 2 s.

Result: 

Notes: 

## 10. While monitoring, change the Digirig to 44.1 kHz in Audio MIDI Setup: the engine recovers to 48 kHz or shows a failure; audio is never at the wrong pitch.

Result: 

Notes: 

## 11. Pin the LG HDR WFHD display as output (`--output "LG HDR WFHD"`), then let the display sleep or switch its input: state goes to outputUnavailable within 1 s and recovers when the display returns.

Result: 

Notes: 

## Drift decision (Step 3)

Add a fill-driven resampler task before Phase 4 if check 7 shows any of: more than one dropout event (an underrun burst, or a burst of overruns from one re-centre) per 10 minutes; `playbackFill` or `captureFill` trending in one direction across the 30 minutes; `latencyMs` at the end more than 10 ms above its value at the start. Otherwise record "no drift correction needed".

Decision: 

Evidence: 
