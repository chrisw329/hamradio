// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Colours and type from docs/design/Panel.dc.html. Colour always comes with a shape or words.
/// Colours that text or thin marks use adapt to dark mode.
enum PanelStyle {
    static let accent = Color(red: 0x00 / 255, green: 0x66 / 255, blue: 0xCC / 255)
    static let good = Color(red: 0x1F / 255, green: 0x7A / 255, blue: 0x3D / 255)
    /// The design's #B25000 in light mode; the system orange in dark mode, where #B25000 is too
    /// dark to read as text (about 2.8:1). Used for the error notes, the triangle and the meters.
    /// (The system orange in light mode would be about 2:1 on the light window, so it is not
    /// used there.)
    static let attention = Color(nsColor: NSColor(name: "RadioMonitor.attention") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemOrange
            : NSColor(srgbRed: 0xB2 / 255, green: 0x50 / 255, blue: 0x00 / 255, alpha: 1)
    })
    static let offGrey = Color(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255)
    /// The Starting marker's dashed ring.
    static let ringGrey = Color(nsColor: .secondaryLabelColor)
    static let track = Color.primary.opacity(0.1)
    static let width: CGFloat = 380
    /// The label column of the Strength, Volume and Output rows.
    static let labelWidth: CGFloat = 58
}

/// "PROFILE": small, semibold, secondary, upper case.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row label in the label column ("Strength", "Volume", "Output").
struct RowLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(width: PanelStyle.labelWidth, alignment: .leading)
    }
}
