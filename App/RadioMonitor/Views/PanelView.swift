// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The menu-bar panel (docs/design/Panel.dc.html): header and status, profile and filters,
/// then volume, output and the footer. Views talk only to `AppModel`.
struct PanelView: View {
    let model: AppModel

    /// Whether the panel's window is on screen. The window's occlusion state backs up
    /// appear/disappear, which a menu-bar window may not report on every close.
    @State private var windowVisible = true

    var body: some View {
        if model.showsFirstRunExplanation {
            FirstRunView(model: model)
        } else {
            panel
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            PanelHeader(model: model)
                .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                ProfilePicker(model: model)
                NoiseReductionSection(model: model)
                BandPassSection(model: model)
                FilterCards(model: model)
                CompareButton(model: model)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            VStack(spacing: 12) {
                VolumeRow(model: model)
                OutputPicker(model: model)
                PanelFooter()
            }
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        }
        .frame(width: PanelStyle.width)
        .tint(PanelStyle.accent)
        // Meters every 100 ms, only while the panel is on screen: the task ends when it closes
        // or its window is ordered out.
        .task(id: windowVisible) {
            guard windowVisible else { return }
            while !Task.isCancelled {
                if model.isOn { model.refreshMeters() }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .onAppear { model.refreshDevices() }
        .onChange(of: model.state) { model.refreshDevices() }
        // A release the panel never saw (it closed mid-hold) must not leave the audio unfiltered.
        .onDisappear { model.endHoldToCompare() }
        .onWindowVisibilityChange { visible in
            if !visible { model.endHoldToCompare() }
            if visible != windowVisible { windowVisible = visible }
            if visible { model.refreshDevices() }
        }
    }
}
