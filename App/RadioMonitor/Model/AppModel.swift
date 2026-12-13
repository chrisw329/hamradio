// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation
import RadioDSP
import RadioEngine

/// The app's single source of truth. Views talk only to this; it talks to the engine only
/// through `EngineControlling`.
///
/// The params pushed to the engine are always
/// `effectiveProfile.params(inputGainDb: 0, outputGainDb: settings.volumeDb, compare: bypass)`,
/// pushed on every change that affects them and once before each `start()`. The effective
/// profile is the current one with noise reduction masked off where it is unavailable (CW,
/// AM, Raw), whatever the stored profile says.
@MainActor @Observable
final class AppModel {
    /// Saved on every change (through `saveScheduler`, which the app debounces so a slider drag
    /// is not a write per tick). Device and model changes reach the engine; profile, selection
    /// and volume changes push new params. Read-only to views: they change it through the
    /// profile methods and the setters below, which keep the profile rules.
    private(set) var settings: AppSettings {
        didSet { settingsChanged(from: oldValue) }
    }

    /// True only after the user turns monitoring on (or `startOnLaunch` does).
    private(set) var isOn = false
    private(set) var state: EngineState
    private(set) var nrStatus: NRStatus

    /// Raw audio (the chain's delay-matched compare path) instead of the filtered audio.
    private(set) var bypass = false {
        didSet { if bypass != oldValue { pushParams() } }
    }

    /// True while "Hold to compare" is pressed.
    var isHoldingCompare: Bool { bypassBeforeHold != nil }
    /// `bypass` as it was when the hold began; nil when not holding.
    private var bypassBeforeHold: Bool?
    /// The shortcut toggled bypass during the hold: the release keeps its value.
    @ObservationIgnored private var bypassToggledDuringHold = false

    /// The devices last read by `refreshDevices()`.
    private(set) var devices: [AudioDevice] = []
    /// The Mac's sound output (UID) as last read by `refreshDevices()`.
    private var macOutputUID: String?

    /// The Settings tab to show when Settings next opens. The panel's "Choose an input…" and
    /// "Choose output…" set it to Devices.
    var settingsTab: SettingsTab = .devices

    /// Refreshed by `refreshMeters()`.
    private(set) var levels: (input: Float, output: Float) = (0, 0)
    private(set) var latencyMs = 0

    @ObservationIgnored private let engine: EngineControlling
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let deviceList: DeviceListing
    /// Nil in tests that do not care: the setting is then only stored.
    @ObservationIgnored private let loginItem: LoginItemControlling?
    /// The global bypass shortcut. Nil in tests that do not care (and in the test host): the
    /// shortcut is then only stored.
    @ObservationIgnored private let hotKey: HotKeyRegistering?
    /// Nil in tests that do not care: nothing is then ever flagged.
    @ObservationIgnored private let inputVolume: InputVolumeControlling?
    /// Whether turning monitoring on the first time shows the explanation. The app turns it on;
    /// models in tests that do not care leave it off.
    @ObservationIgnored private let showsFirstRun: Bool
    /// When settings changes are written. Immediate unless the app passes a debounced one.
    @ObservationIgnored private let saveScheduler: SaveScheduling

    /// What macOS itself uses for keyboard shortcuts; the bypass shortcut may not clash.
    @ObservationIgnored private let systemShortcuts: SystemShortcutsProviding

    /// The stored shortcut matched an enabled macOS shortcut at launch (the owner chose it, or
    /// the system one was turned on later). Settings warns under the recorder; cleared when a
    /// new shortcut is set.
    private(set) var shortcutClashesWithMacOS = false

    /// The first-run explanation is on screen: the owner turned monitoring on for the first
    /// time. Nothing has started and macOS has not been asked yet.
    private(set) var showsFirstRunExplanation = false

    /// While monitoring, the resolved input's macOS volume is at or below 5%: the panel says
    /// so and offers "Set to 60%".
    private(set) var inputVolumeLow = false

