// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import RadioEngine

/// Only invalid device IDs: a test must never change a real device's volume.
@Suite struct InputVolumeTests {
    @Test func invalidDeviceVolumeIsNil() {
        let catalog = CoreAudioDeviceCatalog()
        #expect(catalog.inputVolume(of: 0) == nil)
        #expect(catalog.inputVolume(of: 0xFFFF_FFF0) == nil)
    }

    @Test func settingInvalidDeviceVolumeFails() {
        let catalog = CoreAudioDeviceCatalog()
        #expect(catalog.setInputVolume(0.6, of: 0) == false)
        #expect(catalog.setInputVolume(0.6, of: 0xFFFF_FFF0) == false)
    }
}
