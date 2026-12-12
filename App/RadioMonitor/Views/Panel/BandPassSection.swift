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
            let x = { (hz: Float) -> CGFloat in
                inset + CGFloat((min(max(hz, bounds.lowerBound), bounds.upperBound) - bounds.lowerBound)
                                / (bounds.upperBound - bounds.lowerBound)) * width
            }
            let hz = { (x: CGFloat) -> Float in
                let f = Float(min(max((x - inset) / width, 0), 1))
                let raw = bounds.lowerBound + f * (bounds.upperBound - bounds.lowerBound)
                return (raw / BandPass.step).rounded() * BandPass.step
            }
            ZStack(alignment: .topLeading) {
                Capsule().fill(PanelStyle.track)
                    .frame(width: width, height: 4)
                    .offset(x: inset, y: 9)
                Capsule().fill(enabled ? PanelStyle.accent : PanelStyle.offGrey.opacity(0.5))
                    .frame(width: max(x(high) - x(low), 0), height: 4)
                    .offset(x: x(low), y: 9)
                handle(label: "Band-pass low edge", value: $low, at: x(low)) { location in
                    low = min(hz(location), high - BandPass.minimumWidth)
                } adjust: { up in
                    low = min(max(low + (up ? BandPass.step : -BandPass.step), bounds.lowerBound),
                              high - BandPass.minimumWidth)
                }
                handle(label: "Band-pass high edge", value: $high, at: x(high)) { location in
                    high = max(hz(location), low + BandPass.minimumWidth)
                } adjust: { up in
                    high = max(min(high + (up ? BandPass.step : -BandPass.step), bounds.upperBound),
                               low + BandPass.minimumWidth)
                }
            }
            .coordinateSpace(.named("band"))
        }
        .frame(height: 22)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.6)
    }

    private func handle(label: String, value: Binding<Float>, at x: CGFloat,
                        drag: @escaping (CGFloat) -> Void, adjust: @escaping (Bool) -> Void) -> some View {
        Circle()
            .fill(.white)
            .overlay(Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
            .frame(width: knob, height: knob)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("band"))
                .onChanged { drag($0.location.x) })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue("\(Int(value.wrappedValue.rounded())) hertz")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(true)
                case .decrement: adjust(false)
                @unknown default: break
                }
            }
            .position(x: x, y: 11)
    }
}