    /// Why the last "Open at login" change failed; shown under the toggle. Cleared by the next
    /// success.
    private(set) var loginItemError: String?
    /// The system is waiting for the owner to approve the login item: Settings shows an
    /// "Open Login Items…" button next to the message.
    private(set) var loginItemNeedsApproval = false

    /// Why the bypass shortcut could not be registered; shown under the recorder. Cleared by
    /// the next successful registration.
    private(set) var shortcutError: String?

    /// The Settings recorder is listening for a new shortcut. A press of the registered
    /// shortcut then ends recording with no change instead of toggling bypass (the hot key
    /// stays registered, and it reaches the app before the recorder can see it).
    private(set) var isRecordingShortcut = false

    init(engine: EngineControlling, store: SettingsStore, deviceList: DeviceListing = NoDevices(),
         loginItem: LoginItemControlling? = nil, hotKey: HotKeyRegistering? = nil,
         inputVolume: InputVolumeControlling? = nil, showsFirstRun: Bool = false,
         saveScheduler: SaveScheduling = ImmediateSave(),
         systemShortcuts: SystemShortcutsProviding = NoSystemShortcuts()) {
        self.systemShortcuts = systemShortcuts
        self.inputVolume = inputVolume
        self.showsFirstRun = showsFirstRun
        self.saveScheduler = saveScheduler
        self.engine = engine
        self.store = store
        self.deviceList = deviceList
        self.loginItem = loginItem
        self.hotKey = hotKey
        var loaded = store.load()
        loaded.repairProfiles()
        // The system is the truth for the login item: the owner can change it in System Settings.
        var syncedLoginItem = false
        if let loginItem {
            let status = loginItem.status
            if loaded.openAtLogin != (status == .enabled) {
                loaded.openAtLogin = status == .enabled
                syncedLoginItem = true
            }
            if status == .requiresApproval {
                loginItemNeedsApproval = true
                loginItemError = loginItemApprovalMessage
            }
        }
        // The shortcut rule holds for stored settings too (hand-edited, or from an older build):
        // one with fewer than two of ⌃ ⌥ ⌘ is replaced by the default before anything registers it.
        var replacedShortcut = false
        if !loaded.bypassShortcut.isAllowed {
            loaded.bypassShortcut = .defaultBypass
            replacedShortcut = true
        }
        if syncedLoginItem || replacedShortcut { store.save(loaded) }
        // One that macOS also uses is kept (the owner chose it) but flagged.
        shortcutClashesWithMacOS = systemShortcuts.enabledSystemShortcuts().contains(loaded.bypassShortcut)
        settings = loaded
        state = engine.state
        nrStatus = engine.nrStatus

        engine.input = loaded.input
        engine.output = loaded.output
        if engine.nrModel != loaded.nrModel { engine.nrModel = loaded.nrModel }
        engine.onStateChange = { [weak self] in
            self?.state = $0
            self?.updateInputVolumeLow()
        }
        engine.onNRStatusChange = { [weak self] in self?.nrStatus = $0 }

        if loaded.startOnLaunch { setOn(true) }
    }

    // MARK: - Profiles

    /// The selected profile. Setting it edits that profile in `settings.profiles` (its name is
    /// kept; use `renameProfile`) and pushes params.
    var currentProfile: Profile {
        get { settings.profiles[selectedIndex] }
        set {
            var edited = newValue
            edited.name = settings.profiles[selectedIndex].name
            settings.profiles[selectedIndex] = edited
        }
    }

    /// Changes the selected profile in place (the panel's controls).
    func editCurrentProfile(_ change: (inout Profile) -> Void) {
        var p = currentProfile
        change(&p)
        currentProfile = p
    }

    func selectProfile(named name: String) {
        guard settings.profiles.contains(where: { $0.name == name }) else { return }
        settings.selectedProfileName = name
    }

    /// Restores a built-in profile to its shipped values. Custom profiles are left alone.
    func resetProfile(named name: String) {
        guard let original = Profile.builtIn.first(where: { $0.name == name }),
              let i = index(of: name) else { return }
        settings.profiles[i] = original
    }

