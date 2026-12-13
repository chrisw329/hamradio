// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
import RadioEngine
@testable import RadioMonitor

@MainActor
final class FakeLoginItem: LoginItemControlling {
    var status: LoginItemStatus
    var failure: Error?
    /// What the status becomes after a successful `setEnabled(true)`.
    var statusAfterEnable: LoginItemStatus = .enabled
    private(set) var setCalls: [Bool] = []
    private(set) var settingsOpened = 0
    var isEnabled: Bool { status == .enabled }
    init(isEnabled: Bool = false, failure: Error? = nil) {
        self.status = isEnabled ? .enabled : .notRegistered
        self.failure = failure
    }
    func setEnabled(_ on: Bool) throws {
        setCalls.append(on)
        if let failure { throw failure }
        status = on ? statusAfterEnable : .notRegistered
    }
    func openSystemSettings() { settingsOpened += 1 }
}

private struct LoginFailure: LocalizedError {
    var errorDescription: String? { "Operation not permitted" }
}

@MainActor
struct SettingsLogicTests {
    private func makeModel(_ defaults: UserDefaults, loginItem: LoginItemControlling? = nil,
                           devices: DeviceListing = NoDevices()) -> AppModel {
        AppModel(engine: FakeEngine(), store: SettingsStore(defaults: defaults), deviceList: devices,
                 loginItem: loginItem)
    }

    @Test func newProfileNameMustBeUnique() {
        withDefaults { defaults, _ in
            let model = makeModel(defaults)
            #expect(model.isNameAvailable("") == false)
            #expect(model.isNameAvailable("   ") == false)
            #expect(model.isNameAvailable("Voice") == false)
            #expect(model.isNameAvailable("Contest") == true)
            #expect(model.saveCurrentAsNew(name: "Contest"))
            #expect(model.isNameAvailable(" Contest ") == false)
            #expect(model.saveCurrentAsNew(name: "Contest") == false)
            #expect(model.saveCurrentAsNew(name: "") == false)
            #expect(model.settings.profiles.count == 5)
        }
    }

    @Test func cannotDeleteBuiltIn() {
        withDefaults { defaults, _ in
            let model = makeModel(defaults)
            for name in ["Voice", "CW", "AM", "Raw"] {
                #expect(profileActions(for: name).canDelete == false)
                #expect(profileActions(for: name).canRename == false)
                #expect(profileActions(for: name).canReset)
                #expect(model.deleteProfile(named: name) == false)
            }
            #expect(model.settings.profiles.count == 4)
            model.saveCurrentAsNew(name: "Mine")
            #expect(profileActions(for: "Mine") == ProfileActions(canRename: true, canDelete: true, canReset: false))
            #expect(model.deleteProfile(named: "Mine"))
            #expect(model.settings.profiles.count == 4)
        }
    }

    @Test func loginItemFailureRevertsToggle() {
        withDefaults { defaults, _ in
            let login = FakeLoginItem(failure: LoginFailure())
            let model = makeModel(defaults, loginItem: login)
            model.setOpenAtLogin(true)
            #expect(login.setCalls == [true])
            #expect(model.settings.openAtLogin == false)
            #expect(model.loginItemError == "Operation not permitted")
            #expect(SettingsStore(defaults: defaults).load().openAtLogin == false)

            login.failure = nil
            model.setOpenAtLogin(true)
            #expect(model.settings.openAtLogin)
            #expect(model.loginItemError == nil)
            #expect(login.isEnabled)

            model.setOpenAtLogin(false)
            #expect(model.settings.openAtLogin == false)
            #expect(login.isEnabled == false)
        }
    }

    @Test func launchTrustsSystemLoginItemStatus() {
        withDefaults { defaults, _ in
            var s = SettingsStore(defaults: defaults).load()
            s.openAtLogin = true
            SettingsStore(defaults: defaults).save(s)
            // Saved on, system off (the owner removed it in System Settings): off, and saved.
            let off = makeModel(defaults, loginItem: FakeLoginItem(isEnabled: false))
            #expect(off.settings.openAtLogin == false)
            #expect(SettingsStore(defaults: defaults).load().openAtLogin == false)
            // Saved off, system on: on.
            let on = makeModel(defaults, loginItem: FakeLoginItem(isEnabled: true))
            #expect(on.settings.openAtLogin)
            #expect(SettingsStore(defaults: defaults).load().openAtLogin)
        }
    }

    @Test func requiresApprovalShowsPrompt() {
        withDefaults { defaults, _ in
            let login = FakeLoginItem()
            login.statusAfterEnable = .requiresApproval
            let model = makeModel(defaults, loginItem: login)
            model.setOpenAtLogin(true)
            #expect(model.settings.openAtLogin == false)
            #expect(SettingsStore(defaults: defaults).load().openAtLogin == false)
            #expect(model.loginItemError == "Approve Radio Monitor in System Settings → General → Login Items")
            #expect(model.loginItemNeedsApproval)
            model.openLoginItemsSettings()
            #expect(login.settingsOpened == 1)
            // Approved later: the next try succeeds and the prompt goes away.
            login.statusAfterEnable = .enabled
            model.setOpenAtLogin(true)
            #expect(model.settings.openAtLogin)
            #expect(model.loginItemError == nil)
            #expect(model.loginItemNeedsApproval == false)
        }
    }

