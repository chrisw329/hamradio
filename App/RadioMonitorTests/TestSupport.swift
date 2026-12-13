// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import RadioDSP
import RadioEngine
@testable import RadioMonitor

/// An engine that records what `AppModel` asks of it.
@MainActor
final class FakeEngine: EngineControlling {
    enum Call: Equatable { case setParams, start, stop }

    var state: EngineState = .off
    var onStateChange: ((EngineState) -> Void)?
    var input: DeviceRef?
    var output: OutputChoice = .systemDefault
    var nrModel: NRModel = .defaultModel { didSet { nrModelSets.append(nrModel) } }
    var nrStatus: NRStatus = .idle
    var onNRStatusChange: ((NRStatus) -> Void)?
    /// False once the fake I/O is "poisoned" (a hung worker): nothing can restart.
    var canRetry = true

    private(set) var calls: [Call] = []
    private(set) var pushed: [rdsp_params] = []
    private(set) var nrModelSets: [NRModel] = []
    var fakeLevels: (input: Float, output: Float) = (0, 0)
    var fakeStats = EngineStats(captureFill: 0, playbackFill: 0, overruns: 0, underruns: 0, latencyMs: 0)

    var lastParams: rdsp_params? { pushed.last }

    func start() { calls.append(.start) }
    func stop() { calls.append(.stop) }
    func setParams(_ p: rdsp_params) {
        calls.append(.setParams)
        pushed.append(p)
    }
    func levels() -> (input: Float, output: Float) { fakeLevels }
    func stats() -> EngineStats { fakeStats }
}

private let suitePrefix = "RadioMonitorTests."
private let preferencesDir = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences")

/// cfprefsd writes an empty plist for each removed suite, sometimes after the test has
/// finished, so the first suite of a run sweeps up the files earlier runs left behind.
private let sweepEarlierRuns: Void = {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: preferencesDir.path())) ?? []
    for file in files where file.hasPrefix(suitePrefix) && file.hasSuffix(".plist") {
        try? FileManager.default.removeItem(at: preferencesDir.appending(path: file))
    }
}()

/// Runs `body` with a fresh, private defaults suite and deletes it afterwards.
func withDefaults<T>(_ body: (UserDefaults, String) throws -> T) rethrows -> T {
    sweepEarlierRuns
    let name = suitePrefix + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defer {
        defaults.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
        try? FileManager.default.removeItem(at: preferencesDir.appending(path: "\(name).plist"))
    }
    return try body(defaults, name)
}
