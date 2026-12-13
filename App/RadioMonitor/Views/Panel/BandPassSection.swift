// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// "Band-pass" with its range as text and a two-knob slider from 100 Hz to 4 kHz.
struct BandPassSection: View {
    let model: AppModel

    var body: some View {
        let profile = model.currentProfile
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Band-pass").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(bandText(profile: profile))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            RangeSlider(low: Binding(get: { profile.bandpassLowHz },
                                     set: { v in model.editCurrentProfile { $0.bandpassLowHz = v } }),
                        high: Binding(get: { profile.bandpassHighHz },
                                      set: { v in model.editCurrentProfile { $0.bandpassHighHz = v } }),
                        enabled: profile.bandpassOn)
            HStack {
                Text("100 Hz")
                Spacer()
                Text("4 kHz")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }
}

/// Two knobs on one track, in `BandPass.range`, snapped to `BandPass.step` and kept at least
/// `BandPass.minimumWidth` apart. Each knob is adjustable with VoiceOver.
struct RangeSlider: View {
    @Binding var low: Float
    @Binding var high: Float
    let enabled: Bool

    private let knob: CGFloat = 18
    private let bounds = BandPass.range

    var body: some View {
        GeometryReader { g in
            let inset = knob / 2
            let width = max(g.size.width - knob, 1)
            let hzPerPoint = (bounds.upperBound - bounds.lowerBound) / Float(width)
            let x = { (hz: Float) -> CGFloat in
                inset + CGFloat((min(max(hz, bounds.lowerBound), bounds.upperBound) - bounds.lowerBound)
                                / (bounds.upperBound - bounds.lowerBound)) * width
            }
            ZStack(alignment: .topLeading) {
                Capsule().fill(PanelStyle.track)
                    .frame(width: width, height: 4)
                    .offset(x: inset, y: 9)
                Capsule().fill(enabled ? PanelStyle.accent : PanelStyle.offGrey.opacity(0.5))
                    .frame(width: max(x(high) - x(low), 0), height: 4)
                    .offset(x: x(low), y: 9)
                RangeKnob(label: "Band-pass low edge", value: $low, hzPerPoint: hzPerPoint, size: knob) {
                    min(max($0, bounds.lowerBound), high - BandPass.minimumWidth)
                }
                .position(x: x(low), y: 11)
                RangeKnob(label: "Band-pass high edge", value: $high, hzPerPoint: hzPerPoint, size: knob) {
                    max(min($0, bounds.upperBound), low + BandPass.minimumWidth)
                }
                .position(x: x(high), y: 11)
            }
            // Drags are measured here, not in the knob's own space, which moves with the knob.
            .coordinateSpace(.named(RangeKnob.space))
        }
        .frame(height: 22)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.6)
    }
}

/// One knob. A drag moves the value by the pointer's travel from where the knob was when the
/// drag began, so grabbing it off-centre, or clicking it, changes nothing.
private struct RangeKnob: View {
    let label: String
    @Binding var value: Float
    let hzPerPoint: Float
    let size: CGFloat
    /// Keeps a new value within the range and clear of the other knob.
    let clamp: (Float) -> Float

    /// The track's coordinate space, which stays put while the knob moves.
    static let space = "band"

    /// The value when the current drag began.
    @State private var drag = KnobDrag()
    /// True during a drag; resets by itself when the drag ends or is cancelled, which also
    /// clears the start.
    @GestureState private var dragging = false

    var body: some View {
        Circle()
            .fill(.white)
            .overlay(Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
            .frame(width: size, height: size)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { change in
                    guard let moved = drag.update(current: value, translation: change.translation.width,
                                                  hzPerPoint: hzPerPoint) else { return }
                    let next = clamp(moved)
                    if next != value { value = next }
                }
                .onEnded { _ in drag.end() })
            .onChange(of: dragging) { _, now in if !now { drag.end() } }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue("\(Int(value.rounded())) hertz")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: value = clamp(value + BandPass.step)
                case .decrement: value = clamp(value - BandPass.step)
                @unknown default: break
                }
            }
    }
}
