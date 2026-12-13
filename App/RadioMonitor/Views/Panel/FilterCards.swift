// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The Notch and Crash limiter cards, side by side.
struct FilterCards: View {
    let model: AppModel

    var body: some View {
        let profile = model.currentProfile
        HStack(spacing: 10) {
            ToggleCard(title: "Notch", subtitle: notchText(profile: profile),
                       isOn: Binding(get: { profile.notchOn },
                                     set: { on in model.editCurrentProfile { $0.notchOn = on } }))
            ToggleCard(title: "Crash limiter", subtitle: "Static crashes",
                       isOn: Binding(get: { profile.crashLimiterOn },
                                     set: { on in model.editCurrentProfile { $0.crashLimiterOn = on } }))
        }
    }
}

private struct ToggleCard: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PanelStyle.track, lineWidth: 1))
    }
}
