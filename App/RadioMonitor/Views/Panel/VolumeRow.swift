// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Output volume, over `AppSettings.volumeRange` in dB.
struct VolumeRow: View {
    let model: AppModel

    var body: some View {
        let db = model.settings.volumeDb
        HStack(spacing: 10) {
            RowLabel("Volume")
            Slider(value: Binding(get: { db }, set: { model.setVolumeDb($0.rounded()) }),
                   in: AppSettings.volumeRange) {
                Text("Volume")
            }
            .labelsHidden()
            .accessibilityValue("\(Int(db)) decibels")
        }
    }
}
