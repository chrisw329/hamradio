// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import SwiftUI

extension Shortcut {
    /// What a key press does to a recorder that is listening.
    enum Recording: Equatable {
        /// A usable shortcut (the recorder still asks the model about macOS's own).
        case record(Shortcut)
        /// Refused: recording goes on and says why.
        case refused(ShortcutProblem)
        /// Esc: recording ends with no change.
        case cancel

        /// What the recorder says after a refused press; nil for the others.
        var message: String? {
            if case .refused(let problem) = self { return problem.message }
            return nil
        }
    }

    /// The recorder's rule: Esc cancels; anything else must pass `isAllowed` (two of ⌃ ⌥ ⌘,
    /// ⇧ optional). Caps Lock, Fn and other flags are not part of a shortcut.
    static func recorded(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Recording {
        if Int(keyCode) == kVK_Escape { return .cancel }
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        let shortcut = Shortcut(keyCode: UInt32(keyCode), modifiers: modifiers)
        guard shortcut.isAllowed else { return .refused(.tooFewModifiers) }
        return .record(shortcut)
    }
}

/// Click, then press a key combination with at least two of ⌃, ⌥ and ⌘ (⇧ may be added); Esc cancels.
/// Shows the shortcut as symbols ("⌃⌥⌘F"). While recording, key presses go to the recorder
/// only. `isRecording` is the model's flag, so a press of the registered shortcut (which the
/// recorder never sees) can end recording from the model's side.
struct ShortcutRecorder: View {
    let shortcut: Shortcut
    @Binding var isRecording: Bool
    /// Why the model would refuse a shortcut (macOS uses it), nil if not.
    let problem: (Shortcut) -> ShortcutProblem?
    let onRecord: (Shortcut) -> Void

    /// The last refused press, for the hint.
    @State private var refusal: Shortcut.Recording?
    @State private var monitor: Any?
    /// The window that was key when recording began (the recorder's own).
    @State private var window: NSWindow?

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
                Text(refusal?.message ?? "Press the new shortcut. Esc cancels.")
                    .font(SettingsStyle.note)
                    .foregroundStyle(refusal == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(PanelStyle.attention))
            }
        }
        .onChange(of: isRecording) { _, now in
            if !now { stop() }                       // ended by the model
        }
        .onDisappear { stop() }
        // Leaving the window or the app ends recording, so keys are never swallowed elsewhere.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if let window, note.object as? NSWindow === window { stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stop()
        }
    }

    private func start() {
        guard monitor == nil else { return }
        refusal = nil
        window = NSApp.keyWindow
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event) }
            return nil                               // the recorder swallows every key while open
        }
    }

    /// Ends recording, whoever ended it. Safe to call more than once.
    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window = nil
        refusal = nil
        if isRecording { isRecording = false }
    }

    private func handle(_ event: NSEvent) {
        switch Shortcut.recorded(keyCode: event.keyCode, flags: event.modifierFlags) {
        case .record(let new):
            if let problem = problem(new) {
                refusal = .refused(problem)
                return
            }
            stop()
            onRecord(new)
        case .cancel:
            stop()
        case let refused:
            refusal = refused
        }
    }
}
