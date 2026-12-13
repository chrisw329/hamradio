# Radio Monitor

A small macOS menu-bar app that plays your ham radio's receive audio through the Mac's speakers or headphones, with noise filters you can switch on and off, including WDSP's neural noise reduction.

It was built for a Xiegu G90 with a Digirig, but it should work with any radio that connects to the Mac as a USB sound device.

<p align="center">
  <img src="docs/screenshots/panel-monitoring.png" width="426" alt="The Radio Monitor panel while monitoring: Voice profile, noise reduction on at strength 38, band-pass 300 to 2700 Hz, crash limiter on">
</p>

## What it does

- **One click to listen.** The icon lives in the menu bar; open it and switch monitoring on. The icon shows at a glance whether audio is playing and whether noise reduction is on.
- **Profiles** for Voice, CW, AM and Raw, each with its own filter settings. You can add your own.
- **Filters:** band-pass, a notch, a crash limiter for static crashes, and neural noise reduction with a strength control.
- **Hold to compare:** hold the button in the panel to hear the unfiltered audio, let go to hear the filters again.
- **Bypass shortcut:** ⌃⌥⌘F turns the filters off and on from any app. You can choose another shortcut in Settings.
- **Receive only.** The app never transmits, and the radio's sound interface is never offered as an output, because its outputs carry the radio's transmit audio.

Noise reduction is WDSP's NNR, a small neural network trained on off-air HF noise. It is meant for voice: it treats a steady carrier as noise, so it is off in the CW, AM and Raw profiles. It works best with the radio's AGC set well above the noise floor. Standard uses about 22% of one core on an M4 Mac mini; Premium (experimental) about 35%.

| Settings: devices | Settings: noise reduction | Settings: general |
|---|---|---|
| ![Devices settings: the radio input and the output](docs/screenshots/settings-devices.png) | ![Noise reduction settings: Standard or Premium model](docs/screenshots/settings-noise-reduction.png) | ![General settings: open at login, start monitoring, bypass shortcut](docs/screenshots/settings-general.png) |

## Requirements

- A Mac with Apple silicon.
- macOS 26 or later.
- A radio with a USB sound interface, such as a Digirig or a radio's built-in USB audio.

## Installing

Download `RadioMonitor.zip` from the [Releases](../../releases) page, unzip it and move **Radio Monitor** to your Applications folder.

The app is signed but not notarised by Apple, so the first time you open it macOS blocks it:

1. Open Radio Monitor. macOS says it can't verify the app. Close that message (don't move the app to the Trash).
2. Open **System Settings → Privacy & Security**, scroll down to the line about Radio Monitor, and click **Open Anyway**.
3. Confirm that you want to open it, with your password or Touch ID if asked.

You only need to do this once. When you first start monitoring, macOS asks to let Radio Monitor use the microphone: that is how macOS names any audio input, including your radio's. Click **Allow**.

## Building from source

You need:

- Xcode with the macOS 26 SDK (built with Xcode 27.2). If `xcodebuild` says the active developer directory is the command line tools, run `sudo xcode-select -s /Applications/Xcode.app`, or set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` for the commands below.
- [Homebrew](https://brew.sh) with XcodeGen and FFTW: `brew install xcodegen fftw`. FFTW is linked statically from `/opt/homebrew/lib`, so the built app needs nothing from Homebrew.
- An Apple development team for signing. Copy `App/Local.xcconfig.example` to `App/Local.xcconfig` and set `DEVELOPMENT_TEAM` to your team ID. That file is git-ignored.

Then, from the repo root:

```sh
xcodegen generate --spec App/project.yml
xcodebuild -project App/RadioMonitor.xcodeproj -scheme RadioMonitor -configuration Release -derivedDataPath App/build build
xcodebuild -project App/RadioMonitor.xcodeproj -scheme RadioMonitor -derivedDataPath App/build test -destination 'platform=macOS'
```

The app is at `App/build/Build/Products/Release/RadioMonitor.app`. The audio engine and filters also test on their own with `swift test` from the repo root.

`radiodsp-cli` runs the same filters over a WAV file, which is handy for comparing settings on a recording:

```sh
swift run -c release radiodsp-cli in.wav out.wav --profile voice --nr standard --strength 38
```

## Credits

- Neural noise reduction from [WDSP](https://github.com/TAPR/OpenHPSDR-wdsp) by Warren Pratt, NR0V (GPL-2.0-or-later), using the macOS port from [AetherSDR](https://github.com/aethersdr/AetherSDR) (GPL-3.0). The vendored copy and its changes are in `Vendor/wdsp/`.
- Fast Fourier transforms from [FFTW](https://fftw.org) by Matteo Frigo and Steven G. Johnson (GPL-2.0-or-later).

## Licence

Radio Monitor is free software under the GNU General Public License, version 3 or later. See [LICENSE](LICENSE).

## For developers

The design and the plans it was built from are in `docs/`: the design spec in `docs/superpowers/specs/`, the build plans in `docs/superpowers/plans/`, and the test results in `docs/engine-test-results.md`.

73 de KK7FYC
