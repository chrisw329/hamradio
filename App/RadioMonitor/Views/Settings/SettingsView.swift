// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The Settings window: Devices, Profiles, Noise reduction, General and About
/// (Settings.dc.html). Views talk only to `AppModel`.
struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView(selection: Binding(get: { model.settingsTab }, set: { model.settingsTab = $0 })) {
            Tab("Devices", systemImage: "cable.connector", value: SettingsTab.devices) { DevicesTab(model: model) }
            Tab("Profiles", systemImage: "slider.horizontal.3", value: SettingsTab.profiles) { ProfilesTab(model: model) }
            Tab("Noise reduction", systemImage: "waveform.badge.minus", value: SettingsTab.noiseReduction) {
                NoiseReductionTab(model: model)
            }
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) { GeneralTab(model: model) }
            Tab("About", systemImage: "info.circle", value: SettingsTab.about) { AboutTab() }
        }
        .frame(width: SettingsStyle.width, height: SettingsStyle.height)
        .onAppear { model.refreshDevices() }
    }
}

enum SettingsStyle {
    static let width: CGFloat = 620
    static let height: CGFloat = 400
    /// Secondary text under controls (the design's 12 px grey).
    static let note = Font.system(size: 12)
}

/// A tab's content, padded and top-left aligned.
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) { content }
            .font(.system(size: 13))
            .padding(.horizontal, 40)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