    /// The stored choice is the status read back after `setEnabled`, not the one asked for.
    @Test func openAtLoginStoresStatusReadBack() {
        withDefaults { defaults, _ in
            let login = FakeLoginItem()
            login.statusAfterEnable = .notRegistered       // register "succeeded" but did not take
            let model = makeModel(defaults, loginItem: login)
            model.setOpenAtLogin(true)
            #expect(login.setCalls == [true])
            #expect(model.settings.openAtLogin == false)
            #expect(SettingsStore(defaults: defaults).load().openAtLogin == false)
            #expect(model.loginItemNeedsApproval == false)

            login.statusAfterEnable = .notFound
            model.setOpenAtLogin(true)
            #expect(model.settings.openAtLogin == false)

            login.statusAfterEnable = .enabled
            model.setOpenAtLogin(true)
            #expect(model.settings.openAtLogin)
            #expect(SettingsStore(defaults: defaults).load().openAtLogin)
        }
    }

    @Test func launchWithRequiresApprovalIsOffWithMessage() {
        withDefaults { defaults, _ in
            var s = SettingsStore(defaults: defaults).load()
            s.openAtLogin = true
            SettingsStore(defaults: defaults).save(s)
            let login = FakeLoginItem()
            login.status = .requiresApproval
            let model = makeModel(defaults, loginItem: login)
            #expect(model.settings.openAtLogin == false)
            #expect(model.loginItemNeedsApproval)
            #expect(model.loginItemError == loginItemApprovalMessage)
        }
    }

    @Test func profileNamesAreStoredTrimmed() {
        withDefaults { defaults, _ in
            let model = makeModel(defaults)
            #expect(model.saveCurrentAsNew(name: "  Contest \n"))
            #expect(model.settings.profiles.last?.name == "Contest")
            #expect(model.settings.selectedProfileName == "Contest")
            #expect(model.renameProfile("Contest", to: "  Net  "))
            #expect(model.settings.profiles.last?.name == "Net")
            #expect(model.settings.selectedProfileName == "Net")
        }
    }

    @Test func deletingSelectedCustomProfileSelectsVoice() {
        withDefaults { defaults, _ in
            let model = makeModel(defaults)
            model.selectProfile(named: "CW")
            model.saveCurrentAsNew(name: "Mine")
            #expect(model.settings.selectedProfileName == "Mine")
            #expect(model.deleteProfile(named: "Mine"))
            #expect(model.settings.selectedProfileName == "Voice")
        }
    }

    @Test func modelPickerLabelsPremiumExperimental() {
        let standard = nrModelOption(.standard)
        let premium = nrModelOption(.premium)
        #expect(standard.title == "Standard")
        #expect(standard.detail == "about 22% of one core on this Mac. Recommended.")
        #expect(premium.title == "Premium (Experimental)")
        #expect(premium.detail == "about 35% of one core. Sometimes clearer on very weak signals.")
    }

    @Test func inputPickerListsInputDevicesOnly() {
        let mic = AudioDevice(id: 1, uid: "mic", name: "USB PnP Sound Device", manufacturer: "C-Media Electronics Inc.",
                              inputChannels: 1, outputChannels: 2, sampleRate: 48000)
        let speakers = AudioDevice(id: 2, uid: "spk", name: "Speakers", manufacturer: "Apple", inputChannels: 0,
                                   outputChannels: 2, sampleRate: 48000)
        let saved = DeviceRef(uid: "gone", name: "Old Interface", manufacturer: "X")
        let menu = inputMenu(devices: [mic, speakers], current: saved)
        #expect(menu.items.map(\.title) == ["USB PnP Sound Device", "Old Interface (not connected)"])
        #expect(menu.selectedID == "missing")
        let found = inputMenu(devices: [mic, speakers], current: DeviceRef(uid: "mic", name: "x", manufacturer: "y"))
        #expect(found.items.count == 1)
        #expect(found.selectedID == "device:mic")
        #expect(inputMenu(devices: [mic], current: nil).selectedID == "none")
    }

    @Test func profileSummaryShowsNRUnavailableInCW() {
        let cw = Profile.builtIn.first { $0.name == "CW" }!
        #expect(profileSummary(cw).contains { $0.contains("Noise reduction unavailable in CW") })
        let voice = Profile.builtIn.first { $0.name == "Voice" }!
        #expect(profileSummary(voice) == ["Band-pass 300 – 2700 Hz", "Noise reduction on, strength 38",
                                          "Notch off · Crash limiter on"])
    }
}

struct VersionTextTests {
    @Test func versionComesFromBundleKeys() {
        #expect(versionText(["CFBundleShortVersionString": "1.2", "CFBundleVersion": "7"]) == "1.2 (7)")
        #expect(versionText(["CFBundleShortVersionString": "1.2"]) == "1.2")
    }
}
