import AppKit
import SwiftUI
import RadioEngine
import Testing
@testable import RadioMonitor

/// Writes each Settings tab to a PNG when SETTINGS_RENDER_DIR is set (pass
/// TEST_RUNNER_SETTINGS_RENDER_DIR to xcodebuild). For looking at, not asserting.
@MainActor
struct SettingsRenderTests {
    @Test func renderSettingsForInspection() throws {
        guard let dir = ProcessInfo.processInfo.environment["SETTINGS_RENDER_DIR"] else { return }
        let url = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for tab in SettingsTab.allCases {
            try withDefaults { defaults, _ in
                let model = PanelScenario.monitoring.model(defaults: defaults)
                model.setInput(DeviceRef(uid: "preview-radio", name: "USB PnP Sound Device",
                                         manufacturer: "C-Media Electronics Inc."))
                model.settingsTab = tab
                if tab == .profiles { model.selectProfile(named: "CW") }
                let host = NSHostingView(rootView: SettingsView(model: model))
                let size = host.fittingSize
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                                      backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .aqua)
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let frameView = window.contentView!.superview ?? host
                let rep = try #require(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
                frameView.cacheDisplay(in: frameView.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                try png.write(to: url.appending(path: "\(tab.rawValue).png"))
            }
        }
    }
}
