// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioEngine
import SwiftUI

/// The noise-reduction model, with what each costs on this Mac.
struct NoiseReductionTab: View {
    let model: AppModel

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 8) {
                Text("Model").fontWeight(.semibold)
                Picker("Model", selection: Binding(get: { model.settings.nrModel }, set: { model.setNRModel($0) })) {
                    ForEach(NRModel.allCases, id: \.self) { m in
                        let option = nrModelOption(m)
                        Text("\(option.title)\(Text(" — \(option.detail)").foregroundStyle(.secondary))").tag(m)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
            Text("WDSP neural noise reduction, trained on off-air HF noise. Voice only: it treats a steady carrier as noise, so it is off in CW, AM and Raw. Works best with the G90's AGC set well above the noise floor.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560, alignment: .leading)
        }
    }
}
