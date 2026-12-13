// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
import RadioDSP
import RadioEngine
@testable import RadioMonitor

@MainActor
struct AppModelTests {
    private func makeModel(_ defaults: UserDefaults, engine: FakeEngine = FakeEngine()) -> (AppModel, FakeEngine) {
        (AppModel(engine: engine, store: SettingsStore(defaults: defaults)), engine)
    }

    @Test func startsOff() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            #expect(model.isOn == false)
            #expect(model.state == .off)
            #expect(engine.calls.contains(.start) == false)
        }
    }

    @Test func setOnStartsEngineWithParams() throws {
        try withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setOn(true)
            #expect(model.isOn)
            let startAt = try #require(engine.calls.firstIndex(of: .start))
            let paramsAt = try #require(engine.calls.firstIndex(of: .setParams))
            #expect(paramsAt < startAt)
            let p = try #require(engine.lastParams)
            #expect(p.compare == 0)
            #expect(p.input_gain_db == 0)
            #expect(p.nr_on == 1)          // Voice is the default profile

            model.setOn(false)
            #expect(model.isOn == false)
            #expect(engine.calls.last == .stop)
        }
    }

    @Test func profileSwitchPushesParams() throws {
        try withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.selectProfile(named: "CW")
            #expect(model.currentProfile.name == "CW")
            let p = try #require(engine.lastParams)
            #expect(p.nr_on == 0)
            #expect(p.bandpass_low_hz == 500)
            #expect(p.bandpass_high_hz == 900)
        }
    }

    @Test func editingCurrentProfileUpdatesStoreAndParams() throws {
        try withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            var voice = model.currentProfile
            voice.bandpassHighHz = 3000
            voice.nrStrength = 60
            model.currentProfile = voice
            let p = try #require(engine.lastParams)
            #expect(p.bandpass_high_hz == 3000)
            #expect(p.nr_strength == 60)
            let stored = SettingsStore(defaults: defaults).load()
            #expect(stored.profiles.first { $0.name == "Voice" }?.bandpassHighHz == 3000)
            #expect(model.settings.profiles.first { $0.name == "Voice" }?.nrStrength == 60)
        }
    }

    @Test func editsPersistAcrossRelaunch() {
        withDefaults { defaults, _ in
            do {
                let (model, _) = makeModel(defaults)
                model.selectProfile(named: "AM")
                var am = model.currentProfile
                am.bandpassLowHz = 200
                model.currentProfile = am
                model.setVolumeDb(-6)
            }
            let (relaunched, engine) = makeModel(defaults)
            #expect(relaunched.currentProfile.name == "AM")
            #expect(relaunched.currentProfile.bandpassLowHz == 200)
            #expect(relaunched.settings.volumeDb == -6)
            #expect(engine.calls.isEmpty)   // still off after relaunch
        }
    }

    @Test func resetRestoresBuiltIn() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            var voice = model.currentProfile
            voice.bandpassLowHz = 100
            model.currentProfile = voice
            model.resetProfile(named: "Voice")
            #expect(model.currentProfile == Profile.builtIn[0])
            #expect(SettingsStore(defaults: defaults).load().profiles[0] == Profile.builtIn[0])
            #expect(engine.lastParams?.bandpass_low_hz == 300)
        }
    }

    @Test func builtInsCannotBeDeleted() {
        withDefaults { defaults, _ in
            let (model, _) = makeModel(defaults)
            for builtIn in Profile.builtIn {
                #expect(model.deleteProfile(named: builtIn.name) == false)
                #expect(model.renameProfile(builtIn.name, to: "Mine") == false)
            }
            #expect(model.settings.profiles == Profile.builtIn)

            #expect(model.saveCurrentAsNew(name: "Net"))
            #expect(model.currentProfile.name == "Net")
            #expect(model.saveCurrentAsNew(name: "Net") == false)      // duplicate
            #expect(model.saveCurrentAsNew(name: "Voice") == false)    // built-in name
            #expect(model.saveCurrentAsNew(name: "  ") == false)       // empty
            #expect(model.renameProfile("Net", to: "Evening net"))
            #expect(model.currentProfile.name == "Evening net")
            #expect(model.renameProfile("Evening net", to: "CW") == false)
            #expect(model.deleteProfile(named: "Evening net"))
            #expect(model.settings.profiles == Profile.builtIn)
            #expect(model.currentProfile.name == "Voice")               // reselected
        }
    }

    @Test func bypassSetsCompare() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setOn(true)
            model.toggleBypass()
            #expect(engine.lastParams?.compare == 1)
            model.toggleBypass()
            #expect(engine.lastParams?.compare == 0)
        }
    }

    @Test func modelChangeReachesEngine() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setNRModel(.premium)
            #expect(engine.nrModel == .premium)
            let sets = engine.nrModelSets.count
            model.setVolumeDb(-3)                // unrelated change: no reload
            #expect(engine.nrModelSets.count == sets)
            #expect(SettingsStore(defaults: defaults).load().nrModel == .premium)

            engine.nrStatus = .ready(.premium)
            engine.onNRStatusChange?(.ready(.premium))
            #expect(model.nrStatus == .ready(.premium))
        }
    }

    @Test func startOnLaunchStarts() throws {
        try withDefaults { defaults, _ in
            var s = AppSettings()
            s.startOnLaunch = true
            SettingsStore(defaults: defaults).save(s)
            let (model, engine) = makeModel(defaults)
            #expect(model.isOn)
            let startAt = try #require(engine.calls.firstIndex(of: .start))
            #expect(engine.calls.prefix(startAt).contains(.setParams))
        }
    }

    @Test func defaultInputIsDigirig() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            let digirig = DeviceRef(uid: "", name: "USB PnP Sound Device", manufacturer: "C-Media Electronics Inc.")
            #expect(model.settings.input == digirig)
            #expect(engine.input == digirig)
            #expect(engine.output == .systemDefault)
            #expect(engine.nrModel == .standard)
        }
    }

    @Test func stateAndMetersFollowEngine() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            engine.onStateChange?(.running)
            #expect(model.state == .running)
            engine.fakeLevels = (-20, -12)
            engine.fakeStats.latencyMs = 42
            model.refreshMeters()
            #expect(model.levels.input == -20)
            #expect(model.levels.output == -12)
            #expect(model.latencyMs == 42)
        }
    }

    @Test func volumePushesOutputGain() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setVolumeDb(-9)
            #expect(engine.lastParams?.output_gain_db == -9)
            model.setVolumeDb(40)
            #expect(model.settings.volumeDb == 12)       // clamped to the range
        }
    }

    @Test func stopClearsBypass() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setOn(true)
            model.toggleBypass()
            model.setOn(false)
            #expect(model.bypass == false)
            #expect(engine.lastParams?.compare == 0)
            model.setOn(true)
            #expect(engine.lastParams?.compare == 0)   // starts filtered again
        }
    }

    @Test func setOnIsIdempotent() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setOn(false)                          // already off
            #expect(engine.calls.contains(.stop) == false)
            model.setOn(true)
            model.setOn(true)
            #expect(engine.calls.filter { $0 == .start }.count == 1)
            model.setOn(false)
            model.setOn(false)
            #expect(engine.calls.filter { $0 == .stop }.count == 1)
            #expect(model.isOn == false)
        }
    }

    @Test func retryRestartsEngine() throws {
        try withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setOn(true)
            model.toggleBypass()
            let before = engine.calls.count
            model.retry()
            #expect(Array(engine.calls.dropFirst(before)) == [.stop, .setParams, .start])
            #expect(model.isOn)
            #expect(model.bypass)                       // a retry is not a stop
            let p = try #require(engine.lastParams)
            #expect(p.compare == 1)
        }
    }

    /// A hung worker poisoned the engine: "Try now" would only flicker through Starting.
    @Test func retryDoesNothingWhenEngineCannotRetry() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setOn(true)
            engine.onStateChange?(.failed(reason: "Audio processing stopped responding. Quit and reopen Radio Monitor."))
            engine.canRetry = false
            let before = engine.calls
            model.retry()
            #expect(engine.calls == before)
            #expect(model.statusLine.action == nil)
            engine.canRetry = true
            #expect(model.statusLine.action == .retry)
        }
    }

    /// "Try again" on the noise-reduction card asks the engine for the same model again, which
    /// is how the engine retries a failed load.
    @Test func retryNoiseReductionReloadsFailedModel() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setNRModel(.premium)
            model.setOn(true)
            engine.onStateChange?(.running)
            let failed = NRStatus.failed(reason: "Noise reduction could not start", active: nil)
            engine.nrStatus = failed
            engine.onNRStatusChange?(failed)
            #expect(model.statusLine.action == .retryNoiseReduction)
            #expect(model.statusLine.secondAction == .showDetails)
            let sets = engine.nrModelSets.count
            model.retryNoiseReduction()
            #expect(engine.nrModelSets.count == sets + 1)
            #expect(engine.nrModelSets.last == .premium)
        }
    }

    @Test func retryNoiseReductionDoesNothingUnlessFailed() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            model.setOn(true)
            engine.onNRStatusChange?(.ready(.standard))
            let sets = engine.nrModelSets.count
            model.retryNoiseReduction()
            #expect(engine.nrModelSets.count == sets)
        }
    }

    /// Slider drags change settings many times a second: the saves are coalesced, and the last
    /// value is what gets saved.
    @Test func settingsSavesAreDebounced() {
        withDefaults { defaults, _ in
            let saver = DebouncedSave(delay: .seconds(3600), notificationCenter: NotificationCenter())
            let engine = FakeEngine()
            let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults), saveScheduler: saver)
            model.setVolumeDb(-3)
            model.setVolumeDb(-6)
            model.setVolumeDb(-9)
            #expect(engine.lastParams?.output_gain_db == -9)              // the audio follows at once
            #expect(SettingsStore(defaults: defaults).load().volumeDb == 0)   // not saved yet
            model.flushPendingSave()
            #expect(SettingsStore(defaults: defaults).load().volumeDb == -9)
        }
    }

    /// A save still waiting when the app quits is written before it goes.
    @Test func pendingSaveIsWrittenOnTerminate() {
        withDefaults { defaults, _ in
            let center = NotificationCenter()
            let saver = DebouncedSave(delay: .seconds(3600), notificationCenter: center)
            let model = AppModel(engine: FakeEngine(), store: SettingsStore(defaults: defaults), saveScheduler: saver)
            model.setVolumeDb(-12)
            #expect(SettingsStore(defaults: defaults).load().volumeDb == 0)
            center.post(name: NSApplication.willTerminateNotification, object: nil)
            #expect(SettingsStore(defaults: defaults).load().volumeDb == -12)
        }
    }

    @Test func debouncedSaveRunsOnlyTheLatestWorkOnce() {
        let saver = DebouncedSave(delay: .seconds(3600), notificationCenter: NotificationCenter())
        var ran: [Int] = []
        saver.schedule { ran.append(1) }
        saver.schedule { ran.append(2) }
        #expect(ran.isEmpty)
        saver.flush()
        #expect(ran == [2])
        saver.flush()                                   // nothing pending
        #expect(ran == [2])
    }

    @Test func retryWhileOffDoesNothing() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            let before = engine.calls
            model.retry()
            #expect(engine.calls == before)
            #expect(model.isOn == false)
        }
    }

    @Test func statusFollowsModel() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            #expect(model.iconForm == .off)
            #expect(model.statusLine.word == "Off")
            model.setOn(true)
            #expect(model.iconForm == .starting)        // engine has not reported yet
            engine.onStateChange?(.running)
            engine.onNRStatusChange?(.ready(.standard))
            #expect(model.iconForm == .monitoringNROn)
            #expect(model.statusLine.detail.hasPrefix("NNR Standard · "))
            model.toggleBypass()
            #expect(model.iconForm == .monitoringNROff)
            model.selectProfile(named: "CW")
            model.toggleBypass()
            #expect(model.iconForm == .monitoringNROff)
            #expect(model.statusLine.detail.hasPrefix("Noise reduction off · "))
            engine.onStateChange?(.waitingForInput)
            #expect(model.iconForm == .attention)
            #expect(model.statusLine.detail.hasPrefix("USB PnP Sound Device isn’t connected."))
        }
    }

    @Test func settersSaveAndApply() {
        withDefaults { defaults, _ in
            let (model, engine) = makeModel(defaults)
            let speakers = DeviceRef(uid: "uid-2", name: "Speakers", manufacturer: "Maker")
            let shortcut = Shortcut(keyCode: 5, modifiers: UInt32(controlKey | cmdKey))   // ⌃⌘G
            model.setInput(nil)
            model.setOutput(.device(speakers))
            model.setOpenAtLogin(true)
            model.setStartOnLaunch(true)
            model.setBypassShortcut(shortcut)
            #expect(engine.input == nil)
            #expect(engine.output == .device(speakers))
            let stored = SettingsStore(defaults: defaults).load()
            #expect(stored.input == nil)
            #expect(stored.output == .device(speakers))
            #expect(stored.openAtLogin)
            #expect(stored.startOnLaunch)
            #expect(stored.bypassShortcut == shortcut)
            #expect(stored == model.settings)
        }
    }

    @Test func runsAsInertTestHost() {
        #expect(RadioMonitorApp.isTestHost)
    }
}
