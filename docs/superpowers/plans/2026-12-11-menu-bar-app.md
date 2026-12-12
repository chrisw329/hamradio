# Menu-Bar App (Phase 4) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A signed macOS menu-bar app, Radio Monitor, that starts and stops the radio audio, shows its state honestly, and lets the owner change profiles, noise reduction, filters, volume and output. It also has a global shortcut that bypasses the filters, all as the approved designs show.

**Architecture:** An xcodegen project in `App/` builds an `LSUIElement` SwiftUI app with a `MenuBarExtra(.window)` and a Settings scene. It depends on the local package's `RadioEngine` library product. A main-actor `@Observable AppModel` owns the `Engine` through an app-side protocol seam (`EngineControlling`), persists settings and profiles in `UserDefaults`, and is the only thing views talk to. Pure presentation mappings (state → icon, state → status line) are free functions so they can be unit-tested. Task numbers continue from the Phase 3 plan.

**Tech Stack:** Swift 6, SwiftUI (`MenuBarExtra`, `Settings`), AppKit where SwiftUI has no equivalent (template icon image, key recorder), Carbon `RegisterEventHotKey` (global shortcut without the Accessibility permission), ServiceManagement `SMAppService.mainApp`, AVFoundation (permission), xcodegen, Swift Testing in an app test target.

**Spec:** `docs/superpowers/specs/2026-12-10-radio-monitor-app-design.md` (sections 6.2–6.5 and 10; owner decisions recorded there on 2026-12-11). **Designs:** `docs/design/*.dc.html` (approved by the owner on 2026-12-11; read the relevant file for each view, including the state texts in its script data). Phase 3: `docs/superpowers/plans/2026-12-11-live-noise-reduction.md`.

## Global Constraints