    /// Saves the current profile's values as a new custom profile and selects it. Fails for an
    /// empty name or one already in use.
    @discardableResult
    func saveCurrentAsNew(name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAvailable(name) else { return false }
        var copy = currentProfile
        copy.name = name
        var s = settings
        s.profiles.append(copy)
        s.selectedProfileName = name
        settings = s
        return true
    }

    /// Renames a custom profile. Built-ins cannot be renamed.
    @discardableResult
    func renameProfile(_ name: String, to newName: String) -> Bool {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !AppSettings.isBuiltIn(name), let i = index(of: name), isAvailable(newName) else { return false }
        var s = settings
        s.profiles[i].name = newName
        if s.selectedProfileName == name { s.selectedProfileName = newName }
        settings = s
        return true
    }

    /// Deletes a custom profile; if it was selected, the first built-in is selected. Built-ins
    /// cannot be deleted.
    @discardableResult
    func deleteProfile(named name: String) -> Bool {
        guard !AppSettings.isBuiltIn(name), let i = index(of: name) else { return false }
        var s = settings
        s.profiles.remove(at: i)
        if s.selectedProfileName == name { s.selectedProfileName = s.profiles[0].name }
        settings = s
        return true
    }

    // MARK: - Settings

    /// Output volume in dB; clamped to `AppSettings.volumeRange`.
    func setVolumeDb(_ db: Float) { settings.volumeDb = db }
    func setNRModel(_ model: NRModel) { settings.nrModel = model }
    func setInput(_ input: DeviceRef?) { settings.input = input }
    func setOutput(_ output: OutputChoice) { settings.output = output }
    /// Registers or unregisters the login item, then saves the status the system reports
    /// afterwards: on only if it is enabled. Requires-approval is saved as off with the approval
    /// prompt. On failure the setting stays as it was (the toggle snaps back) and
    /// `loginItemError` says why.
    func setOpenAtLogin(_ on: Bool) {
        guard let loginItem else {
            settings.openAtLogin = on
            return
        }
        do {
            try loginItem.setEnabled(on)
        } catch {
            loginItemNeedsApproval = false
            loginItemError = error.localizedDescription
            return
        }
        let status = loginItem.status
        if status == .requiresApproval {
            // Registered, but not active until the owner approves it: the toggle stays off.
            loginItemNeedsApproval = true
            loginItemError = loginItemApprovalMessage
        } else {
            loginItemNeedsApproval = false
            loginItemError = nil
        }
        settings.openAtLogin = status == .enabled
    }
    /// The "Open Login Items…" button.
    func openLoginItemsSettings() { loginItem?.openSystemSettings() }
    func setStartOnLaunch(_ on: Bool) { settings.startOnLaunch = on }

    /// Registers the stored bypass shortcut. The app calls this once at launch, after the model
    /// exists. If it cannot be registered, `shortcutError` says why and the setting is kept.
    func registerBypassShortcut() {
        _ = register(settings.bypassShortcut)
    }

    /// Why a shortcut cannot be the bypass shortcut, nil if it can. The recorder and
    /// `setBypassShortcut` share this check.
    func shortcutProblem(_ shortcut: Shortcut) -> ShortcutProblem? {
        if !shortcut.isAllowed { return .tooFewModifiers }
        if systemShortcuts.enabledSystemShortcuts().contains(shortcut) { return .usedByMacOS }
        return nil
    }

    /// Changes the bypass shortcut. One with `shortcutProblem` is refused with no change,
    /// whoever asks. The new one is registered before the old one is released; if it cannot be
    /// registered, the old one stays (registered and saved) and `shortcutError` says why.
    func setBypassShortcut(_ shortcut: Shortcut) {
        guard shortcutProblem(shortcut) == nil, register(shortcut) else { return }
        settings.bypassShortcut = shortcut
        shortcutClashesWithMacOS = false
    }

    /// The recorder started or stopped listening.
    func setRecordingShortcut(_ on: Bool) { isRecordingShortcut = on }

    // MARK: - Monitoring

