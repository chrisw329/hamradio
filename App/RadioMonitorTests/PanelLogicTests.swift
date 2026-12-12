import Foundation
import Testing
import RadioEngine
@testable import RadioMonitor

/// A device list the tests control.
final class FakeDeviceList: DeviceListing {
    var list: [AudioDevice] = []
    private(set) var reads = 0
    func devices() -> [AudioDevice] {
        reads += 1
        return list
    }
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
            model.bypass = true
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
}
