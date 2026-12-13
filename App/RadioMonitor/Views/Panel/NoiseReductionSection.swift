// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The noise-reduction switch and strength. Voice only: in CW, AM and Raw it is shown as
/// unavailable, with the reason, not hidden.
struct NoiseReductionSection: View {
    let model: AppModel

    var body: some View {
        let profile = model.currentProfile
        let availability = nrAvailability(profile: profile)
        let active = availability.available && profile.nrOn
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Noise reduction").font(.system(size: 13, weight: .semibold))
                    Text(nrSubtitle(profile: profile, model: model.settings.nrModel))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if let reason = availability.reason {
                        Text(reason)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Toggle("Noise reduction", isOn: Binding(get: { active },
                                                        set: { on in model.editCurrentProfile { $0.nrOn = on } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!availability.available)
            }
            HStack(spacing: 10) {
                RowLabel("Strength")
                Slider(value: Binding(get: { profile.nrStrength },
                                      set: { v in model.editCurrentProfile { $0.nrStrength = v.rounded() } }),
                       in: Strength.range) {
                    Text("Strength")
                }
                .labelsHidden()
                .overlay { StrengthMark() }
                Text("\(Int(profile.nrStrength.rounded()))")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .frame(width: 24, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .disabled(!active)
            .opacity(active ? 1 : 0.45)
        }
    }
}

/// The mark under the Strength slider at the shipped 38. Drawn here because a single
/// `SliderTick` lands at the middle of the track (AppKit spaces tick marks evenly).
private struct StrengthMark: View {
    /// Half the regular slider knob: the knob's centre travels from here to the width minus this.
    private let knobInset: CGFloat = 10

    var body: some View {
        GeometryReader { g in
            let travel = max(g.size.width - 2 * knobInset, 0)
            let f = CGFloat((Strength.mark - Strength.range.lowerBound)
                            / (Strength.range.upperBound - Strength.range.lowerBound))
            Rectangle()
                .fill(PanelStyle.offGrey)
                .frame(width: 1, height: 4)
                .position(x: knobInset + f * travel, y: g.size.height / 2 + 12)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
