import SwiftUI

/// Open at login and start-on-launch. Both are off by default, so audio never starts on its own.
struct GeneralTab: View {
    let model: AppModel

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Open Radio Monitor at login", isOn: Binding(get: { model.settings.openAtLogin },
                                                                   set: { model.setOpenAtLogin($0) }))
                if let error = model.loginItemError {
                    Text(error)
                        .font(SettingsStyle.note)
                        .foregroundStyle(PanelStyle.attention)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                    if model.loginItemNeedsApproval {
                        Button("Open Login Items…") { model.openLoginItemsSettings() }
                            .padding(.leading, 20)
                    }
                }
            }
            Toggle("Start monitoring when the app opens", isOn: Binding(get: { model.settings.startOnLaunch },
                                                                         set: { model.setStartOnLaunch($0) }))
            Text("Both are off by default, so audio never starts on its own.")
                .font(SettingsStyle.note).foregroundStyle(.secondary)
            // Task 25 adds the bypass shortcut row here.
        }
    }
}
