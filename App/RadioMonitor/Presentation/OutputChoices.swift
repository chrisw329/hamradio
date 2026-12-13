// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioEngine

/// One row of the output picker (panel and Settings → Devices).
struct OutputMenuItem: Identifiable, Equatable {
    /// "system", "device:<uid>", or "missing" for a saved device that is not connected.
    var id: String
    var title: String
    var choice: OutputChoice
}

/// Whether `device` is the radio interface, whose outputs carry the radio's transmit audio. That
/// is the selected input, matched by UID, and by name when the saved input has no UID or its UID
/// matches no device (the UID changes with the USB port). Whatever the selection, any device
/// with the shipped default input's name and manufacturer (the Digirig) is the radio interface
/// too.
func isRadioInterface(_ device: AudioDevice, devices: [AudioDevice], inputUID: String?, inputName: String?) -> Bool {
    let digirig = AppSettings.defaultInput
    if device.name == digirig.name && device.manufacturer == digirig.manufacturer { return true }
    let uid = inputUID ?? ""
    let name = inputName ?? ""
    if !uid.isEmpty && devices.contains(where: { $0.uid == uid }) { return device.uid == uid }
    return !name.isEmpty && device.name == name
}

/// "Follow the Mac's sound output" first, then every device with output channels except the
/// radio interface (`isRadioInterface`), which is never offered as an output.
func outputChoices(devices: [AudioDevice], inputUID: String?, inputName: String? = nil) -> [OutputMenuItem] {
    func isRadio(_ d: AudioDevice) -> Bool {
        isRadioInterface(d, devices: devices, inputUID: inputUID, inputName: inputName)
    }
    let follow = OutputMenuItem(id: "system", title: "Follow the Mac's sound output", choice: .systemDefault)
    let outputs = devices.filter { $0.outputChannels > 0 && !isRadio($0) }.map { d in
        OutputMenuItem(id: "device:\(d.uid)", title: d.name,
                       choice: .device(DeviceRef(uid: d.uid, name: d.name, manufacturer: d.manufacturer)))
    }
    return [follow] + outputs
}

/// The picker's rows and the row that shows the saved choice. A saved device is found by UID,
/// then by name and manufacturer (as the engine resolves it); one that is not connected gets
/// its own row, so the picker keeps the choice instead of silently showing another.
func outputMenu(devices: [AudioDevice], input: DeviceRef?, current: OutputChoice)
    -> (items: [OutputMenuItem], selectedID: String) {
    var items = outputChoices(devices: devices, inputUID: input?.uid, inputName: input?.name)
    guard case .device(let ref) = current else { return (items, "system") }
    let refs = items.compactMap { item -> (String, DeviceRef)? in
        guard case .device(let r) = item.choice else { return nil }
        return (item.id, r)
    }
    if let byUID = refs.first(where: { $0.1.uid == ref.uid }) { return (items, byUID.0) }
    let byName = refs.filter { $0.1.name == ref.name && $0.1.manufacturer == ref.manufacturer }
    if byName.count == 1 { return (items, byName[0].0) }
    let missing = OutputMenuItem(id: "missing", title: "\(ref.name) (not connected)", choice: current)
    items.append(missing)
    return (items, missing.id)
}
