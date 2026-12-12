import ServiceManagement

/// "Open Radio Monitor at login". The real implementation registers the app itself as a login
/// item; tests pass a fake, so they never touch the owner's login items.
@MainActor
protocol LoginItemControlling: AnyObject {
    /// What the system says now (the owner can also change it in System Settings).
    var isEnabled: Bool { get }
    func setEnabled(_ on: Bool) throws
}

@MainActor
final class SystemLoginItem: LoginItemControlling {
    private var service: SMAppService { .mainApp }

    var isEnabled: Bool { service.status == .enabled }

    func setEnabled(_ on: Bool) throws {
        if on { try service.register() } else { try service.unregister() }
    }
}
