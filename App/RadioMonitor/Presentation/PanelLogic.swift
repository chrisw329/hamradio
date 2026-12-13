// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import RadioEngine

// The panel's words and numbers that are not the status line (Panel.dc.html).

/// Noise reduction is a voice model: in CW, AM and Raw its controls are shown as unavailable,
/// with the reason, not hidden. `Profile` has no mode, so this goes by the built-in names; a
/// custom profile counts as voice.
func nrAvailability(profile: Profile) -> (available: Bool, reason: String?) {
    let carrierModes: Set<String> = ["CW", "AM", "Raw"]
    guard carrierModes.contains(profile.name) else { return (true, nil) }
    return (false, "Voice only: it treats a steady carrier as noise")
}

/// The line under "Noise reduction".
func nrSubtitle(profile: Profile, model: NRModel) -> String {
    guard nrAvailability(profile: profile).available else { return "Unavailable in \(profile.name)" }
    return profile.nrOn ? "\(nrModelLabel(model)) · voice model" : "Off"
}

/// The band-pass range in the design's form, "300 – 2700 Hz", or "Off in Raw".
func bandText(profile: Profile) -> String {
    guard profile.bandpassOn else { return "Off in \(profile.name)" }
    return "\(Int(profile.bandpassLowHz.rounded())) – \(Int(profile.bandpassHighHz.rounded())) Hz"
}

func notchText(profile: Profile) -> String {
    profile.notchOn ? "\(Int(profile.notchHz.rounded())) Hz" : "Off"
}

/// The band-pass slider's range and step (Panel.dc.html: 100 Hz to 4 kHz).
enum BandPass {
    static let range: ClosedRange<Float> = 100...4000
    static let step: Float = 50
    /// The narrowest band the slider allows.
    static let minimumWidth: Float = 100

    /// A knob dragged `dx` points from where it was when the drag began, snapped to `step`;
    /// nil while it has not moved, so a click never changes (or snaps) the value. The caller
    /// clamps to the range and the other knob.
    static func dragged(from start: Float, by dx: CGFloat, hzPerPoint: Float) -> Float? {
        guard dx != 0 else { return nil }
        return ((start + Float(dx) * hzPerPoint) / step).rounded() * step
    }
}

/// One knob drag: remembers the value when the drag began, so each update is measured from
/// there and not from where the knob has since moved.
struct KnobDrag {
    private(set) var start: Float?

    /// The new value for a drag update, or nil when there is nothing to change. `current` is
    /// the knob's value now; it is used only as the start on the first update.
    mutating func update(current: Float, translation dx: CGFloat, hzPerPoint: Float) -> Float? {
        let from = start ?? current
        start = from
        return BandPass.dragged(from: from, by: dx, hzPerPoint: hzPerPoint)
    }

    mutating func end() { start = nil }
}

/// The noise-reduction strength slider: 0 to 100, with a mark at the shipped 38.
enum Strength {
    static let range: ClosedRange<Float> = 0...100
    static let mark: Float = 38
}

/// A peak level (linear, 1 = full scale) as a meter fraction: -60 dBFS and below is empty,
/// 0 dBFS and above is full.
func meterFraction(peak: Float) -> Double {
    guard peak > 0 else { return 0 }
    let db = 20 * log10(Double(peak))
    return min(max((db + 60) / 60, 0), 1)
}
