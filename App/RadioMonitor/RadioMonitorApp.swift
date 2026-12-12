import SwiftUI

@main
struct RadioMonitorApp: App {
    var body: some Scene {
        MenuBarExtra("Radio Monitor", systemImage: "antenna.radiowaves.left.and.right") {
            Text("Radio Monitor")
        }
        .menuBarExtraStyle(.window)

        Settings {
            EmptyView()
        }
    }
}
