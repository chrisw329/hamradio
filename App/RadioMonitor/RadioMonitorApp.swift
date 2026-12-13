// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import RadioEngine
import SwiftUI

@main
struct RadioMonitorApp: App {
    /// True when the app was launched as the host for the unit tests. xcodebuild sets
    /// `XCTestConfigurationFilePath` in the host's environment before it starts, so this is
    /// known from the first line of `init` (the XCTest classes may not be loaded yet then).
    static let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Nil when running as the test host: no engine, no device catalog, no permission request,
    /// no global shortcut and no audio, whatever the stored settings say.
    @State private var model: AppModel?

    init() {
        guard !Self.isTestHost else { return }
        let catalog = CoreAudioDeviceCatalog()      // the engine watches it; the pickers list it
        let engine = Engine(catalog: catalog, permission: MicrophonePermission())
        let model = AppModel(engine: engine, store: SettingsStore(defaults: .standard),
                             deviceList: catalog, loginItem: SystemLoginItem(), hotKey: CarbonHotKeyRegistrar(),
                             inputVolume: catalog, showsFirstRun: true,
                             // Coalesces slider drags; a waiting save is written when the app quits.
                             saveScheduler: DebouncedSave(delay: .milliseconds(300)),
                             systemShortcuts: SystemShortcuts())
        model.registerBypassShortcut()
        _model = State(initialValue: model)
    }

    var body: some Scene {
        MenuBarExtra {
            if let model {
                PanelView(model: model)
            } else {
                Text("Radio Monitor")
            }
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            if let model {
                SettingsView(model: model)
            }
        }
    }
}

/// The menu-bar icon, following the model. Off when there is no model (the test host).
private struct MenuBarLabel: View {
    let model: AppModel?

    var body: some View {
        let form = model?.iconForm ?? .off     // read here so the label observes it
        MenuBarIcon(form: form)
            .accessibilityLabel("Radio Monitor")
            .accessibilityValue(form.accessibilityName)
    }
}
