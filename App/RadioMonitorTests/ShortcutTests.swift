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
    /// What is registered now; nil before the first success and after `unregister()`.
    private(set) var current: Shortcut?
    private(set) var attempts: [Shortcut] = []
    private(set) var unregisterCalls = 0
    private var handler: (@MainActor () -> Void)?

    func register(_ s: Shortcut, handler: @escaping @MainActor () -> Void) -> Bool {
        attempts.append(s)
        guard !taken.contains(s) else { return false }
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

@MainActor
struct ShortcutTests {
    private let ctrlOptCmdG = Shortcut(keyCode: UInt32(kVK_ANSI_G), modifiers: UInt32(controlKey | optionKey | cmdKey))

    private func makeModel(_ defaults: UserDefaults, hotKey: FakeHotKey) -> (AppModel, FakeEngine) {
        let engine = FakeEngine()
        let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults), hotKey: hotKey)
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

    @Test func recorderNeedsAModifierAndEscCancels() {
        let f = UInt16(kVK_ANSI_F)
        #expect(Shortcut.recorded(keyCode: f, flags: [.control, .option, .command]) == .record(.defaultBypass))
        #expect(Shortcut.recorded(keyCode: f, flags: [.shift, .command])
                == .record(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(shiftKey | cmdKey))))
        #expect(Shortcut.recorded(keyCode: f, flags: []) == .needsModifier)
        #expect(Shortcut.recorded(keyCode: f, flags: [.shift]) == .needsModifier)
        #expect(Shortcut.recorded(keyCode: UInt16(kVK_Escape), flags: []) == .cancel)
        #expect(Shortcut.recorded(keyCode: UInt16(kVK_Escape), flags: [.command]) == .cancel)
        // Caps Lock, Fn and the like are not part of a shortcut.
        #expect(Shortcut.recorded(keyCode: f, flags: [.command, .capsLock, .function])
                == .record(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(cmdKey))))
    }
}
