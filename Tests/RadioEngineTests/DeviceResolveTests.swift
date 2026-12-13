// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import RadioEngine

private func dev(_ id: UInt32, uid: String, name: String = "USB PnP Sound Device",
                 mfr: String = "C-Media Electronics Inc.", inCh: Int = 1, outCh: Int = 2) -> AudioDevice {
    AudioDevice(id: id, uid: uid, name: name, manufacturer: mfr,
                inputChannels: inCh, outputChannels: outCh, sampleRate: 48000)
}

private let ref = DeviceRef(uid: "AppleUSBAudioEngine:C-Media Electronics Inc.:USB PnP Sound Device:1121000:2,1",
                            name: "USB PnP Sound Device", manufacturer: "C-Media Electronics Inc.")

@Suite struct DeviceResolveTests {
    @Test func resolvesByUID() {
        let a = dev(1, uid: ref.uid)
        let b = dev(2, uid: "other", name: "Mac mini Speakers", mfr: "Apple Inc.", inCh: 0)
        #expect(resolve(ref, in: [b, a], needsInput: true) == a)
    }

    @Test func resolvesByNameWhenUIDChanges() {
        let a = dev(1, uid: "AppleUSBAudioEngine:C-Media Electronics Inc.:USB PnP Sound Device:1122000:2,1")
        let b = dev(2, uid: "other", name: "Mac mini Speakers", mfr: "Apple Inc.", inCh: 0)
        #expect(resolve(ref, in: [b, a], needsInput: true) == a)
    }

    @Test func ambiguousNameReturnsNil() {
        let a = dev(1, uid: "x1")
        let b = dev(2, uid: "x2")
        #expect(resolve(ref, in: [a, b], needsInput: true) == nil)
    }

    @Test func ignoresDevicesWithoutInput() {
        let outOnly = dev(1, uid: "x1", inCh: 0)
        let both = dev(2, uid: "x2")
        #expect(resolve(ref, in: [outOnly, both], needsInput: true) == both)
        #expect(resolve(ref, in: [outOnly], needsInput: true) == nil)
        let sameUIDOutOnly = dev(3, uid: ref.uid, inCh: 0)
        #expect(resolve(ref, in: [sameUIDOutOnly], needsInput: true) == nil)
    }

    @Test func missingDeviceReturnsNil() {
        let b = dev(2, uid: "other", name: "Mac mini Speakers", mfr: "Apple Inc.", inCh: 0)
        #expect(resolve(ref, in: [b], needsInput: false) == nil)
        #expect(resolve(ref, in: [], needsInput: true) == nil)
    }
}
