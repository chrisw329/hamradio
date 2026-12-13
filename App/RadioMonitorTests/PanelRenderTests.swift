// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
import Testing
@testable import RadioMonitor

/// Writes the panel in each state to PNG files when PANEL_RENDER_DIR is set (pass
/// TEST_RUNNER_PANEL_RENDER_DIR to xcodebuild), in light mode (`<state>.png`) and dark mode
/// (`<state>-dark.png`). For looking at, not asserting.
@MainActor
struct PanelRenderTests {
    @Test func renderPanelsForInspection() throws {
        guard let dir = ProcessInfo.processInfo.environment["PANEL_RENDER_DIR"] else { return }
        let url = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for appearance in RenderAppearance.allCases {
            for scenario in PanelScenario.allCases {
                try withDefaults { defaults, _ in
                    let view = PanelView(model: scenario.model(defaults: defaults))
                        .background(appearance.panelBackground)
                    try writePNG(of: view, appearance: appearance, titled: false, settle: 0.2,
                                 to: url.appending(path: "\(scenario.rawValue)\(appearance.fileSuffix).png"))
                }
            }
        }
    }
}
