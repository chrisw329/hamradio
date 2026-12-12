import AVFoundation
import RadioEngine

/// Asks macOS for microphone access, which covers the radio interface's input.
struct MicrophonePermission: PermissionProviding {
    func request() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }
}
