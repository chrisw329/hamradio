// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// "PROFILE" and a segmented control of the profiles; a pop-up menu once custom profiles
/// make too many for the panel's width.
struct ProfilePicker: View {
    let model: AppModel

    var body: some View {
        let profiles = model.settings.profiles.map(\.name)
        let selection = Binding(get: { model.currentProfile.name }, set: { model.selectProfile(named: $0) })
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Profile")
            if profiles.count <= 4 {
                picker(profiles, selection).pickerStyle(.segmented).buttonSizing(.flexible)
            } else {
                picker(profiles, selection).pickerStyle(.menu)
            }
        }
    }

    private func picker(_ names: [String], _ selection: Binding<String>) -> some View {
        Picker("Profile", selection: selection) {
            ForEach(names, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
        .controlSize(.large)
        .frame(maxWidth: .infinity)
    }
}
