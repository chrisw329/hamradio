// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioDSP
import RadioEngine

/// Everything `AppModel` uses of the engine. The app's `Engine` conforms; tests use a fake.
@MainActor
protocol EngineControlling: AnyObject {
    var state: EngineState { get }
    var onStateChange: ((EngineState) -> Void)? { get set }
    var input: DeviceRef? { get set }
    var output: OutputChoice { get set }
    var nrModel: NRModel { get set }
    var nrStatus: NRStatus { get }
    var onNRStatusChange: ((NRStatus) -> Void)? { get set }
    /// False once a hung worker has poisoned the engine: nothing can restart it, so the panel
    /// offers no "Try now" and `AppModel.retry()` does nothing.
    var canRetry: Bool { get }

    func start()
    func stop()
    func setParams(_ p: rdsp_params)
    func levels() -> (input: Float, output: Float)
    func stats() -> EngineStats
}

extension Engine: EngineControlling {}
