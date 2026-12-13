// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Input and output level bars, side by side. Fractions are 0...1 (`meterFraction`).
struct MetersView: View {
    let input: Double
    let output: Double

    var body: some View {
        HStack(spacing: 10) {
            meter("In", accessibility: "Input level", input)
            meter("Out", accessibility: "Output level", output)
        }
    }

    private func meter(_ label: String, accessibility: String, _ value: Double) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .leading)
            LevelBar(fraction: value)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
    }
}

/// Green up to 70% of full scale, turning orange by 90%.
private struct LevelBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(PanelStyle.track)
                LinearGradient(stops: [.init(color: PanelStyle.good, location: 0),
                                       .init(color: PanelStyle.good, location: 0.7),
                                       .init(color: PanelStyle.attention, location: 0.9)],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: g.size.width * min(max(fraction, 0), 1))
                    }
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
    }
}
