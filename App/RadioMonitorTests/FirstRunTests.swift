// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
import RadioEngine
@testable import RadioMonitor

/// A device list with the saved input present, and a volume control that never touches a real device.
@MainActor
private final class FakeVolume: InputVolumeControlling {
    var volume: Float? = 0.5
    private(set) var sets: [(Float, UInt32)] = []
    func inputVolume(of id: UInt32) -> Float? { volume }
    func setInputVolume(_ v: Float, of id: UInt32) -> Bool {
        sets.append((v, id))
        volume = v
        return true
    }
}

private struct OneRadio: DeviceListing {
    func devices() -> [AudioDevice] {
        [AudioDevice(id: 7, uid: "", name: "USB PnP Sound Device", manufacturer: "C-Media Electronics Inc.",
                     inputChannels: 1, outputChannels: 2, sampleRate: 48_000)]
    }
    func defaultOutputUID() -> String? { nil }
}

@MainActor
struct FirstRunTests {
    private func make(_ defaults: UserDefaults, volume: FakeVolume? = nil, firstRun: Bool = true)
        -> (AppModel, FakeEngine) {
        let engine = FakeEngine()
        let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults), deviceList: OneRadio(),
                             inputVolume: volume, showsFirstRun: firstRun)
        return (model, engine)
    }

    @Test func firstRunShowsExplanationBeforePrompt() {
        withDefaults { defaults, _ in
            let (model, engine) = make(defaults)
            model.setOn(true)
            // Nothing starts (and so nothing asks macOS for permission) until Continue.
            #expect(model.showsFirstRunExplanation)
            #expect(model.isOn == false)
            #expect(engine.calls.contains(.start) == false)
            #expect(model.settings.firstRunDone == false)

            model.continueFirstRun()
            #expect(model.showsFirstRunExplanation == false)
            #expect(model.isOn)
            #expect(engine.calls.contains(.start))
            #expect(model.settings.firstRunDone)
        }
    }

    @Test func notNowStaysOff() {
        withDefaults { defaults, _ in
            let (model, engine) = make(defaults)
            model.setOn(true)
            model.declineFirstRun()
            #expect(model.showsFirstRunExplanation == false)
            #expect(model.isOn == false)
            #expect(engine.calls.contains(.start) == false)
            #expect(model.settings.firstRunDone == false)
            model.setOn(true)                    // asked again next time
            #expect(model.showsFirstRunExplanation)
        }
    }

    @Test func explanationIsOnlyOnce() {
        withDefaults { defaults, _ in
            let (model, _) = make(defaults)
            model.setOn(true)
            model.continueFirstRun()
            model.setOn(false)
            model.setOn(true)
            #expect(model.showsFirstRunExplanation == false)
            #expect(model.isOn)
            let (again, _) = make(defaults)      // a relaunch
            again.setOn(true)
            #expect(again.showsFirstRunExplanation == false)
        }
    }

    @Test func oldSettingsWithoutFirstRunDoneDecode() throws {
        var s = AppSettings()
        s.firstRunDone = true
        let data = try JSONEncoder().encode(s)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "firstRunDone")
        let old = try JSONSerialization.data(withJSONObject: json)
        #expect(try JSONDecoder().decode(AppSettings.self, from: old).firstRunDone == false)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data).firstRunDone)
    }

    @Test func zeroInputVolumeIsFlagged() {
        withDefaults { defaults, _ in
            let volume = FakeVolume()
            volume.volume = 0
            let (model, engine) = make(defaults, volume: volume, firstRun: false)
            #expect(model.inputVolumeLow == false)          // not monitoring
            model.setOn(true)
            #expect(model.inputVolumeLow)                   // checked on start

            volume.volume = 0.5                             // changed in System Settings
            engine.onStateChange?(.running)                 // checked on device changes
            #expect(model.inputVolumeLow == false)
            volume.volume = 0.05
            model.refreshDevices()                          // and when the panel opens
            #expect(model.inputVolumeLow)

            model.setOn(false)
            #expect(model.inputVolumeLow == false)          // clears when not monitoring
        }
    }

    @Test func noVolumeControlIsNotFlagged() {
        withDefaults { defaults, _ in
            let volume = FakeVolume()
            volume.volume = nil
            let (model, _) = make(defaults, volume: volume, firstRun: false)
            model.setOn(true)
            #expect(model.inputVolumeLow == false)
        }
    }

    @Test func fixSetsSixtyPercent() {
        withDefaults { defaults, _ in
            let volume = FakeVolume()
            volume.volume = 0
            let (model, _) = make(defaults, volume: volume, firstRun: false)
            model.setOn(true)
            model.fixInputVolume()
            #expect(volume.sets.count == 1)
            #expect(volume.sets.first?.0 == 0.6)
            #expect(volume.sets.first?.1 == 7)
            #expect(model.inputVolumeLow == false)
        }
    }

    @Test func helpTextIsExact() {
        #expect(noAudioHelp == "No audio? On the G90, use U-D or L-D mode so receive audio reaches the Digirig, and turn AF volume up.")
        let l = statusLine(state: .waitingForInput, isOn: true, nrStatus: .idle, nrOn: true, bypass: false,
                           latencyMs: 0, inputName: "USB PnP Sound Device", outputName: "")
        #expect(l.help == noAudioHelp)
    }
}
