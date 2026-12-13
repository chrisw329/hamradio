// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
import RadioEngine
@testable import RadioMonitor

struct OutputChoicesTests {
    private static func device(_ uid: String, _ name: String, inputs: Int = 0, outputs: Int = 2,
                               manufacturer: String = "Apple Inc.") -> AudioDevice {
        AudioDevice(id: 0, uid: uid, name: name, manufacturer: manufacturer, inputChannels: inputs,
                    outputChannels: outputs, sampleRate: 48_000)
    }

    private let radio = device("radio-uid", "USB PnP Sound Device", inputs: 1, outputs: 2,
                               manufacturer: "C-Media Electronics Inc.")
    private let headphones = device("hp-uid", "External Headphones")
    private let speakers = device("spk-uid", "Mac mini Speakers")
    private let mic = device("mic-uid", "Desk Microphone", inputs: 1, outputs: 0)

    @Test func outputChoicesFollowFirst() {
        let items = outputChoices(devices: [headphones, speakers], inputUID: "radio-uid")
        #expect(items.first?.title == "Follow the Mac's sound output")
        #expect(items.first?.choice == .systemDefault)
        #expect(items.map(\.title) == ["Follow the Mac's sound output", "External Headphones", "Mac mini Speakers"])
        #expect(items[1].choice == .device(DeviceRef(uid: "hp-uid", name: "External Headphones",
                                                     manufacturer: "Apple Inc.")))
        #expect(Set(items.map(\.id)).count == items.count)
        // Nothing to list: following the Mac is still offered.
        #expect(outputChoices(devices: [], inputUID: nil).map(\.choice) == [.systemDefault])
    }

    @Test func outputChoicesExcludeRadioInterface() {
        let all = [radio, headphones, mic, speakers]
        // By UID. Input-only devices are never offered.
        #expect(outputChoices(devices: all, inputUID: "radio-uid").map(\.title)
                == ["Follow the Mac's sound output", "External Headphones", "Mac mini Speakers"])
        // The saved input has no UID (the shipped default): by name.
        #expect(outputChoices(devices: all, inputUID: "", inputName: "USB PnP Sound Device").map(\.title)
                == ["Follow the Mac's sound output", "External Headphones", "Mac mini Speakers"])
        #expect(outputChoices(devices: all, inputUID: nil, inputName: "USB PnP Sound Device").count == 3)
        // The saved UID is stale (moved to another USB port): still by name.
        #expect(outputChoices(devices: all, inputUID: "old-port-uid", inputName: "USB PnP Sound Device").count == 3)
        // A UID that matches wins over a name: a second device of the same name stays.
        let other = Self.device("other-uid", "USB PnP Sound Device", inputs: 1, outputs: 2)
        #expect(outputChoices(devices: [radio, other], inputUID: "radio-uid", inputName: "USB PnP Sound Device")
                .map(\.id) == ["system", "device:other-uid"])
    }

    /// The radio interface is never an output, even when it is not the selected input: its
    /// outputs carry the radio's transmit audio.
    @Test func radioInterfaceNeverOfferedEvenWhenNotTheInput() {
        let all = [radio, headphones, mic, speakers]
        let expected = ["Follow the Mac's sound output", "External Headphones", "Mac mini Speakers"]
        // No input chosen.
        #expect(outputChoices(devices: all, inputUID: nil).map(\.title) == expected)
        // Another input chosen.
        #expect(outputChoices(devices: all, inputUID: "mic-uid", inputName: "Desk Microphone").map(\.title) == expected)
        // Matched by name and manufacturer: another maker's device of that name is still offered.
        let other = Self.device("other-uid", "USB PnP Sound Device", inputs: 1, outputs: 2)
        #expect(outputChoices(devices: [radio, other], inputUID: nil).map(\.id) == ["system", "device:other-uid"])
    }

    @Test func outputMenuSelectsTheSavedChoice() {
        let devices = [radio, headphones, speakers]
        let input = DeviceRef(uid: "", name: "USB PnP Sound Device", manufacturer: "C-Media Electronics Inc.")

        let following = outputMenu(devices: devices, input: input, current: .systemDefault)
        #expect(following.selectedID == "system")

        let hp = DeviceRef(uid: "hp-uid", name: "External Headphones", manufacturer: "Apple Inc.")
        #expect(outputMenu(devices: devices, input: input, current: .device(hp)).selectedID == "device:hp-uid")

        // Saved with an older UID: found by name and manufacturer.
        let stale = DeviceRef(uid: "old", name: "External Headphones", manufacturer: "Apple Inc.")
        let restored = outputMenu(devices: devices, input: input, current: .device(stale))
        #expect(restored.selectedID == "device:hp-uid")
        #expect(restored.items.count == 3)

        // Unplugged: still shown, so the picker keeps the choice and says so.
        let gone = outputMenu(devices: [radio, speakers], input: input, current: .device(hp))
        #expect(gone.items.map(\.title)
                == ["Follow the Mac's sound output", "Mac mini Speakers", "External Headphones (not connected)"])
        #expect(gone.selectedID == gone.items.last?.id)
        #expect(gone.items.last?.choice == .device(hp))
    }
}
