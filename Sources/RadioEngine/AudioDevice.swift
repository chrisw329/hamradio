// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

public struct AudioDevice: Equatable, Sendable {
    public let id: UInt32            // AudioDeviceID, valid for this session only
    public let uid: String
    public let name: String
    public let manufacturer: String
    public let inputChannels: Int
    public let outputChannels: Int
    public let sampleRate: Double

    public init(id: UInt32, uid: String, name: String, manufacturer: String,
                inputChannels: Int, outputChannels: Int, sampleRate: Double) {
        self.id = id
        self.uid = uid
        self.name = name
        self.manufacturer = manufacturer
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
        self.sampleRate = sampleRate
    }
}

public struct DeviceRef: Codable, Equatable, Sendable {
    public var uid: String
    public var name: String
    public var manufacturer: String

    public init(uid: String, name: String, manufacturer: String) {
        self.uid = uid
        self.name = name
        self.manufacturer = manufacturer
    }
}

public enum OutputChoice: Codable, Equatable, Sendable {
    case systemDefault
    case device(DeviceRef)
}

public protocol DeviceCatalog: AnyObject {
    func devices() -> [AudioDevice]
    func defaultOutputUID() -> String?
    /// May be invoked on a catalog-owned queue; callers must hop to their own actor.
    var onChange: (@Sendable () -> Void)? { get set }
}

/// Finds the device a saved reference points at. The UID is tried first; the USB location
/// ID inside a UID changes with the port, so failing that, name and manufacturer are matched,
/// but only when exactly one device with the needed direction qualifies.
public func resolve(_ ref: DeviceRef, in devices: [AudioDevice], needsInput: Bool) -> AudioDevice? {
    let candidates = devices.filter { needsInput ? $0.inputChannels > 0 : $0.outputChannels > 0 }
    if let byUID = candidates.first(where: { $0.uid == ref.uid }) { return byUID }
    let byName = candidates.filter { $0.name == ref.name && $0.manufacturer == ref.manufacturer }
    return byName.count == 1 ? byName[0] : nil
}
