// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import RadioMonitor

/// Records registrations instead of touching the system: tests never register a real hot key.
@MainActor
final class FakeHotKey: HotKeyRegistering {
    /// Shortcuts `register` refuses, as if another app had them.
    var taken: Set<Shortcut> = []
    /// Every registration fails as if the Carbon event handler could not be installed.
    var setupBroken = false
    private(set) var lastFailure: HotKeyFailure = .inUse
    /// What is registered now; nil before the first success and after `unregister()`.
    private(set) var current: Shortcut?
    private(set) var attempts: [Shortcut] = []
    private(set) var unregisterCalls = 0
    private var handler: (@MainActor () -> Void)?

    func register(_ s: Shortcut, handler: @escaping @MainActor () -> Void) -> Bool {
        attempts.append(s)
        if setupBroken {
            lastFailure = .setupFailed
            return false
        }
        guard !taken.contains(s) else {
            lastFailure = .inUse
            return false
        }
        current = s
        self.handler = handler
        return true
    }

    func unregister() {
        unregisterCalls += 1
        current = nil
        handler = nil
    }

    /// The owner pressed the registered shortcut.
    func press() { handler?() }
}

/// Stands in for macOS's own shortcuts: tests never call the real `CopySymbolicHotKeys`.
struct FakeSystemShortcuts: SystemShortcutsProviding {
    var enabled: Set<Shortcut> = []
    func enabledSystemShortcuts() -> Set<Shortcut> { enabled }
}

@MainActor
struct ShortcutTests {
    private let ctrlOptCmdG = Shortcut(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(controlKey | optionKey | cmdKey))

