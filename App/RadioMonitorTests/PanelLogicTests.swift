// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
import RadioEngine
@testable import RadioMonitor

/// A device list the tests control.
final class FakeDeviceList: DeviceListing {
    var list: [AudioDevice] = []
    /// The Mac's sound output, by UID.
    var defaultOutput: String?
    private(set) var reads = 0
    func devices() -> [AudioDevice] {
        reads += 1
        return list
    }
    func defaultOutputUID() -> String? { defaultOutput }
}

@MainActor
struct PanelLogicTests {
    private static let voiceOnly = "Voice only: it treats a steady carrier as noise"

    private func profile(_ name: String) -> Profile {
        Profile.builtIn.first { $0.name == name }!
    }

    @Test func nrUnavailableInCW() {
        let a = nrAvailability(profile: profile("CW"))
        #expect(a.available == false)
        #expect(a.reason == Self.voiceOnly)
        // AM too: the carrier is steady.
        #expect(nrAvailability(profile: profile("AM")).available == false)
        #expect(nrAvailability(profile: profile("AM")).reason == Self.voiceOnly)
    }

    @Test func nrUnavailableInRaw() {
        let a = nrAvailability(profile: profile("Raw"))
        #expect(a.available == false)
        #expect(a.reason == Self.voiceOnly)
    }

    @Test func nrAvailableInVoice() {
        let a = nrAvailability(profile: profile("Voice"))
        #expect(a.available)
        #expect(a.reason == nil)
        // Edited, Voice is still voice.
        var edited = profile("Voice")
        edited.nrOn = false
        #expect(nrAvailability(profile: edited).available)
    }

    @Test func nrSubtitleFollowsTheDesign() {
        #expect(nrSubtitle(profile: profile("Voice"), model: .standard) == "NNR Standard · voice model")
        #expect(nrSubtitle(profile: profile("Voice"), model: .premium) == "NNR Premium (Experimental) · voice model")
        var off = profile("Voice")
        off.nrOn = false
        #expect(nrSubtitle(profile: off, model: .standard) == "Off")
        #expect(nrSubtitle(profile: profile("CW"), model: .standard) == "Unavailable in CW")
    }

    @Test func bandTextFollowsTheDesign() {
        #expect(bandText(profile: profile("Voice")) == "300 – 2700 Hz")
        #expect(bandText(profile: profile("Raw")) == "Off in Raw")
        #expect(notchText(profile: profile("Voice")) == "Off")
        var notched = profile("Voice")
        notched.notchOn = true
        #expect(notchText(profile: notched) == "1000 Hz")
    }

    @Test func meterFractionIsDecibels() {
        #expect(meterFraction(peak: 0) == 0)
        #expect(meterFraction(peak: 1) == 1)
        #expect(meterFraction(peak: 2) == 1)
        #expect(abs(meterFraction(peak: 0.001) - 0) < 0.0001)        // -60 dBFS
        #expect(abs(meterFraction(peak: 0.1) - 2.0 / 3.0) < 0.001)   // -20 dBFS
    }

    @Test func holdToCompareRestoresPriorBypass() {
        withDefaults { defaults, _ in
            let engine = FakeEngine()
            let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults))

            // Off: holding does nothing.
            model.beginHoldToCompare()
            #expect(model.bypass == false)
            #expect(model.isHoldingCompare == false)
            model.endHoldToCompare()
            #expect(model.bypass == false)

            model.setOn(true)
            model.beginHoldToCompare()
            #expect(model.bypass)
            #expect(model.isHoldingCompare)
            #expect(engine.lastParams?.compare == 1)
            model.endHoldToCompare()
            #expect(model.bypass == false)
            #expect(model.isHoldingCompare == false)
            #expect(engine.lastParams?.compare == 0)

            // The shortcut has bypass on: a hold leaves it on after release.
            model.toggleBypass()
            model.beginHoldToCompare()
            #expect(model.bypass)
            model.endHoldToCompare()
            #expect(model.bypass)

