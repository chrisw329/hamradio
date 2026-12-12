import RadioEngine

/// The audio devices the pickers offer. The app passes the engine's `CoreAudioDeviceCatalog`;
/// tests pass a fake. Views never call CoreAudio themselves.
protocol DeviceListing {
    func devices() -> [AudioDevice]
}

extension CoreAudioDeviceCatalog: DeviceListing {}

/// No devices: for models that never show a picker.
struct NoDevices: DeviceListing {
    func devices() -> [AudioDevice] { [] }
}
