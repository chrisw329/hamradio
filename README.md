# Radio Monitor

A macOS menu-bar app that plays a ham radio's receive audio (Xiegu G90 via a Digirig) through the Mac, with switchable noise filters including WDSP's neural noise reduction (NNR).

Status: working menu-bar app in daily use by its author; not yet released.

- Design: [docs/superpowers/specs/2026-12-10-radio-monitor-app-design.md](docs/superpowers/specs/2026-12-10-radio-monitor-app-design.md)
- Build plan: [docs/superpowers/plans/2026-12-10-radio-monitor-app.md](docs/superpowers/plans/2026-12-10-radio-monitor-app.md)

## Building the app

The menu-bar app lives in `App/`. It needs Xcode (macOS 26 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

1. Copy `App/Local.xcconfig.example` to `App/Local.xcconfig` and set `DEVELOPMENT_TEAM` to your own Apple team ID. The file is git-ignored.
2. From the repo root, generate the project, then build or test:

```sh
xcodegen generate --spec App/project.yml
xcodebuild -project App/RadioMonitor.xcodeproj -scheme RadioMonitor -configuration Debug -derivedDataPath App/build build
xcodebuild -project App/RadioMonitor.xcodeproj -scheme RadioMonitor -configuration Debug -derivedDataPath App/build test -destination 'platform=macOS'
```

The engine and DSP packages also test on their own with `swift test` from the repo root.

## Licence

GPL-3.0-or-later; see [LICENSE](LICENSE). Neural noise reduction comes from WDSP by Warren Pratt NR0V (GPL-2.0-or-later), via the macOS port in AetherSDR (GPL-3.0).
