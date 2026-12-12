import Carbon.HIToolbox
import Foundation
import Testing
import RadioEngine
@testable import RadioMonitor

@MainActor
struct SettingsStoreTests {
    @Test func emptyDefaultsGiveDefaults() {
        withDefaults { defaults, _ in
            let s = SettingsStore(defaults: defaults).load()
            #expect(s == AppSettings())
            #expect(s.profiles == Profile.builtIn)
            #expect(s.selectedProfileName == "Voice")
            #expect(s.volumeDb == 0)
            #expect(s.output == .systemDefault)
            #expect(s.nrModel == .standard)
            #expect(s.openAtLogin == false)
            #expect(s.startOnLaunch == false)
            #expect(s.bypassShortcut == Shortcut(
                keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey | optionKey | cmdKey)))
        }
    }

    @Test func corruptDefaultsFallBack() {
        withDefaults { defaults, _ in
            defaults.set(Data("not json {".utf8), forKey: "settings.v1")
            #expect(SettingsStore(defaults: defaults).load() == AppSettings())
            defaults.set("a string, not data", forKey: "settings.v1")
            #expect(SettingsStore(defaults: defaults).load() == AppSettings())

            let engine = FakeEngine()
            let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults))
            #expect(model.isOn == false)
            #expect(model.currentProfile == Profile.builtIn[0])
            #expect(engine.calls.isEmpty)
        }
    }

    @Test func missingKeysKeepOthers() throws {
        try withDefaults { defaults, _ in
            var custom = Profile.builtIn[0]
            custom.name = "Net"
            custom.bandpassHighHz = 2400
            var stored = AppSettings()
            stored.profiles.append(custom)
            stored.selectedProfileName = "Net"
            stored.volumeDb = -10
            stored.nrModel = .premium
            stored.startOnLaunch = true

            let full = try JSONEncoder().encode(stored)
            var object = try #require(try JSONSerialization.jsonObject(with: full) as? [String: Any])
            #expect(object["nrModel"] != nil && object["volumeDb"] != nil)
            object["nrModel"] = nil
            object["volumeDb"] = nil
            defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: "settings.v1")

            let s = SettingsStore(defaults: defaults).load()
            #expect(s.profiles == Profile.builtIn + [custom])
            #expect(s.selectedProfileName == "Net")
            #expect(s.startOnLaunch == true)
            #expect(s.nrModel == .standard)
            #expect(s.volumeDb == 0)
        }
    }

    @Test func roundTripsEveryField() {
        withDefaults { defaults, _ in
            var s = AppSettings()
            s.volumeDb = -20
            s.input = nil
            s.output = .device(DeviceRef(uid: "uid-1", name: "Speakers", manufacturer: "Maker"))
            s.nrModel = .premium
            s.openAtLogin = true
            s.bypassShortcut = .init(keyCode: 1, modifiers: 2)
            let store = SettingsStore(defaults: defaults)
            store.save(s)
            #expect(store.load() == s)          // an explicit "no input" stays nil
        }
    }

    @Test func damagedProfilesAreRepaired() {
        withDefaults { defaults, _ in
            let blob = #"{"profiles": [], "selectedProfileName": "Gone"}"#
            defaults.set(Data(blob.utf8), forKey: "settings.v1")
            let s = SettingsStore(defaults: defaults).load()
            #expect(s.profiles == Profile.builtIn)
            #expect(s.selectedProfileName == "Voice")
        }
    }
}
