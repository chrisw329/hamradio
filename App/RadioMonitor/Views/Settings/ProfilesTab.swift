// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The profile list and its actions. Built-ins can be changed (in the panel) and reset, not
/// deleted; Rename and Delete apply to custom profiles only.
struct ProfilesTab: View {
    let model: AppModel
    @State private var naming: Naming?
    @State private var name = ""

    private enum Naming: Identifiable {
        case saveNew, rename
        var id: Self { self }
    }

    var body: some View {
        let profile = model.currentProfile
        let actions = profileActions(for: profile.name)
        let availability = nrAvailability(profile: profile)
        SettingsPage {
            HStack(alignment: .top, spacing: 20) {
                List(selection: Binding(get: { Optional(profile.name) }, set: { n in
                    if let n { model.selectProfile(named: n) }
                })) {
                    ForEach(model.settings.profiles.map(\.name), id: \.self) { n in
                        HStack {
                            Text(n)
                            Spacer()
                            Text(AppSettings.isBuiltIn(n) ? "built-in" : "custom")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        .tag(n)
                    }
                }
                .frame(width: 220)
                .accessibilityLabel("Profiles")
                VStack(alignment: .leading, spacing: 10) {
                    Text(profile.name).fontWeight(.semibold)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(profileSummary(profile), id: \.self) { Text($0) }
                    }
                    .foregroundStyle(.secondary)
                    if let reason = availability.reason {
                        Text(reason).font(SettingsStyle.note).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button("Save current as new…") { name = ""; naming = .saveNew }
                            Button("Reset to defaults") { model.resetProfile(named: profile.name) }
                                .disabled(!actions.canReset)
                        }
                        HStack(spacing: 8) {
                            Button("Rename") { name = profile.name; naming = .rename }
                                .disabled(!actions.canRename)
                            Button("Delete") { model.deleteProfile(named: profile.name) }
                                .disabled(!actions.canDelete)
                        }
                    }
                    .fixedSize()
                    .padding(.top, 6)
                    Text("Built-in profiles can be changed and reset, not deleted.")
                        .font(SettingsStyle.note).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .alert(naming == .rename ? "Rename profile" : "Save current as new profile",
               isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button(naming == .rename ? "Rename" : "Save") { commit(profile.name) }
                .disabled(!model.isNameAvailable(name))
        } message: {
            Text("The name must not be empty or already in use.")
        }
    }

    private func commit(_ current: String) {
        switch naming {
        case .saveNew: model.saveCurrentAsNew(name: name)
        case .rename: model.renameProfile(current, to: name)
        case nil: break
        }
        naming = nil
    }
}