            // Turned off mid-hold: the release does not bring bypass back.
            model.beginHoldToCompare()
            model.setOn(false)
            #expect(model.isHoldingCompare == false)
            model.endHoldToCompare()
            #expect(model.bypass == false)
            model.setOn(true)
            #expect(model.bypass == false)
        }
    }

    @Test func shortcutDuringHoldWins() {
        withDefaults { defaults, _ in
            let engine = FakeEngine()
            let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults))
            // Off: the shortcut does nothing.
            model.toggleBypass()
            #expect(model.bypass == false)

            model.setOn(true)
            model.toggleBypass()
            #expect(model.bypass)
            model.toggleBypass()
            #expect(model.bypass == false)

            // Toggled during a hold: the release keeps the toggled value.
            model.beginHoldToCompare()
            #expect(model.bypass)
            model.toggleBypass()
            #expect(model.bypass == false)
            #expect(model.isHoldingCompare)
            model.endHoldToCompare()
            #expect(model.bypass == false)
            #expect(model.isHoldingCompare == false)

            // Toggled twice during a hold: still the shortcut's value on release.
            model.beginHoldToCompare()
            model.toggleBypass()
            model.toggleBypass()
            model.endHoldToCompare()
            #expect(model.bypass)
            #expect(engine.lastParams?.compare == 1)

            // The next hold restores normally again.
            model.toggleBypass()
            model.beginHoldToCompare()
            model.endHoldToCompare()
            #expect(model.bypass == false)
        }
    }

    @Test func nrMaskedInUnavailableProfile() {
        withDefaults { defaults, _ in
            let engine = FakeEngine()
            engine.state = .running
            engine.nrStatus = .ready(.standard)
            let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults))
            model.setOn(true)
            #expect(engine.lastParams?.nr_on == 1)       // Voice
            #expect(model.iconForm == .monitoringNROn)

            // A stored CW profile with NR on (edited, or from an older build).
            model.selectProfile(named: "CW")
            model.editCurrentProfile { $0.nrOn = true }
            #expect(model.currentProfile.nrOn)                        // the stored value is kept
            #expect(engine.lastParams?.nr_on == 0)       // but never runs
            #expect(model.iconForm == .monitoringNROff)
            #expect(model.statusLine.detail.hasPrefix("Noise reduction off · "))
            // A failed model does not matter where NR cannot run.
            engine.onNRStatusChange?(.failed(reason: "x", active: nil))
            #expect(model.iconForm == .monitoringNROff)
            #expect(model.statusLine.word == "Monitoring")
            // Off and on again: still masked in the first push.
            model.setOn(false)
            model.setOn(true)
            #expect(engine.lastParams?.nr_on == 0)
        }
    }

    @Test func bandDragKeepsValueOnClick() {
        // A click (no movement) changes nothing, even an off-grid custom value.
        #expect(BandPass.dragged(from: 333, by: 0, hzPerPoint: 12) == nil)
        // Movement is relative to the value at the start, snapped to the step.
        #expect(BandPass.dragged(from: 300, by: 5, hzPerPoint: 12) == 350)     // 360 -> 350
        #expect(BandPass.dragged(from: 300, by: -2, hzPerPoint: 12) == 300)    // 276 -> 300
        #expect(BandPass.dragged(from: 2700, by: -10, hzPerPoint: 12) == 2600) // 2580 -> 2600
    }

    @Test func knobDragIsMeasuredFromItsStart() {
        var drag = KnobDrag()
        // A click: nothing changes, but the start is taken.
        #expect(drag.update(current: 300, translation: 0, hzPerPoint: 12) == nil)
        // 30 pt then 60 pt from the same start: 300 + 360 -> 650, then 300 + 720 -> 1000.
        #expect(drag.update(current: 300, translation: 30, hzPerPoint: 12) == 650)
        // The knob has moved to 650; the next update must not build on that (650 + 720 = 1370).
        #expect(drag.update(current: 650, translation: 60, hzPerPoint: 12) == 1000)
        #expect(drag.start == 300)
        // A new drag starts from wherever the knob is then.
        drag.end()
        #expect(drag.update(current: 1000, translation: -5, hzPerPoint: 12) == 950)
        #expect(drag.start == 1000)
    }

    @Test func modelListsOutputsWithoutTheRadio() {
        withDefaults { defaults, _ in
            let list = FakeDeviceList()
            list.list = [
                AudioDevice(id: 1, uid: "radio", name: "USB PnP Sound Device", manufacturer: "C-Media Electronics Inc.",
                            inputChannels: 1, outputChannels: 2, sampleRate: 48_000),
                AudioDevice(id: 2, uid: "hp", name: "External Headphones", manufacturer: "Apple Inc.",
                            inputChannels: 0, outputChannels: 2, sampleRate: 48_000),
            ]
            let model = AppModel(engine: FakeEngine(), store: SettingsStore(defaults: defaults), deviceList: list)
            #expect(list.reads == 0)          // nothing is read until the panel asks
            model.refreshDevices()
            // The default input has no UID: excluded by name.
            #expect(model.outputMenu.items.map(\.title) == ["Follow the Mac's sound output", "External Headphones"])
            #expect(model.outputMenu.selectedID == "system")

            model.setOutput(model.outputMenu.items[1].choice)
            #expect(model.outputMenu.selectedID == "device:hp")
        }
    }

    @Test func statusLineNamesTheChosenOutput() {
        withDefaults { defaults, _ in
            let engine = FakeEngine()
            let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults))
            model.setOutput(.device(DeviceRef(uid: "hp", name: "External Headphones", manufacturer: "Apple Inc.")))
            model.setOn(true)
            engine.onStateChange?(.outputUnavailable)
            #expect(model.statusLine.detail.hasPrefix("External Headphones isn’t connected."))
            #expect(model.statusLine.action == .chooseOutput)
        }
    }

    /// Following the Mac, and macOS made the radio interface its sound output (it often does on
    /// replug): the engine refuses it, and the panel says why and how to fix it.
    @Test func outputUnavailableExplainsRadioAsMacOutput() {
        withDefaults { defaults, _ in
            let list = FakeDeviceList()
            list.list = [
                AudioDevice(id: 1, uid: "radio", name: "USB PnP Sound Device", manufacturer: "C-Media Electronics Inc.",
                            inputChannels: 1, outputChannels: 2, sampleRate: 48_000),
                AudioDevice(id: 2, uid: "hp", name: "External Headphones", manufacturer: "Apple Inc.",
                            inputChannels: 0, outputChannels: 2, sampleRate: 48_000),
            ]
            list.defaultOutput = "radio"
            let engine = FakeEngine()
            let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults), deviceList: list)
            model.setOn(true)
            engine.onStateChange?(.outputUnavailable)
            model.refreshDevices()
            let radioText = "The Mac's sound output is set to the radio interface, whose outputs carry the radio's transmit audio. Choose another output in System Settings → Sound, or pin one here."
            #expect(model.statusLine.detail == radioText)
            #expect(model.statusLine.action == .chooseOutput)

            // The Mac's output is not the radio interface: the general text.
            list.defaultOutput = "hp"
            model.refreshDevices()
            #expect(model.statusLine.detail
                    == "The chosen output isn’t connected. Radio Monitor won’t switch to another output by itself.")

            // A pinned output that is missing names that device, whatever the Mac's output is.
            list.defaultOutput = "radio"
            model.setOutput(.device(DeviceRef(uid: "spk", name: "Mac mini Speakers", manufacturer: "Apple Inc.")))
            model.refreshDevices()
            #expect(model.statusLine.detail.hasPrefix("Mac mini Speakers isn’t connected."))
        }
    }
}
