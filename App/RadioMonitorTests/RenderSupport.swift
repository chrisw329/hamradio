// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// The two appearances the renders are made in: light, and dark with the suffix "-dark".
enum RenderAppearance: CaseIterable {
    case light, dark

    var name: NSAppearance.Name { self == .light ? .aqua : .darkAqua }
    var colorScheme: ColorScheme { self == .light ? .light : .dark }
    var fileSuffix: String { self == .light ? "" : "-dark" }
    /// About the menu-bar panel's backing in each mode.
    var panelBackground: Color {
        self == .light ? Color(red: 0xF6 / 255, green: 0xF6 / 255, blue: 0xF8 / 255)
                       : Color(red: 0x26 / 255, green: 0x26 / 255, blue: 0x28 / 255)
    }
}

/// Hosts `view` in an offscreen window with `appearance` and writes it to `url` as a PNG.
/// ImageRenderer draws AppKit-backed controls (switches, sliders, pickers) as placeholders, so
/// the view is hosted and cached instead. `titled` also captures the window frame (Settings).
@MainActor
func writePNG(of view: some View, appearance: RenderAppearance, titled: Bool, settle: TimeInterval,
              to url: URL) throws {
    let host = NSHostingView(rootView: view.environment(\.colorScheme, appearance.colorScheme))
    let size = host.fittingSize
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: titled ? [.titled] : [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: appearance.name)
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(settle))
    let captured: NSView = titled ? (window.contentView!.superview ?? host) : host
    guard let rep = captured.bitmapImageRepForCachingDisplay(in: captured.bounds) else {
        throw RenderError.noBitmap
    }
    captured.cacheDisplay(in: captured.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { throw RenderError.noPNG }
    try png.write(to: url)
}

enum RenderError: Error { case noBitmap, noPNG }
