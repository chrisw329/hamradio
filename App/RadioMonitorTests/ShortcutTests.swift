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
        #expect(Shortcut.recorded(keyCode: f, flags: [.shift, .control])
                == .record(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(shiftKey | controlKey))))
        #expect(Shortcut.recorded(keyCode: f, flags: []) == .needsModifier)
        #expect(Shortcut.recorded(keyCode: f, flags: [.shift]) == .needsModifier)
        #expect(Shortcut.recorded(keyCode: UInt16(kVK_Escape), flags: []) == .cancel)
        #expect(Shortcut.recorded(keyCode: UInt16(kVK_Escape), flags: [.command]) == .cancel)
        // Caps Lock, Fn and the like are not part of a shortcut.
        #expect(Shortcut.recorded(keyCode: f, flags: [.option, .capsLock, .function])
                == .record(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(optionKey))))
    }

    /// ⌘ alone (or ⇧⌘) would take an app shortcut like ⌘W from every app: ⌃ or ⌥ is required.
    @Test func commandOnlyIsRefused() {
        let w = UInt16(kVK_ANSI_W), q = UInt16(kVK_ANSI_Q), f = UInt16(kVK_ANSI_F)
        #expect(Shortcut.recorded(keyCode: w, flags: [.command]) == .commandOnly)
        #expect(Shortcut.recorded(keyCode: q, flags: [.shift, .command]) == .commandOnly)
        #expect(Shortcut.recorded(keyCode: w, flags: [.control, .command])
                == .record(Shortcut(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(controlKey | cmdKey))))
        #expect(Shortcut.recorded(keyCode: f, flags: [.option, .command])
                == .record(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(optionKey | cmdKey))))
        #expect(Shortcut.recorded(keyCode: f, flags: [.control, .option])
                == .record(Shortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey | optionKey))))
        #expect(Shortcut.Recording.commandOnly.message
                == "Add ⌃ or ⌥: shortcuts like ⌘W belong to other apps.")
    }

    /// The model keeps the rule too, not only the recorder: a shortcut without ⌃ or ⌥ is never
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

    /// A stored shortcut without ⌃ or ⌥ (hand-edited, or from a build without the rule) is
    /// replaced by ⌃⌥⌘F at launch, and that is saved.
    @Test func disallowedStoredShortcutFallsBackAtLaunch() {
        withDefaults { defaults, _ in
            var s = AppSettings()
            s.bypassShortcut = Shortcut(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(cmdKey))
            SettingsStore(defaults: defaults).save(s)
            let hotKey = FakeHotKey()
            let (model, _) = makeModel(defaults, hotKey: hotKey)
            #expect(model.settings.bypassShortcut == .defaultBypass)
            #expect(hotKey.attempts == [.defaultBypass])
            #expect(hotKey.current == .defaultBypass)
            #expect(SettingsStore(defaults: defaults).load().bypassShortcut == .defaultBypass)
        }
    }

    /// One rule for the recorder and the model: ⌃ or ⌥ is required, ⇧ and ⌘ may be added.
    @Test func isAllowedNeedsControlOrOption() {
        let f = UInt32(kVK_ANSI_F)
        #expect(Shortcut.defaultBypass.isAllowed)
        #expect(Shortcut(keyCode: f, modifiers: UInt32(controlKey)).isAllowed)
        #expect(Shortcut(keyCode: f, modifiers: UInt32(optionKey | shiftKey)).isAllowed)
        #expect(Shortcut(keyCode: f, modifiers: UInt32(cmdKey)).isAllowed == false)
        #expect(Shortcut(keyCode: f, modifiers: UInt32(shiftKey | cmdKey)).isAllowed == false)
        #expect(Shortcut(keyCode: f, modifiers: UInt32(shiftKey)).isAllowed == false)
        #expect(Shortcut(keyCode: f, modifiers: 0).isAllowed == false)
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
