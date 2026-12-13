// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Open at login, start-on-launch and the bypass shortcut. The first two are off by default, so
/// audio never starts on its own.
struct GeneralTab: View {
    let model: AppModel

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Open Radio Monitor at login", isOn: Binding(get: { model.settings.openAtLogin },
                                                                   set: { model.setOpenAtLogin($0) }))
                if let error = model.loginItemError {
                    Text(error)
                        .font(SettingsStyle.note)
                        .foregroundStyle(PanelStyle.attention)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                    if model.loginItemNeedsApproval {
                        Button("Open Login Items…") { model.openLoginItemsSettings() }
                            .padding(.leading, 20)
                    }
                }
            }
            Toggle("Start monitoring when the app opens", isOn: Binding(get: { model.settings.startOnLaunch },
                                                                         set: { model.setStartOnLaunch($0) }))
            Text("Both are off by default, so audio never starts on its own.")
                .font(SettingsStyle.note).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Bypass the filters")
                    ShortcutRecorder(shortcut: model.settings.bypassShortcut,
                                     isRecording: Binding(get: { model.isRecordingShortcut },
                                                          set: { model.setRecordingShortcut($0) }),
                                     problem: { model.shortcutProblem($0) },
                                     onRecord: { model.setBypassShortcut($0) })
                }
                if let error = model.shortcutError {
                    Text(error)
                        .font(SettingsStyle.note)
                        .foregroundStyle(PanelStyle.attention)
                }
                if model.shortcutClashesWithMacOS {
                    Text(ShortcutProblem.launchWarning)
                        .font(SettingsStyle.note)
                        .foregroundStyle(PanelStyle.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Works while monitoring is on. Press it in any app for unfiltered audio, press "
                     + "again for filtered.")
                    .font(SettingsStyle.note).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
