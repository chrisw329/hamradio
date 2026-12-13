// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
import RadioEngine
import Testing
@testable import RadioMonitor

/// Writes each Settings tab to a PNG when SETTINGS_RENDER_DIR is set (pass
/// TEST_RUNNER_SETTINGS_RENDER_DIR to xcodebuild), in light mode (`<tab>.png`) and dark mode
/// (`<tab>-dark.png`). General shows its three notes. For looking at, not asserting.
@MainActor
struct SettingsRenderTests {
    @Test func renderSettingsForInspection() throws {
        guard let dir = ProcessInfo.processInfo.environment["SETTINGS_RENDER_DIR"] else { return }
        let url = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for appearance in RenderAppearance.allCases {
            for tab in SettingsTab.allCases {
                try withDefaults { defaults, _ in
                    let model = tab == .general ? generalWithNotes(defaults) : PanelScenario.monitoring.model(defaults: defaults)
                    model.setInput(DeviceRef(uid: "preview-radio", name: "USB PnP Sound Device",
                                             manufacturer: "C-Media Electronics Inc."))
                    model.settingsTab = tab
                    if tab == .profiles { model.selectProfile(named: "CW") }
                    try writePNG(of: SettingsView(model: model), appearance: appearance, titled: true, settle: 0.3,
                                 to: url.appending(path: "\(tab.rawValue)\(appearance.fileSuffix).png"))
                }
            }
        }
    }

    /// A model whose login item awaits approval and whose shortcut is taken and
    /// also used by macOS: all three notes show.
    private func generalWithNotes(_ defaults: UserDefaults) -> AppModel {
        let login = FakeLoginItem()
        login.status = .requiresApproval
        let hotKey = FakeHotKey()
        hotKey.taken = [.defaultBypass]
        let model = AppModel(engine: FakeEngine(), store: SettingsStore(defaults: defaults),
                             deviceList: PreviewDevices(), loginItem: login, hotKey: hotKey,
                             systemShortcuts: FakeSystemShortcuts(enabled: [.defaultBypass]))
        model.registerBypassShortcut()
        return model
    }
}
