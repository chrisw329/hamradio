// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Carbon.HIToolbox
import Foundation

/// Why a shortcut cannot be the bypass shortcut. `message` is what the recorder says.
enum ShortcutProblem: Equatable {
    case tooFewModifiers
    case usedByMacOS

    var message: String {
        switch self {
        case .tooFewModifiers: "Use at least two of ⌃, ⌥ and ⌘: shorter shortcuts belong to other apps or to typing."
        case .usedByMacOS: "macOS already uses this shortcut (System Settings → Keyboard → Keyboard Shortcuts)."
        }
    }

    /// Shown in Settings under a stored shortcut that macOS also uses.
    static let launchWarning = "macOS also uses this shortcut, so it may not reach Radio Monitor. Choose another."
}

/// The shortcuts macOS itself has switched on (Spotlight, Mission Control, screenshots...).
protocol SystemShortcutsProviding {
    func enabledSystemShortcuts() -> Set<Shortcut>
}

/// Knows of none: tests that do not care, and anywhere the check is not wanted.
struct NoSystemShortcuts: SystemShortcutsProviding {
    func enabledSystemShortcuts() -> Set<Shortcut> { [] }
}

/// Reads the system's symbolic hot keys (HIToolbox `CopySymbolicHotKeys`). If that fails it
/// reports none: a failed check never blocks the owner.
struct SystemShortcuts: SystemShortcutsProviding {
    func enabledSystemShortcuts() -> Set<Shortcut> {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr, let unmanaged else { return [] }
        return Self.shortcuts(from: unmanaged.takeRetainedValue() as? [[String: Any]] ?? [])
    }

    /// Keeps the enabled entries that have a real key, with the ⌃⌥⇧⌘ bits only. The system
    /// reports Carbon-style flags (⌘ = 256, as `Shortcut.modifiers`), plus others such as
    /// 0x20000 on arrow keys; key code 65535 means "no key".
    static func shortcuts(from entries: [[String: Any]]) -> Set<Shortcut> {
        var result: Set<Shortcut> = []
        for entry in entries {
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = (entry[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value,
                  code != 0xFFFF,
                  let modifiers = (entry[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value
            else { continue }
            result.insert(Shortcut(keyCode: code, modifiers: modifiers & Shortcut.modifierMask))
        }
        return result
    }
}
