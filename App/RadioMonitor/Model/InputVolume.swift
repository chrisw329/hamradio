// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioEngine

/// Reads and sets a device's macOS input volume. The app passes the engine's
/// `CoreAudioDeviceCatalog`; tests pass a fake, because a test must never change a real
/// device's volume.
@MainActor
protocol InputVolumeControlling {
    func inputVolume(of id: UInt32) -> Float?
    func setInputVolume(_ v: Float, of id: UInt32) -> Bool
}

extension CoreAudioDeviceCatalog: InputVolumeControlling {}

/// An input at or below this volume is treated as silent (the Digirig has arrived at 0 twice).
let inputVolumeLowThreshold: Float = 0.05
/// What "Set to 60%" sets.
let inputVolumeFixValue: Float = 0.6
