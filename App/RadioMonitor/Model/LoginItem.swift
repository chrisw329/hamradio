// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import ServiceManagement

/// The login item's state as the system reports it (SMAppService.Status).
enum LoginItemStatus: Equatable {
    case enabled, notRegistered, requiresApproval, notFound
}

/// "Open Radio Monitor at login". The real implementation registers the app itself as a login
/// item; tests pass a fake, so they never touch the owner's login items.
@MainActor
protocol LoginItemControlling: AnyObject {
    /// What the system says now (the owner can also change it in System Settings).
    var status: LoginItemStatus { get }
    func setEnabled(_ on: Bool) throws
    /// Opens System Settings → General → Login Items.
    func openSystemSettings()
}

@MainActor
final class SystemLoginItem: LoginItemControlling {
    private var service: SMAppService { .mainApp }

    var status: LoginItemStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        default: .notRegistered
        }
    }

    func setEnabled(_ on: Bool) throws {
        if on { try service.register() } else { try service.unregister() }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// What Settings says when the system wants the owner's approval.
let loginItemApprovalMessage = "Approve Radio Monitor in System Settings → General → Login Items"
