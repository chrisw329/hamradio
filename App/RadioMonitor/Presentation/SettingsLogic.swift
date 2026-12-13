// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioEngine

// The Settings window's words and rules (Settings.dc.html).

/// What the Profiles tab offers for a profile: built-ins can be changed and reset, not renamed
/// or deleted; custom ones can be renamed and deleted (there is nothing to reset them to).
struct ProfileActions: Equatable {
    var canRename: Bool
    var canDelete: Bool
    var canReset: Bool
}

func profileActions(for name: String) -> ProfileActions {
    let builtIn = AppSettings.isBuiltIn(name)
    return ProfileActions(canRename: !builtIn, canDelete: !builtIn, canReset: builtIn)
}

/// The three lines under the profile's name.
func profileSummary(_ p: Profile) -> [String] {
    let band = p.bandpassOn ? "Band-pass \(Int(p.bandpassLowHz.rounded())) – \(Int(p.bandpassHighHz.rounded())) Hz"
                            : "Band-pass off"
    let nr = nrAvailability(profile: p).available
        ? (p.nrOn ? "Noise reduction on, strength \(Int(p.nrStrength.rounded()))" : "Noise reduction off")
        : "Noise reduction unavailable in \(p.name)"
    let notch = p.notchOn ? "Notch \(Int(p.notchHz.rounded())) Hz" : "Notch off"
    return [band, nr, "\(notch) · Crash limiter \(p.crashLimiterOn ? "on" : "off")"]
}

/// One noise-reduction model's row in Settings → Noise reduction. The percentages are the cost
/// measured on this Mac.
func nrModelOption(_ model: NRModel) -> (title: String, detail: String) {
    switch model {
    case .standard:
        ("Standard", "about 22% of one core on this Mac. Recommended.")
    case .premium:
        ("Premium (Experimental)", "about 35% of one core. Sometimes clearer on very weak signals.")
    }
}

/// One row of the radio input picker.
struct InputMenuItem: Identifiable, Equatable {
    /// "device:<uid>", or "missing" for a saved device that is not connected.
    var id: String
    var title: String
    var ref: DeviceRef
}

/// The radio input picker's rows: input devices only, then a row for a saved device that is
/// not connected, so the picker keeps the choice. `selectedID` is "none" when no input is saved.
func inputMenu(devices: [AudioDevice], current: DeviceRef?) -> (items: [InputMenuItem], selectedID: String) {
    var items = devices.filter { $0.inputChannels > 0 }.map { d in
        InputMenuItem(id: "device:\(d.uid)", title: d.name,
                      ref: DeviceRef(uid: d.uid, name: d.name, manufacturer: d.manufacturer))
    }
    guard let current else { return (items, "none") }
    if !current.uid.isEmpty, let byUID = items.first(where: { $0.ref.uid == current.uid }) {
        return (items, byUID.id)
    }
    let byName = items.filter { $0.ref.name == current.name && $0.ref.manufacturer == current.manufacturer }
    if byName.count == 1 { return (items, byName[0].id) }
    items.append(InputMenuItem(id: "missing", title: "\(current.name) (not connected)", ref: current))
    return (items, "missing")
}