    /// Turns monitoring on or off. Repeating the current choice does nothing. Turning off
    /// also clears bypass.
    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        if on {
            if showsFirstRun && !settings.firstRunDone {
                showsFirstRunExplanation = true
                return
            }
            pushParams()
            engine.start()
        } else {
            engine.stop()
            bypassBeforeHold = nil
            bypass = false
        }
        isOn = on
        updateInputVolumeLow()
    }

    /// "Continue" on the first-run explanation: remembers it was seen, then starts, which is
    /// when macOS asks for microphone access.
    func continueFirstRun() {
        guard showsFirstRunExplanation else { return }
        showsFirstRunExplanation = false
        settings.firstRunDone = true
        setOn(true)
    }

    /// "Not now": back to Off. The explanation comes again the next time monitoring is turned on.
    func declineFirstRun() {
        showsFirstRunExplanation = false
    }

    /// "Set to 60%" on the low-volume warning.
    func fixInputVolume() {
        guard let inputVolume, let id = resolvedInputID() else { return }
        _ = inputVolume.setInputVolume(inputVolumeFixValue, of: id)
        updateInputVolumeLow()
    }

    /// Reads the resolved input's volume again. Runs on start, on device and state changes, and
    /// when the panel opens (`refreshDevices()`); clears when not monitoring.
    func updateInputVolumeLow() {
        var low = false
        if isOn, let inputVolume, let id = resolvedInputID(), let v = inputVolume.inputVolume(of: id) {
            low = v <= inputVolumeLowThreshold
        }
        if low != inputVolumeLow { inputVolumeLow = low }
    }

    private func resolvedInputID() -> UInt32? {
        guard let ref = settings.input else { return nil }
        return resolve(ref, in: deviceList.devices(), needsInput: true)?.id
    }

    /// "Hold to compare" pressed: unfiltered audio until `endHoldToCompare()`. Does nothing
    /// while off. Shares `bypass` with the shortcut.
    func beginHoldToCompare() {
        guard isOn, bypassBeforeHold == nil else { return }
        bypassBeforeHold = bypass
        bypassToggledDuringHold = false
        bypass = true
    }

    /// "Hold to compare" released: bypass returns to what it was before the press, so a hold
    /// while the shortcut has bypass on leaves it on. If the shortcut toggled bypass during
    /// the hold, its value stays.
    func endHoldToCompare() {
        guard let prior = bypassBeforeHold else { return }
        bypassBeforeHold = nil
        if !bypassToggledDuringHold { bypass = prior }
        bypassToggledDuringHold = false
    }

    /// The bypass toggle (the global shortcut, and the compare control's accessibility
    /// action). Does nothing while off.
    func toggleBypass() {
        guard isOn else { return }
        if bypassBeforeHold != nil { bypassToggledDuringHold = true }
        bypass.toggle()
    }

    /// The global shortcut was pressed: the same as `toggleBypass()` (nothing while off,
    /// otherwise flips `bypass`; during a hold, the toggle wins on release). While the recorder
    /// is listening it only ends recording, with no change.
    func toggleBypassFromShortcut() {
        if isRecordingShortcut {
            isRecordingShortcut = false
            return
        }
        toggleBypass()
    }

    /// Restarts the engine with the current params (the panel's "Try now"). Does nothing
    /// while off, or once a hung worker has poisoned the engine (`stop()` would get round the
    /// engine's own guard and only flicker through Starting). Unlike turning off and on again,
    /// it keeps bypass.
    func retry() {
        guard isOn, engine.canRetry else { return }
        engine.stop()
        pushParams()
        engine.start()
    }

    /// "Try again" on the noise-reduction card: asks the engine for the same model again, which
    /// retries a failed load. Does nothing unless the load failed.
    func retryNoiseReduction() {
        guard case .failed = nrStatus else { return }
        engine.nrModel = settings.nrModel
    }

    /// Writes a settings save that is still waiting (the app does this as it quits).
    func flushPendingSave() { saveScheduler.flush() }

    // MARK: - Presentation

    /// The menu-bar icon's drawing for the current state.
    var iconForm: IconForm {
        RadioMonitor.iconForm(state: effectiveState(state, isOn: isOn), nrStatus: nrStatus,
                              nrOn: effectiveProfile.nrOn, bypass: bypass)
    }

    /// The panel's status marker, words and action for the current state.
    var statusLine: StatusLine {
        RadioMonitor.statusLine(state: state, isOn: isOn, nrStatus: nrStatus, nrOn: effectiveProfile.nrOn,
                                bypass: bypass, latencyMs: latencyMs,
                                inputName: settings.input?.name ?? "", outputName: outputName,
                                outputIsRadio: macOutputIsRadio, canRetry: engine.canRetry)
    }

    /// The output picker's rows, from the devices last read, and the row of the saved choice.
    var outputMenu: (items: [OutputMenuItem], selectedID: String) {
        RadioMonitor.outputMenu(devices: devices, input: settings.input, current: settings.output)
    }

    /// Reads the device list again. The panel calls this when it opens and when the engine's
    /// state changes (a device came or went).
    func refreshDevices() {
        let now = deviceList.devices()
        if now != devices { devices = now }
        let uid = deviceList.defaultOutputUID()
        if uid != macOutputUID { macOutputUID = uid }
        updateInputVolumeLow()
    }

    /// Reads levels and latency from the engine. The panel calls this on a 100 ms timer while
    /// it is open; nothing else should call `engine.stats()`, whose block times reset per call.
    func refreshMeters() {
        levels = engine.levels()
        latencyMs = engine.stats().latencyMs
    }

    // MARK: - Private

    /// The current profile as it runs: noise reduction off where it is unavailable.
    private var effectiveProfile: Profile {
        var p = currentProfile
        if !nrAvailability(profile: p).available { p.nrOn = false }
        return p
    }

    /// Following the Mac, whose sound output (as last read) is the radio interface. From the
    /// cached device list: the status line is read on every redraw.
    private var macOutputIsRadio: Bool {
        guard settings.output == .systemDefault, let uid = macOutputUID,
              let out = devices.first(where: { $0.uid == uid && $0.outputChannels > 0 }) else { return false }
        return isRadioInterface(out, devices: devices, inputUID: settings.input?.uid, inputName: settings.input?.name)
    }

    private var outputName: String {
        if case .device(let ref) = settings.output { return ref.name }
        return ""
    }

    private var selectedIndex: Int { index(of: settings.selectedProfileName) ?? 0 }

    private func index(of name: String) -> Int? {
        settings.profiles.firstIndex { $0.name == name }
    }

    /// Whether a profile can be given this name: non-empty after trimming, not a built-in's name
    /// and not already in use.
    func isNameAvailable(_ name: String) -> Bool { isAvailable(name.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private func isAvailable(_ name: String) -> Bool {
        !name.isEmpty && index(of: name) == nil && !AppSettings.isBuiltIn(name)
    }

    /// Registers `shortcut` as the bypass shortcut (the registrar releases the old one only on
    /// success) and updates `shortcutError`. Without a registrar it always succeeds.
    private func register(_ shortcut: Shortcut) -> Bool {
        guard let hotKey else { return true }
        let ok = hotKey.register(shortcut) { [weak self] in self?.toggleBypassFromShortcut() }
        shortcutError = ok ? nil : hotKey.lastFailure.message
        return ok
    }

    private func pushParams() {
        engine.setParams(effectiveProfile.params(inputGainDb: 0, outputGainDb: settings.volumeDb, compare: bypass))
    }

    private func settingsChanged(from old: AppSettings) {
        guard settings != old else { return }
        // Saves the settings as they are when the save runs, so coalesced changes save the last.
        saveScheduler.schedule { [weak self] in
            guard let self else { return }
            self.store.save(self.settings)
        }
        if settings.input != old.input {
            engine.input = settings.input
            updateInputVolumeLow()
        }
        if settings.output != old.output { engine.output = settings.output }
        if settings.nrModel != old.nrModel { engine.nrModel = settings.nrModel }
        if settings.profiles != old.profiles || settings.selectedProfileName != old.selectedProfileName
            || settings.volumeDb != old.volumeDb {
            pushParams()
        }
    }
}

/// The Settings window's tabs (Settings.dc.html).
enum SettingsTab: String, CaseIterable {
    case devices, profiles, noiseReduction, general, about
}
