// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Where the audio plays: the Mac's sound output or a device, never the radio interface.
struct OutputPicker: View {
    let model: AppModel

    var body: some View {
        let menu = model.outputMenu
        HStack(spacing: 10) {
            RowLabel("Output")
            Picker("Output", selection: Binding(get: { menu.selectedID }, set: { id in
                if let item = menu.items.first(where: { $0.id == id }) { model.setOutput(item.choice) }
            })) {
                ForEach(menu.items) { Text($0.title).tag($0.id) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .buttonSizing(.flexible)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