- macOS 26.0 deployment target, arm64. `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in every shell.
- The project is generated: `App/project.yml` is committed and `App/*.xcodeproj` is git-ignored. Build with `xcodegen generate --spec App/project.yml` then `xcodebuild -project App/RadioMonitor.xcodeproj -scheme RadioMonitor -configuration Debug build`. Test with `xcodebuild … test -destination 'platform=macOS'`.
- Bundle ID `com.chris.RadioMonitor`. `LSUIElement` true (no Dock icon). `NSMicrophoneUsageDescription` = "Radio Monitor plays your radio's receive audio through this Mac." Entitlement `com.apple.security.device.audio-input`. Hardened runtime. App Sandbox off. Sign with "Apple Development", automatic signing. The team ID is personal and is not committed: `project.yml` includes an optional, git-ignored `App/Local.xcconfig` that sets `DEVELOPMENT_TEAM`, and a committed `App/Local.xcconfig.example` shows the format with a placeholder. The controller writes the real `App/Local.xcconfig`.
- The app opens in Off. "Open at login" and "Start monitoring when the app opens" are both off by default.
- State is never shown by colour alone: every state has a marker shape and words (designs).
- The radio interface is never offered as an output.
- Noise reduction is voice-only: in CW and Raw (and AM) its controls are shown as unavailable with a reason, not hidden.
- Noise-reduction model: Standard is the default. Premium is offered and labelled "Experimental" (owner, 2026-12-11). Settings shows the measured live cost: Standard about 22% and Premium about 35% of one core on this Mac.
- Global bypass shortcut: default ⌃⌥⌘F, a toggle (press for raw, press again for filtered), using the chain's delay-matched compare path. It works when the app is not in front, and can be changed in Settings (owner, 2026-12-11).
- Views talk only to `AppModel`. `AppModel` talks to the engine only through `EngineControlling`.
- Subagents never run the built app, never run `radiomonitor-cli run`, and never play audio. The controller owns everything that touches the speakers.
- No edits under `Vendor/wdsp`. Commit with explicit paths on `feat/core`; never push `main`.

## Review Focus

1. Settings or profiles saved by an older build (or corrupted) fail to decode: the app must start in Off with defaults, never crash. Task 21 `corruptDefaultsFallBack`.
2. The owner edits a built-in profile, quits and relaunches: the edit is still there, and "Reset to defaults" restores it. Task 21 `editsPersistAcrossRelaunch`, `resetRestoresBuiltIn`.
3. The bypass shortcut is pressed while Off, or while in CW: nothing breaks. Bypass state is shown in the panel and cleared on stop. Task 25 `bypassWhileOffIsIgnored`, `bypassClearsOnStop`.
4. The Digirig's macOS input volume is 0 (it happened twice in testing): the panel must say so and offer the fix, rather than show "Monitoring" over silence. Task 26 `zeroInputVolumeIsFlagged`.
5. The chosen shortcut is already taken by another app (registration fails): Settings says so, and the old shortcut stays active. Task 25 `failedRegistrationKeepsOld`.

---

### Task 20: App project, menu-bar shell, signing

**Files:**
- Create: `App/project.yml`, `App/RadioMonitor/RadioMonitorApp.swift`, `App/RadioMonitor/Info.plist` (or generated from project.yml), `App/RadioMonitor/RadioMonitor.entitlements`, `App/RadioMonitorTests/SmokeTests.swift`
- Create: `App/Local.xcconfig.example`
- Modify: `.gitignore` (`App/*.xcodeproj`, `App/build/`, `App/Local.xcconfig`)

**Interfaces:**
- Consumes: the local package product `RadioEngine` (added in the Phase 3 fix wave).
- Produces:
  - a `RadioMonitor` app target;
  - a `RadioMonitorTests` unit-test target, hosted by the app (`@testable import RadioMonitor`);
  - `@main struct RadioMonitorApp: App` with a `MenuBarExtra("Radio Monitor", systemImage: "antenna.radiowaves.left.and.right") { Text("Radio Monitor") }.menuBarExtraStyle(.window)` placeholder, and an empty `Settings` scene.

- [ ] **Step 1:** Write `project.yml` with the Global Constraints values and a package dependency `RadioCore: path: ..` (the repo root). Generate and build. Expected: BUILD SUCCEEDED.
- [ ] **Step 2:** `SmokeTests.swift`, test `engineTypesLink`: constructs `NRModel.defaultModel` and checks it is `.standard`. Run the tests. Expected: PASS.
- [ ] **Step 3:** Verify signing and entitlements on the built app: `codesign -dv --entitlements - <app>` shows the team from `App/Local.xcconfig`, hardened runtime, and the audio-input entitlement. `plutil -p` on the Info.plist shows `LSUIElement` and the usage string. `otool -L` on the binary lists no libfftw3 dylib. Record the output.
- [ ] **Step 4: Commit** `feat(app): xcodegen project, menu-bar shell, signing`.

### Task 21: AppModel, the engine seam, and persistence

**Files:**
- Create: `App/RadioMonitor/Model/EngineControlling.swift`, `App/RadioMonitor/Model/AppModel.swift`, `App/RadioMonitor/Model/SettingsStore.swift`, `App/RadioMonitor/Model/MicrophonePermission.swift`
- Test: `App/RadioMonitorTests/AppModelTests.swift`, `App/RadioMonitorTests/SettingsStoreTests.swift`

**Interfaces:**
- `@MainActor protocol EngineControlling: AnyObject`, with exactly what `AppModel` uses:
  - `state`, `onStateChange`, `input`, `output`, `nrModel`, `nrStatus`, `onNRStatusChange`;
  - `start()`, `stop()`, `setParams(_:)`, `levels()`, `stats()`.

  `extension Engine: EngineControlling {}`. If a member is not public on `Engine`, make it public in `RadioEngine` (smallest change) and say so in the report.
- `struct MicrophonePermission: PermissionProviding` uses `AVCaptureDevice.requestAccess(for: .audio)`.
- `struct AppSettings: Codable, Equatable`:
  - `profiles: [Profile]` (the 4 built-ins first, then custom ones);
  - `selectedProfileName: String`;
  - `volumeDb: Float` (−60…12, default 0);
  - `input: DeviceRef?`, defaulting to name "USB PnP Sound Device", manufacturer "C-Media Electronics Inc.", uid "";
  - `output: OutputChoice` (default `.systemDefault`);
  - `nrModel: NRModel` (default `.standard`);
  - `openAtLogin: Bool`, `startOnLaunch: Bool` (both false);
  - `bypassShortcut: Shortcut`, with `struct Shortcut: Codable, Equatable { keyCode: UInt32; modifiers: UInt32 }` and default ⌃⌥⌘F in Carbon terms.
- `struct SettingsStore`: `load() -> AppSettings` and `save(_:)`, as one JSON blob under the key `"settings.v1"` in an injected `UserDefaults`. If decoding fails, `load` returns the defaults. `AppSettings` decodes every field with `decodeIfPresent` and falls back to that field's default, so fields added later (Task 26 adds `firstRunDone`) keep the owner's existing settings.
- `@MainActor @Observable final class AppModel`:
  - `init(engine: EngineControlling, store: SettingsStore)`;
  - `settings` (saved on every change);
  - `isOn: Bool` (true only after the user turns monitoring on);
  - `state: EngineState`, `nrStatus: NRStatus`;
  - `currentProfile: Profile` (get/set: setting it edits the selected profile in `settings.profiles` and pushes params);
  - `selectProfile(named:)`;
  - `bypass: Bool` (sets `compare` in the pushed params);
  - `levels: (input: Float, output: Float)`, `latencyMs: Int`, both refreshed by `refreshMeters()`, which the panel calls on a 100 ms timer while it is open;
  - `setOn(_:)`, `resetProfile(named:)`, `saveCurrentAsNew(name:)`, `renameProfile(_:to:)` (custom only), `deleteProfile(named:)` (custom only; built-ins cannot be deleted).
- Params pushed to the engine are always `currentProfile.params(inputGainDb: 0, outputGainDb: settings.volumeDb, compare: bypass)`. They are pushed on every relevant change and once before `start()`.
- On init: apply `settings.input`, `output` and `nrModel` to the engine. If `startOnLaunch`, call `setOn(true)`.

- [ ] **Step 1: Write the failing tests**, using a `FakeEngine: EngineControlling` that records calls:
  - `startsOff`
  - `setOnStartsEngineWithParams`: params are pushed before `start()`, and `compare == 0`
  - `profileSwitchPushesParams`: CW gives `nr_on 0`, low/high 500/900
  - `editingCurrentProfileUpdatesStoreAndParams`
  - `editsPersistAcrossRelaunch`: a new AppModel on the same `UserDefaults` suite sees the edit
  - `resetRestoresBuiltIn`
  - `builtInsCannotBeDeleted`
  - `corruptDefaultsFallBack`: garbage under `"settings.v1"` gives defaults and no crash
  - `missingKeysKeepOthers`: a stored blob without `nrModel` and `volumeDb` decodes, keeping its stored profiles and using defaults for the missing fields
  - `bypassSetsCompare`
  - `modelChangeReachesEngine`
  - `startOnLaunchStarts`
  - `defaultInputIsDigirig`

  Each test uses its own `UserDefaults(suiteName:)` and removes it afterwards.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5: Commit** `feat(app): AppModel, engine seam, settings persistence`.

### Task 22: Menu-bar icon and status line

**Files:**
- Create: `App/RadioMonitor/Presentation/StatusPresentation.swift`, `App/RadioMonitor/Views/MenuBarIcon.swift`
- Test: `App/RadioMonitorTests/StatusPresentationTests.swift`

**Interfaces:**
- `enum IconForm { case off, starting, monitoringNROn, monitoringNROff, attention }`, from `Main.dc.html`.
- `enum StatusMarker { case square, dashedRing, filledCircle, triangle }`, from the designs README.
- `struct StatusLine: Equatable { word: String; detail: String; marker: StatusMarker; action: StatusAction? }`, with `enum StatusAction { case openPrivacySettings, chooseInput, retry }` as the designs show.
- `func iconForm(state: EngineState, nrActive: Bool, bypass: Bool) -> IconForm`.
- `func statusLine(state: EngineState, isOn: Bool, nrStatus: NRStatus, nrOn: Bool, bypass: Bool, latencyMs: Int, inputName: String) -> StatusLine`.
  - The words and details are copied from `PanelStates.dc.html`'s state data for all eight states in spec 6.4.
  - The detail line while monitoring reads `"<model displayName> · <latency> ms"`, adding `" (Experimental)"` for Premium. It reads `"Noise reduction off · <latency> ms"` when NR is off or unavailable, and `"Comparing: unfiltered"` when bypassed.
  - NR failure appends the reason, e.g. "Noise reduction could not start", while audio still flows.
- `MenuBarIcon`: a SwiftUI view for the `MenuBarExtra` label. It draws each `IconForm` as a monochrome template image matching `Main.dc.html` (antenna mark; hollow tip, dashed arcs, filter badge, warning badge), from an `NSImage` with `isTemplate = true` drawn in code. No colour.

- [ ] **Step 1:** Write the failing tests:
  - `everyStateHasAShapeAndWords`: walk every `EngineState` case; the word is non-empty and the marker is defined;
  - `monitoringDetailShowsModelAndDelay`;
  - `premiumIsMarkedExperimental`;
  - `bypassShowsComparing`;
  - `permissionDeniedOffersSettings`;
  - `waitingNamesTheInput`;
  - `iconFormsMatchStates`: a table of cases.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run the tests. Expected: PASS. Build the app and wire `MenuBarIcon` into `MenuBarExtra`'s label, driven by `AppModel`.
- [ ] **Step 5: Commit** `feat(app): menu-bar icon forms and status line`.

### Task 23: The panel

**Files:**
- Create: `App/RadioMonitor/Views/PanelView.swift` and small subviews in `App/RadioMonitor/Views/Panel/` (header, meters, profile picker, noise reduction section, band-pass range, notch, crash limiter, compare button, volume, output picker, footer)
- Create: `App/RadioMonitor/Presentation/OutputChoices.swift`
- Test: `App/RadioMonitorTests/OutputChoicesTests.swift`, `App/RadioMonitorTests/PanelLogicTests.swift`

**Interfaces:**
- Layout, wording, ranges and the order of sections follow `Panel.dc.html` and `PanelStates.dc.html`: width 380, standard controls, band-pass range 100 Hz–4 kHz, strength 0–100 with a mark at 38.
- `func outputChoices(devices: [AudioDevice], inputUID: String?) -> [OutputMenuItem]`: "Follow the Mac's sound output" first, then every device with output channels, excluding the radio interface (by UID, and by name if the UID is empty).
- `func nrAvailability(profile: Profile) -> (available: Bool, reason: String?)`: unavailable for CW, AM and Raw, with the reason from the design ("Voice only: it treats a steady carrier as noise").
- "Hold to compare" sets `bypass` while pressed and clears it on release. It shares `AppModel.bypass` with the shortcut: a hold while the shortcut has bypass on leaves it on after release.
- Status-line actions: "Open System Settings" opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone`; "Choose an input…" opens Settings → Devices.
- Meters refresh every 100 ms only while the panel is visible.
- Footer: "Settings…" (opens the Settings scene) and "Quit".

- [ ] **Step 1:** Write the failing tests:
  - `outputChoicesExcludeRadioInterface`
  - `outputChoicesFollowFirst`
  - `nrUnavailableInCW`
  - `nrUnavailableInRaw`
  - `nrAvailableInVoice`
  - `holdToCompareRestoresPriorBypass`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement** the views and logic.
- [ ] **Step 4:** Run the tests. Expected: PASS. Build. Render each state with SwiftUI `#Preview`s fed by a fake engine. In the report, include a screenshot of the previews for Monitoring and Waiting, using `ImageRenderer` written to PNG files in the scratch directory (not committed).
- [ ] **Step 5: Commit** `feat(app): menu-bar panel`.

### Task 24: Settings window and open at login

**Files:**
- Create: `App/RadioMonitor/Views/Settings/SettingsView.swift`, plus a tab file each for `DevicesTab`, `ProfilesTab`, `NoiseReductionTab`, `GeneralTab` and `AboutTab`
- Create: `App/RadioMonitor/Model/LoginItem.swift`
- Test: `App/RadioMonitorTests/SettingsLogicTests.swift`

**Interfaces:**
- Tabs and wording follow `Settings.dc.html`, with these differences:
  - Model descriptions: "Standard — about 22% of one core on this Mac. Recommended." and "Premium (Experimental) — about 35% of one core. Sometimes clearer on very weak signals."
  - The "Advanced" values block is left out. The engine does not expose them; they move to the Later list.
- `protocol LoginItemControlling { var isEnabled: Bool { get }; func setEnabled(_ on: Bool) throws }`. The real implementation uses `SMAppService.mainApp`. A failure is shown under the toggle, and the toggle snaps back.
- Profiles tab:
  - Built-ins can be changed and reset, not deleted.
  - "Save current as new…" asks for a name, and names must be unique and non-empty.
  - Rename and Delete apply to custom profiles only.
- Devices tab: radio input picker (input devices only), output picker (same `outputChoices`), and "Sample rate 48 kHz (set automatically)".
- About tab: version from the bundle, the credits and the licence text exactly as in the design.

- [ ] **Step 1:** Write the failing tests:
  - `newProfileNameMustBeUnique`
  - `cannotDeleteBuiltIn`
  - `loginItemFailureRevertsToggle`, using a fake `LoginItemControlling` that throws
  - `modelPickerLabelsPremiumExperimental`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run the tests. Expected: PASS. Build.
- [ ] **Step 5: Commit** `feat(app): settings window and open at login`.

### Task 25: Global bypass shortcut

**Files:**
- Create: `App/RadioMonitor/Model/HotKey.swift` (the Carbon wrapper), `App/RadioMonitor/Views/Settings/ShortcutRecorder.swift`
- Modify: `GeneralTab` (the shortcut row), `AppModel` (`toggleBypassFromShortcut()`)
- Test: `App/RadioMonitorTests/ShortcutTests.swift`

**Interfaces:**
- `protocol HotKeyRegistering { func register(_ s: Shortcut, handler: @escaping @MainActor () -> Void) -> Bool; func unregister() }`. The real implementation uses `RegisterEventHotKey` and `InstallEventHandler`, which need no Accessibility permission.
- `AppModel.toggleBypassFromShortcut()`:
  - does nothing unless monitoring is on;
  - otherwise flips `bypass`.
- `bypass` resets to false on stop.
- Changing the shortcut in Settings registers the new one first. Only if that succeeds is the old one released. On failure, Settings shows "That shortcut is in use by another app" and the old one stays.
- `ShortcutRecorder`: click, then press a key combination with at least one of ⌃, ⌥ or ⌘. Esc cancels.
- The display string uses symbols, e.g. "⌃⌥⌘F".

- [ ] **Step 1:** Write the failing tests, with a fake registrar:
  - `defaultShortcutIsCtrlOptCmdF`
  - `bypassWhileOffIsIgnored`
  - `shortcutTogglesBypass`
  - `bypassClearsOnStop`
  - `failedRegistrationKeepsOld`
  - `displayStringUsesSymbols`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run the tests. Expected: PASS. Build.
- [ ] **Step 5: Commit** `feat(app): global shortcut to bypass the filters`.

### Task 26: First run, input-volume check, help text

**Files:**
- Create: `App/RadioMonitor/Views/FirstRunView.swift`
- Modify: `Sources/RadioEngine/CoreAudioDeviceCatalog.swift`. It gains public `func inputVolume(of id: UInt32) -> Float?` and `func setInputVolume(_ v: Float, of id: UInt32) -> Bool` (`kAudioDevicePropertyVolumeScalar`, input scope, element main, falling back to element 1 when main has none).
- Modify: `AppModel` (`inputVolumeLow: Bool`, `fixInputVolume()`), and the panel header (a warning row with a "Set to 60%" button).
- Test: `App/RadioMonitorTests/FirstRunTests.swift`, and an engine-package test `Tests/RadioEngineTests/InputVolumeTests.swift` (only that the functions return nil or false for an invalid device ID; never set a real device's volume in a test)

**Interfaces:**
- First run (`settings.firstRunDone == false`, a new field defaulting to false): the first time the owner turns monitoring on, the panel shows the "Let Radio Monitor hear your radio" explanation from `FirstRun.dc.html` before the macOS prompt. "Continue" requests permission and starts; "Not now" returns to Off.
- `inputVolumeLow` is true when, while monitoring, the resolved input's volume is ≤ 0.05. It is checked on start and on device changes. `fixInputVolume()` sets 0.6.
- Help text in the Waiting state and on the warning row: "No audio? On the G90, use U-D or L-D mode so receive audio reaches the Digirig, and turn AF volume up."

- [ ] **Step 1:** Write the failing tests:
  - `firstRunShowsExplanationBeforePrompt`: with a fake permission, no request happens until Continue
  - `notNowStaysOff`
  - `zeroInputVolumeIsFlagged`
  - `fixSetsSixtyPercent`
  - `invalidDeviceVolumeIsNil`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run the tests, plus the engine package's suite. Expected: PASS.
- [ ] **Step 5: Commit** `feat(app): first run, input-volume check, help text`.

### Task 27: Owner check of the app (the controller runs this)

- [ ] **Step 1:** Stop any CLI monitor. Build Release, copy `RadioMonitor.app` to `~/Applications/RadioMonitor.app` (the user's own Applications folder; `/Applications` is a Phase 5 decision), and open it.
- [ ] **Step 2:** With the owner, check:
  - the first-run prompt, then Monitoring;
  - profile switching;
  - noise reduction on and off;
  - strength;
  - the Standard and Premium switch;
  - the shortcut from another app;
  - hold to compare;
  - pulling the Digirig, then replugging it;
  - switching the Mac's output.
- [ ] **Step 3:** Record the results in `docs/engine-test-results.md` under "Phase 4 checks", and push `feat/core`.
