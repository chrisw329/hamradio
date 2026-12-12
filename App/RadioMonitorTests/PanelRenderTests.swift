import AppKit
import SwiftUI
import Testing
@testable import RadioMonitor

/// Writes the panel in each state to PNG files when PANEL_RENDER_DIR is set (pass
/// TEST_RUNNER_PANEL_RENDER_DIR to xcodebuild). For looking at, not asserting.
@MainActor
struct PanelRenderTests {
    @Test func renderPanelsForInspection() throws {
        guard let dir = ProcessInfo.processInfo.environment["PANEL_RENDER_DIR"] else { return }
        let url = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for scenario in PanelScenario.allCases {
            try withDefaults { defaults, _ in
                let model = scenario.model(defaults: defaults)
                let view = PanelView(model: model)
                    .background(Color(red: 0xF6 / 255, green: 0xF6 / 255, blue: 0xF8 / 255))
                    .environment(\.colorScheme, .light)
                // ImageRenderer draws AppKit-backed controls (switches, sliders, pickers) as
                // placeholders, so the panel is hosted in an offscreen window and cached instead.
                let host = NSHostingView(rootView: view)
                let size = host.fittingSize
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                      backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .aqua)
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                try png.write(to: url.appending(path: "\(scenario.rawValue).png"))
            }
        }
    }
}
