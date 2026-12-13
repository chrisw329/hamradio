// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreAudio
import Foundation

/// Enumerates CoreAudio devices by reading properties only; it never opens an audio unit
/// or starts I/O, so it cannot trigger a microphone permission prompt.
///
/// Concurrency: `@unchecked Sendable`. The only mutable state is `onChange`, guarded by a
/// lock, so the catalog can be shared freely and the listener block (which runs on the
/// catalog's private serial queue) can read the handler safely. Main-actor isolation was
/// rejected because the protocol is synchronous and listeners fire off the main thread.
/// `onChange` is invoked on the catalog's queue; callers must hop to their own actor.
public final class CoreAudioDeviceCatalog: DeviceCatalog, @unchecked Sendable {
    private let queue = DispatchQueue(label: "radiomonitor.device-catalog")
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    private var listener: AudioObjectPropertyListenerBlock?
    private static let watched: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyServiceRestarted,
    ]

    public var onChange: (@Sendable () -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }

    public init() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onChange?()
        }
        listener = block
        for selector in Self.watched {
            var addr = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
        }
    }

    deinit {
        guard let block = listener else { return }
        for selector in Self.watched {
            var addr = Self.address(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
        }
    }

    public func devices() -> [AudioDevice] {
        var addr = Self.address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let uid = Self.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return AudioDevice(
                id: id, uid: uid,
                name: Self.string(id, kAudioObjectPropertyName) ?? "",
                manufacturer: Self.string(id, kAudioObjectPropertyManufacturer) ?? "",
                inputChannels: Self.channels(id, kAudioDevicePropertyScopeInput),
                outputChannels: Self.channels(id, kAudioDevicePropertyScopeOutput),
                sampleRate: Self.sampleRate(id))
        }
    }

    public func defaultOutputUID() -> String? {
        var addr = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return Self.string(id, kAudioDevicePropertyDeviceUID)
    }

    /// The device's input volume, 0...1, or nil when it has none to read (no such device, or no
    /// volume control on the input side). Reads the main element, then element 1.
    public func inputVolume(of id: UInt32) -> Float? {
        for element in Self.volumeElements {
            var addr = Self.volumeAddress(element)
            guard AudioObjectHasProperty(id, &addr) else { continue }
            var value = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr { return value }
        }
        return nil
    }

    /// Sets the device's input volume (clamped to 0...1). False when the device has no settable
    /// input volume or the write failed. Uses the main element, then element 1.
    @discardableResult
    public func setInputVolume(_ v: Float, of id: UInt32) -> Bool {
        var value = Float32(min(max(v.isNaN ? 0 : v, 0), 1))
        for element in Self.volumeElements {
            var addr = Self.volumeAddress(element)
            guard AudioObjectHasProperty(id, &addr) else { continue }
            var settable = DarwinBoolean(false)
            guard AudioObjectIsPropertySettable(id, &addr, &settable) == noErr, settable.boolValue else { continue }
            if AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr {
                return true
            }
        }
        return false
    }

    private static let volumeElements: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain, 1]

    private static func volumeAddress(_ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                   mScope: kAudioDevicePropertyScopeInput, mElement: element)
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// CoreAudio returns CFString properties retained (+1); takeRetainedValue balances that.
    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ref) == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }

    private static func channels(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func sampleRate(_ id: AudioObjectID) -> Double {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate) == noErr else { return 0 }
        return rate
    }
}
