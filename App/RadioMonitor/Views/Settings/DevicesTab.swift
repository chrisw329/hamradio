// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioEngine
import SwiftUI

/// The radio input and the output. The radio interface is never offered as an output.
struct DevicesTab: View {
    let model: AppModel

    var body: some View {
        let input = inputMenu(devices: model.devices, current: model.settings.input)
        let output = model.outputMenu
        let following = model.settings.output == .systemDefault
        let deviceItems = output.items.filter { $0.id != "system" }
        SettingsPage {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 14) {
                GridRow {
                    label("Radio input", alignment: .center)
                    Picker("Radio input", selection: Binding(get: { input.selectedID }, set: { id in
                        if id == "none" { model.setInput(nil) }
                        else if let item = input.items.first(where: { $0.id == id }) { model.setInput(item.ref) }
                    })) {
                        if input.selectedID == "none" { Text("No input chosen").tag("none") }
                        ForEach(input.items) { Text($0.title).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 360, alignment: .leading)
                }
                GridRow {
                    label("Output", alignment: .top)
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Output", selection: Binding(get: { following }, set: { follow in
                            if follow { model.setOutput(.systemDefault) }
                            else if let first = deviceItems.first { model.setOutput(first.choice) }
                        })) {
                            Text("Follow the Mac's sound output").tag(true)
                            Text("Always use").tag(false)
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                        Picker("Output device", selection: Binding(get: { output.selectedID }, set: { id in
                            if let item = output.items.first(where: { $0.id == id }) { model.setOutput(item.choice) }
                        })) {
                            if following { Text("Choose a device").tag("system") }
                            ForEach(deviceItems) { Text($0.title).tag($0.id) }
                        }
                        .labelsHidden()
                        .disabled(following)
                        .frame(maxWidth: 300, alignment: .leading)
                        .padding(.leading, 20)
                        Text("The radio interface is never offered as an output: its outputs carry the radio's transmit audio. If the chosen output disappears, monitoring waits and says so.")
                            .font(SettingsStyle.note)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 420, alignment: .leading)
                    }
                }
                GridRow {
                    label("Sample rate", alignment: .center)
                    Text("48 kHz (set automatically)").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func label(_ text: String, alignment: VerticalAlignment) -> some View {
        Text(text)
            .frame(width: 100, alignment: .trailing)
            .gridColumnAlignment(.trailing)
            .padding(.top, alignment == .top ? 2 : 0)
    }
}
