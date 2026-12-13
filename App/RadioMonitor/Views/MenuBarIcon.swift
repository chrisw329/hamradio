// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// The `MenuBarExtra` label: one antenna mark whose drawing changes with the state (hollow tip,
/// dashed arcs, filter badge, warning badge), never colour. A template image, so macOS tints
/// it for light and dark menu bars. Geometry is the 18 x 18 SVG in docs/design/Main.dc.html.
struct MenuBarIcon: View {
    let form: IconForm

    var body: some View {
        Image(nsImage: Self.image(for: form))
    }

    static func image(for form: IconForm) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            // The knockout marks clear pixels; the layer keeps that to the icon's own drawing.
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            draw(form, in: cg)
            cg.endTransparencyLayer()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Radio Monitor, \(form.accessibilityName)"
        return image
    }

    /// Draws in SVG coordinates (y down, 18 x 18 view box) in black; the template supplies the tint.
    nonisolated private static func draw(_ form: IconForm, in cg: CGContext) {
        cg.setStrokeColor(NSColor.black.cgColor)
        cg.setFillColor(NSColor.black.cgColor)
        cg.setLineWidth(1.4)
        cg.setLineCap(.round)

        // Mast and base: M9 9 V16 M6.2 16 H11.8
        cg.move(to: CGPoint(x: 9, y: 9)); cg.addLine(to: CGPoint(x: 9, y: 16))
        cg.move(to: CGPoint(x: 6.2, y: 16)); cg.addLine(to: CGPoint(x: 11.8, y: 16))
        cg.strokePath()

        // Tip: circle (9, 7.2) r 1.5, hollow when off.
        let tip = CGRect(x: 9 - 1.5, y: 7.2 - 1.5, width: 3, height: 3)
        if form != .off { cg.fillEllipse(in: tip) }
        cg.strokeEllipse(in: tip)

        // Arcs: shown while starting (dashed 1.1 1.7) and monitoring.
        let arcs: Bool
        switch form {
        case .starting, .monitoringNROn, .monitoringNROff: arcs = true
        case .off, .attention: arcs = false
        }
        if arcs {
            if form == .starting { cg.setLineDash(phase: 0, lengths: [1.1, 1.7]) }
            // M5.6 4.6 Q4.1 7.2 5.6 9.8 M12.4 4.6 Q13.9 7.2 12.4 9.8
            arc(cg, from: (5.6, 4.6), control: (4.1, 7.2), to: (5.6, 9.8))
            arc(cg, from: (12.4, 4.6), control: (13.9, 7.2), to: (12.4, 9.8))
            // M3.4 2.6 Q0.9 7.2 3.4 11.8 M14.6 2.6 Q17.1 7.2 14.6 11.8
            arc(cg, from: (3.4, 2.6), control: (0.9, 7.2), to: (3.4, 11.8))
            arc(cg, from: (14.6, 2.6), control: (17.1, 7.2), to: (14.6, 11.8))
            cg.strokePath()
            cg.setLineDash(phase: 0, lengths: [])
        }

        switch form {
        case .monitoringNROn:
            // Filter badge: filled circle (14.6, 14.6) r 2.7, no stroke.
            cg.fillEllipse(in: CGRect(x: 14.6 - 2.7, y: 14.6 - 2.7, width: 5.4, height: 5.4))
            // Knockout dash: M13.4 14.6 H15.8, stroke 1.
            knockout(cg) {
                cg.move(to: CGPoint(x: 13.4, y: 14.6)); cg.addLine(to: CGPoint(x: 15.8, y: 14.6))
            }
        case .attention:
            // Warning badge: M14.6 10.6 L18 16.9 H11.2 Z, filled, stroke 0.6 with round joins.
            cg.move(to: CGPoint(x: 14.6, y: 10.6))
            cg.addLine(to: CGPoint(x: 18, y: 16.9))
            cg.addLine(to: CGPoint(x: 11.2, y: 16.9))
            cg.closePath()
            cg.setLineWidth(0.6)
            cg.setLineJoin(.round)
            cg.drawPath(using: .fillStroke)
            // Knockout "!": M14.6 12.7 V14.6 M14.6 15.8 V15.9, stroke 1.
            knockout(cg) {
                cg.move(to: CGPoint(x: 14.6, y: 12.7)); cg.addLine(to: CGPoint(x: 14.6, y: 14.6))
                cg.move(to: CGPoint(x: 14.6, y: 15.8)); cg.addLine(to: CGPoint(x: 14.6, y: 15.9))
            }
        case .off, .starting, .monitoringNROff:
            break
        }
    }

    /// Strokes the path `build` adds with the clear blend mode, width 1 and round caps, so the
    /// menu bar shows through.
    nonisolated private static func knockout(_ cg: CGContext, _ build: () -> Void) {
        cg.saveGState()
        cg.setBlendMode(.clear)
        cg.setLineWidth(1)
        cg.setLineCap(.round)
        build()
        cg.strokePath()
        cg.restoreGState()
    }

    nonisolated private static func arc(_ cg: CGContext, from a: (CGFloat, CGFloat), control c: (CGFloat, CGFloat),
                            to b: (CGFloat, CGFloat)) {
        cg.move(to: CGPoint(x: a.0, y: a.1))
        cg.addQuadCurve(to: CGPoint(x: b.0, y: b.1), control: CGPoint(x: c.0, y: c.1))
    }
}

extension IconForm {
    /// The names in Main.dc.html.
    var accessibilityName: String {
        switch self {
        case .off: "Off"
        case .starting: "Starting"
        case .monitoringNROn: "Monitoring, NR on"
        case .monitoringNROff: "Monitoring, NR off"
        case .attention: "Needs attention"
        }
    }
}
