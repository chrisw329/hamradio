import AppKit
import Carbon.HIToolbox
import SwiftUI

extension Shortcut {
    /// What a key press does to a recorder that is listening.
    enum Recording: Equatable {
        /// A usable shortcut: recording ends with it.
        case record(Shortcut)
        /// The key had none of ⌃, ⌥ or ⌘: recording goes on and says so.
        case needsModifier
        /// Esc: recording ends with no change.
        case cancel
    }

    /// The recorder's rule: Esc cancels; anything else needs at least one of ⌃, ⌥ or ⌘ (⇧ may
    /// be added). Caps Lock, Fn and other flags are not part of a shortcut.
    static func recorded(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Recording {
        if Int(keyCode) == kVK_Escape { return .cancel }
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        guard !flags.isDisjoint(with: [.control, .option, .command]) else { return .needsModifier }
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        return .record(Shortcut(keyCode: UInt32(keyCode), modifiers: modifiers))
    }
}

/// Click, then press a key combination with at least one of ⌃, ⌥ or ⌘; Esc cancels. Shows the
/// shortcut as symbols ("⌃⌥⌘F"). While recording, key presses go to the recorder only.
struct ShortcutRecorder: View {
    let shortcut: Shortcut
    let onRecord: (Shortcut) -> Void

    @State private var isRecording = false
    @State private var neededModifier = false
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: { isRecording ? stop() : start() }) {
                Text(isRecording ? "Type a shortcut…" : shortcut.displayString)
                    .frame(minWidth: 110)
            }
            .accessibilityLabel("Bypass shortcut")
            .accessibilityValue(isRecording ? "Recording" : shortcut.displayString)
            .accessibilityHint(isRecording ? "Press the new shortcut, or Escape to cancel"
                                           : "Click, then press a new shortcut")
            if isRecording {
                Text(neededModifier ? "Use at least one of ⌃, ⌥ or ⌘. Esc cancels."
                                    : "Press the new shortcut. Esc cancels.")
                    .font(SettingsStyle.note)
                    .foregroundStyle(neededModifier ? AnyShapeStyle(PanelStyle.attention) : AnyShapeStyle(.secondary))
            }
        }
        .onDisappear { stop() }
        // Leaving the window or the app ends recording, so keys are never swallowed elsewhere.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stop()
        }
    }

    private func start() {
        guard monitor == nil else { return }
        neededModifier = false
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event) }
            return nil                               // the recorder swallows every key while open
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        neededModifier = false
    }

    private func handle(_ event: NSEvent) {
        switch Shortcut.recorded(keyCode: event.keyCode, flags: event.modifierFlags) {
        case .record(let new):
            stop()
            onRecord(new)
        case .needsModifier:
            neededModifier = true
        case .cancel:
            stop()
        }
    }
}
