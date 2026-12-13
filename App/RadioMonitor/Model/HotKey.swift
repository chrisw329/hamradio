// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Carbon.HIToolbox

/// The global bypass shortcut's registration. The real implementation uses Carbon hot keys,
/// which work when the app is not in front and need no Accessibility permission; tests pass a
/// fake, so they never register a real hot key.
@MainActor
protocol HotKeyRegistering: AnyObject {
    /// Registers `s` system-wide; `handler` runs on the main actor each time it is pressed.
    /// The new shortcut is registered first and only then is the previous one released: on
    /// failure (another app has it) this returns false and the previous one stays registered.
    func register(_ s: Shortcut, handler: @escaping @MainActor () -> Void) -> Bool
    /// Releases the current registration, if any.
    func unregister()
    /// Why the last `register` returned false.
    var lastFailure: HotKeyFailure { get }
}

/// Why a shortcut could not be registered.
enum HotKeyFailure: Equatable {
    /// Another app has it.
    case inUse
    /// The Carbon event handler could not be installed: no shortcut can work.
    case setupFailed

    /// What Settings says under the recorder.
    var message: String {
        switch self {
        case .inUse: "That shortcut is in use by another app"
        case .setupFailed: "Couldn't set up the shortcut"
        }
    }
}

/// The hot key signature, "RMbp" (Radio Monitor bypass).
private let hotKeySignature: OSType = 0x524D_6270

/// `RegisterEventHotKey` on the application event target, with `kEventHotKeyExclusive` so a
/// shortcut another app holds exclusively is refused rather than shared. One Carbon event
/// handler per registrar, installed on first use and removed on deinit; it hops to the main
/// actor to run the handler.
@MainActor
final class CarbonHotKeyRegistrar: HotKeyRegistering {
    /// Handlers by hot key ID, for every registrar (the event handler that sees a press first
    /// consumes it, so the table must cover them all).
    private static var handlers: [UInt32: @MainActor () -> Void] = [:]
    private static var lastID: UInt32 = 0

    private var eventHandler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var hotKeyID: UInt32 = 0
    private var shortcut: Shortcut?
    private(set) var lastFailure: HotKeyFailure = .inUse

    init() {}

    func register(_ s: Shortcut, handler: @escaping @MainActor () -> Void) -> Bool {
        if hotKey != nil, shortcut == s {           // already ours: Carbon would refuse a second one
            Self.handlers[hotKeyID] = handler
            return true
        }
        guard installEventHandlerIfNeeded() else {
            lastFailure = .setupFailed
            return false
        }
        Self.lastID &+= 1
        let id = Self.lastID
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(s.keyCode, s.modifiers, EventHotKeyID(signature: hotKeySignature, id: id),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else {
            lastFailure = .inUse
            return false
        }
        Self.handlers[id] = handler
        release()                                    // only now let the old one go
        hotKey = ref
        hotKeyID = id
        shortcut = s
        return true
    }

    func unregister() { release() }

    isolated deinit {
        release()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    private func release() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        Self.handlers[hotKeyID] = nil
        hotKey = nil
        shortcut = nil
    }

    private func installEventHandlerIfNeeded() -> Bool {
        if eventHandler != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var ref: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                         EventParamType(typeEventHotKeyID), nil,
                                         MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard read == noErr, id.signature == hotKeySignature else { return OSStatus(eventNotHandledErr) }
            let pressed = id.id
            Task { @MainActor in CarbonHotKeyRegistrar.handlers[pressed]?() }
            return noErr
        }, 1, &spec, nil, &ref)
        guard status == noErr, let ref else { return false }
        eventHandler = ref
        return true
    }
}

extension Shortcut {
    /// Symbols in the macOS menu order (⌃⌥⇧⌘), then the key: "⌃⌥⌘F".
    var displayString: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    /// The key's name as printed on a US keyboard (key codes are positions, not characters).
    static func keyName(_ keyCode: UInt32) -> String {
        keyNames[Int(keyCode)] ?? "Key \(keyCode)"
    }

    private static let keyNames: [Int: String] = {
        var names: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
            kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
            kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
            kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
            kVK_ANSI_Z: "Z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
            kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",",
            kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`",
            kVK_ANSI_KeypadDecimal: "Keypad .", kVK_ANSI_KeypadMultiply: "Keypad *",
            kVK_ANSI_KeypadPlus: "Keypad +", kVK_ANSI_KeypadClear: "Keypad Clear",
            kVK_ANSI_KeypadDivide: "Keypad /", kVK_ANSI_KeypadEnter: "Keypad Enter",
            kVK_ANSI_KeypadMinus: "Keypad -", kVK_ANSI_KeypadEquals: "Keypad =",
            kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_Escape: "⎋", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        ]
        let keypadDigits = [kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3,
                            kVK_ANSI_Keypad4, kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7,
                            kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]
        for (n, code) in keypadDigits.enumerated() { names[code] = "Keypad \(n)" }
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19,
                            kVK_F20]
        for (n, code) in functionKeys.enumerated() { names[code] = "F\(n + 1)" }
        return names
    }()
}
