// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioEngine

/// The audio devices the pickers offer. The app passes the engine's `CoreAudioDeviceCatalog`;
/// tests pass a fake. Views never call CoreAudio themselves.
protocol DeviceListing {
    func devices() -> [AudioDevice]
    /// The UID of the Mac's sound output, if there is one.
    func defaultOutputUID() -> String?
}

extension CoreAudioDeviceCatalog: DeviceListing {}

/// No devices: for models that never show a picker.
struct NoDevices: DeviceListing {
    func devices() -> [AudioDevice] { [] }
    func defaultOutputUID() -> String? { nil }
}