    private func makeModel(_ defaults: UserDefaults, hotKey: FakeHotKey,
                           system: SystemShortcutsProviding = FakeSystemShortcuts()) -> (AppModel, FakeEngine) {
        let engine = FakeEngine()
        let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults), hotKey: hotKey,
                             systemShortcuts: system)
        model.registerBypassShortcut()
        return (model, engine)
    }

    @Test func defaultShortcutIsCtrlOptCmdF() {
        withDefaults { defaults, _ in
            let expected = Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey | optionKey | cmdKey))
            #expect(AppSettings().bypassShortcut == expected)
            #expect(Shortcut.defaultBypass == expected)
            let hotKey = FakeHotKey()
            let (model, _) = makeModel(defaults, hotKey: hotKey)
            #expect(model.settings.bypassShortcut == expected)
            #expect(hotKey.current == expected)          // registered at launch
            #expect(model.shortcutError == nil)
        }
    }

    @Test func bypassWhileOffIsIgnored() {
        withDefaults { defaults, _ in
            let hotKey = FakeHotKey()
            let (model, engine) = makeModel(defaults, hotKey: hotKey)
            hotKey.press()
            #expect(model.bypass == false)
            #expect(engine.pushed.isEmpty)
        }
    }

    @Test func shortcutTogglesBypass() {
        withDefaults { defaults, _ in
            let hotKey = FakeHotKey()
            let (model, engine) = makeModel(defaults, hotKey: hotKey)
            model.setOn(true)
            hotKey.press()
            #expect(model.bypass)
            #expect(engine.lastParams?.compare == 1)
            hotKey.press()
            #expect(model.bypass == false)
            #expect(engine.lastParams?.compare == 0)
            model.toggleBypassFromShortcut()
            #expect(model.bypass)
        }
    }

    @Test func bypassClearsOnStop() {
        withDefaults { defaults, _ in
            let hotKey = FakeHotKey()
            let (model, engine) = makeModel(defaults, hotKey: hotKey)
            model.setOn(true)
            hotKey.press()
            #expect(model.bypass)
            model.setOn(false)
            #expect(model.bypass == false)
            #expect(engine.lastParams?.compare == 0)
            hotKey.press()                               // off: ignored
            #expect(model.bypass == false)
            model.setOn(true)
            #expect(engine.lastParams?.compare == 0)     // starts filtered again
        }
    }

    @Test func failedRegistrationKeepsOld() {
        withDefaults { defaults, _ in
            let hotKey = FakeHotKey()
            hotKey.taken = [ctrlOptCmdG]
            let (model, _) = makeModel(defaults, hotKey: hotKey)
            model.setBypassShortcut(ctrlOptCmdG)
            #expect(hotKey.attempts == [.defaultBypass, ctrlOptCmdG])
            #expect(hotKey.current == .defaultBypass)    // the old one is still registered
            #expect(hotKey.unregisterCalls == 0)
            #expect(model.settings.bypassShortcut == .defaultBypass)
            #expect(SettingsStore(defaults: defaults).load().bypassShortcut == .defaultBypass)
            #expect(model.shortcutError == "That shortcut is in use by another app")
            // The old shortcut still works.
            model.setOn(true)
            hotKey.press()
            #expect(model.bypass)

            // A free one replaces it, is saved, and clears the message.
            hotKey.taken = []
            model.setBypassShortcut(ctrlOptCmdG)
            #expect(hotKey.current == ctrlOptCmdG)
            #expect(model.settings.bypassShortcut == ctrlOptCmdG)
            #expect(SettingsStore(defaults: defaults).load().bypassShortcut == ctrlOptCmdG)
            #expect(model.shortcutError == nil)
            hotKey.press()
            #expect(model.bypass == false)
        }
    }

    @Test func launchRegistrationFailureShowsMessage() {
        withDefaults { defaults, _ in
            let hotKey = FakeHotKey()
            hotKey.taken = [.defaultBypass]
            let (model, _) = makeModel(defaults, hotKey: hotKey)
            #expect(hotKey.current == nil)
            #expect(model.settings.bypassShortcut == .defaultBypass)   // kept: it may be free later
            #expect(model.shortcutError == "That shortcut is in use by another app")
        }
    }

    @Test func displayStringUsesSymbols() {
        #expect(Shortcut.defaultBypass.displayString == "⌃⌥⌘F")
        let all = Shortcut(keyCode: UInt32(kVK_ANSI_1),
                           modifiers: UInt32(cmdKey | shiftKey | optionKey | controlKey))
        #expect(all.displayString == "⌃⌥⇧⌘1")          // macOS order, whatever the mask order
        #expect(Shortcut(keyCode: UInt32(kVK_F5), modifiers: UInt32(cmdKey)).displayString == "⌘F5")
        #expect(Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)).displayString == "⌥Space")
        #expect(Shortcut(keyCode: UInt32(kVK_LeftArrow), modifiers: UInt32(controlKey)).displayString == "⌃←")
    }

    @Test func recorderNeedsTwoModifiersAndEscCancels() {
        let f = UInt16(kVK_ANSI_F)
        let tooFew = Shortcut.Recording.refused(.tooFewModifiers)
        #expect(Shortcut.recorded(keyCode: f, flags: [.control, .option, .command]) == .record(.defaultBypass))
        #expect(Shortcut.recorded(keyCode: f, flags: [.shift, .control, .option])
                == .record(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(shiftKey | controlKey | optionKey))))
        #expect(Shortcut.recorded(keyCode: f, flags: []) == tooFew)
        #expect(Shortcut.recorded(keyCode: f, flags: [.shift]) == tooFew)
        #expect(Shortcut.recorded(keyCode: f, flags: [.shift, .control]) == tooFew)
        #expect(Shortcut.recorded(keyCode: UInt16(kVK_Escape), flags: []) == .cancel)
        #expect(Shortcut.recorded(keyCode: UInt16(kVK_Escape), flags: [.command]) == .cancel)
        // Caps Lock, Fn and the like are not part of a shortcut, and do not count.
        #expect(Shortcut.recorded(keyCode: f, flags: [.option, .capsLock, .function]) == tooFew)
        #expect(Shortcut.recorded(keyCode: f, flags: [.option, .command, .capsLock, .function])
                == .record(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(optionKey | cmdKey))))
        #expect(Shortcut.Recording.refused(.tooFewModifiers).message
                == "Use at least two of ⌃, ⌥ and ⌘: shorter shortcuts belong to other apps or to typing.")
        #expect(Shortcut.Recording.refused(.usedByMacOS).message
                == "macOS already uses this shortcut (System Settings → Keyboard → Keyboard Shortcuts).")
    }

    /// The model keeps the rule too, not only the recorder: a shortcut with fewer than two modifiers is never
    /// registered or saved, whoever asks.
    @Test func commandOnlyRefusedByModel() {
        withDefaults { defaults, _ in
            let hotKey = FakeHotKey()
            let (model, _) = makeModel(defaults, hotKey: hotKey)
            let cmdW = Shortcut(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(cmdKey))
            let shiftCmdQ = Shortcut(keyCode: UInt32(kVK_ANSI_Q), modifiers: UInt32(shiftKey | cmdKey))
            let plainF = Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: 0)
            for refused in [cmdW, shiftCmdQ, plainF] {
                model.setBypassShortcut(refused)
                #expect(hotKey.attempts.contains(refused) == false)
                #expect(hotKey.current == .defaultBypass)
                #expect(model.settings.bypassShortcut == .defaultBypass)
            }
            #expect(SettingsStore(defaults: defaults).load().bypassShortcut == .defaultBypass)
        }
    }

    /// A stored shortcut with fewer than two of ⌃ ⌥ ⌘ (hand-edited, or from a build without the
    /// rule) is replaced by ⌃⌥⌘F at launch, and that is saved.
    @Test func launchReplacesOneModifierShortcut() {
        withDefaults { defaults, _ in
            var s = AppSettings()
            s.bypassShortcut = Shortcut(keyCode: UInt32(kVK_ANSI_E), modifiers: UInt32(optionKey))
            SettingsStore(defaults: defaults).save(s)
            let hotKey = FakeHotKey()
            let (model, _) = makeModel(defaults, hotKey: hotKey)
            #expect(model.settings.bypassShortcut == .defaultBypass)
            #expect(hotKey.attempts == [.defaultBypass])
            #expect(hotKey.current == .defaultBypass)
            #expect(SettingsStore(defaults: defaults).load().bypassShortcut == .defaultBypass)
        }
    }

    /// One rule for the recorder and the model: at least two of ⌃ ⌥ ⌘; ⇧ never counts.
    @Test func twoModifierRule() {
        let c = controlKey, o = optionKey, m = cmdKey, sh = shiftKey
        let allowed: [Int] = [c | o, c | m, o | m, c | o | m, sh | c | o, sh | c | o | m]
        let refused: [Int] = [m, sh | m, o, sh | o, c, sh | c, sh, 0]
        for mods in allowed {
            #expect(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(mods)).isAllowed, "\(mods)")
        }
        for mods in refused {
            #expect(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(mods)).isAllowed == false, "\(mods)")
        }
        #expect(Shortcut.defaultBypass.isAllowed)
    }

    @Test func systemShortcutRefusedByModel() {
        withDefaults { defaults, _ in
            let hotKey = FakeHotKey()
            let clash = Shortcut(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(controlKey | optionKey | cmdKey))
            let (model, _) = makeModel(defaults, hotKey: hotKey, system: FakeSystemShortcuts(enabled: [clash]))
            #expect(model.shortcutProblem(clash) == .usedByMacOS)
            #expect(model.shortcutProblem(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(cmdKey)))
                    == .tooFewModifiers)
            #expect(model.shortcutProblem(.defaultBypass) == nil)
            model.setBypassShortcut(clash)
            #expect(hotKey.attempts.contains(clash) == false)
            #expect(model.settings.bypassShortcut == .defaultBypass)
            #expect(SettingsStore(defaults: defaults).load().bypassShortcut == .defaultBypass)
        }
    }

    /// Only enabled entries count, so a turned-off system shortcut is free to use.
    @Test func disabledSystemShortcutAllowed() {
        withDefaults { defaults, _ in
            let free = Shortcut(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(controlKey | optionKey | cmdKey))
            let entries: [[String: Any]] = [
                [kHISymbolicHotKeyCode as String: Int(free.keyCode),
                 kHISymbolicHotKeyModifiers as String: Int(free.modifiers),
                 kHISymbolicHotKeyEnabled as String: false],
            ]
            let system = FakeSystemShortcuts(enabled: SystemShortcuts.shortcuts(from: entries))
            let (model, _) = makeModel(defaults, hotKey: FakeHotKey(), system: system)
            #expect(model.shortcutProblem(free) == nil)
            model.setBypassShortcut(free)
            #expect(model.settings.bypassShortcut == free)
        }
    }

    /// The pure mapping behind `SystemShortcuts`: enabled entries only, ⌃⌥⇧⌘ bits only, no
    /// "no key" entries, and malformed ones skipped.
    @Test func systemShortcutMapping() {
        func entry(_ code: Int, _ mods: Int, enabled: Bool) -> [String: Any] {
            [kHISymbolicHotKeyCode as String: code, kHISymbolicHotKeyModifiers as String: mods,
             kHISymbolicHotKeyEnabled as String: enabled]
        }
        let result = SystemShortcuts.shortcuts(from: [
            entry(kVK_Space, cmdKey, enabled: true),                              // Spotlight
            entry(kVK_ANSI_F, controlKey | optionKey, enabled: false),          // off
            entry(kVK_LeftArrow, controlKey | 0x20000, enabled: true),           // non-modifier bit
            entry(0xFFFF, 0, enabled: true),                                     // no key
            [kHISymbolicHotKeyEnabled as String: true],                          // malformed
        ])
        #expect(result == [Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey)),
                           Shortcut(keyCode: UInt32(kVK_LeftArrow), modifiers: UInt32(controlKey))])
    }

    /// A failed `CopySymbolicHotKeys` is a provider that reports nothing: nothing is refused.
    @Test func systemShortcutFailureFailsOpen() {
        withDefaults { defaults, _ in
            let (model, _) = makeModel(defaults, hotKey: FakeHotKey(), system: NoSystemShortcuts())
            #expect(model.shortcutProblem(ctrlOptCmdG) == nil)
            #expect(model.shortcutClashesWithMacOS == false)
        }
    }

    /// A stored shortcut macOS also uses is kept and registered, with a warning; choosing
    /// another clears it.
    @Test func launchKeepsSystemClashButWarns() {
        withDefaults { defaults, _ in
            var s = AppSettings()
            s.bypassShortcut = ctrlOptCmdG
            SettingsStore(defaults: defaults).save(s)
            let hotKey = FakeHotKey()
            let (model, _) = makeModel(defaults, hotKey: hotKey,
                                       system: FakeSystemShortcuts(enabled: [ctrlOptCmdG]))
            #expect(model.settings.bypassShortcut == ctrlOptCmdG)
            #expect(hotKey.current == ctrlOptCmdG)
            #expect(model.shortcutClashesWithMacOS)
            model.setBypassShortcut(.defaultBypass)
            #expect(model.shortcutClashesWithMacOS == false)
        }
    }

    /// Pressing the registered shortcut while the recorder listens ends recording with no
    /// change; it does not toggle bypass.
    @Test func shortcutIgnoredWhileRecording() {
        withDefaults { defaults, _ in
            let hotKey = FakeHotKey()
            let (model, engine) = makeModel(defaults, hotKey: hotKey)
            model.setOn(true)
            let pushes = engine.pushed.count
            model.setRecordingShortcut(true)
            #expect(model.isRecordingShortcut)
            hotKey.press()
            #expect(model.bypass == false)
            #expect(engine.pushed.count == pushes)
            #expect(model.isRecordingShortcut == false)            // recording ended
            #expect(model.settings.bypassShortcut == .defaultBypass)
            #expect(hotKey.current == .defaultBypass)              // still registered
            hotKey.press()                                         // not recording: toggles again
            #expect(model.bypass)
        }
    }

    @Test func setupFailureSaysSo() {
        withDefaults { defaults, _ in
            let hotKey = FakeHotKey()
            hotKey.setupBroken = true
            let (model, _) = makeModel(defaults, hotKey: hotKey)
            #expect(model.shortcutError == "Couldn't set up the shortcut")
            model.setBypassShortcut(ctrlOptCmdG)
            #expect(model.settings.bypassShortcut == .defaultBypass)
            #expect(model.shortcutError == "Couldn't set up the shortcut")
        }
    }
}
