// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

public enum EngineState: Equatable, Sendable {
    case off, starting, running, waitingForInput
    case reconnecting(attempt: Int)
    case outputUnavailable, permissionNeeded
    case failed(reason: String)
}

public enum EngineEvent: Equatable, Sendable {
    case start, stop
    case permissionGranted, permissionDenied
    case ioStarted, ioFailed(reason: String)
    case ioHung(reason: String)    // the worker hung and the io is poisoned: nothing can start again
    case inputStalled, inputLost, inputAvailable
    case outputLost, outputAvailable
    case selectionChanged          // the device that should be in use differs from the one in use
    case retryTimerFired
}

public enum EngineEffect: Equatable, Sendable {
    case requestPermission, startIO, stopIO, stopInputOnly
    case scheduleRetry(afterSeconds: Double), cancelRetry
}

/// Back-off before the next reconnect try: 1 -> 2, 2 -> 4, 3 -> 8, 4 and above -> 10 seconds.
public func retryDelay(attempt: Int) -> Double {
    switch attempt {
    case ..<2: return 2
    case 2: return 4
    case 3: return 8
    default: return 10
    }
}

/// Pure transition function. Pairs not listed in the table leave the state unchanged with no effects.
public func engineReduce(_ state: EngineState, _ event: EngineEvent) -> (EngineState, [EngineEffect]) {
    if event == .stop { return (.off, [.stopIO, .cancelRetry]) }

    switch (state, event) {
    case (.off, .start), (.permissionNeeded, .start), (.failed, .start):
        return (.starting, [.requestPermission])

    case (.starting, .permissionGranted): return (.starting, [.startIO])
    case (.starting, .permissionDenied): return (.permissionNeeded, [])
    case (.starting, .ioStarted): return (.running, [])
    case (.starting, .ioFailed(let r)), (.running, .ioFailed(let r)): return (.failed(reason: r), [.stopIO])

    case (.starting, .inputLost), (.running, .inputLost):
        return (.waitingForInput, [.stopInputOnly])
    case (.starting, .outputLost), (.running, .outputLost):
        return (.outputUnavailable, [.stopIO])
    case (.starting, .inputStalled), (.running, .inputStalled):
        return (.reconnecting(attempt: 1), [.stopInputOnly, .scheduleRetry(afterSeconds: retryDelay(attempt: 1))])

    case (.running, .selectionChanged), (.starting, .selectionChanged): return (.starting, [.startIO])

    case (.reconnecting(let n), .retryTimerFired): return (.reconnecting(attempt: n), [.startIO])
    case (.reconnecting, .ioStarted): return (.running, [.cancelRetry])
    case (.reconnecting(let n), .inputStalled):
        return (.reconnecting(attempt: n + 1), [.stopInputOnly, .scheduleRetry(afterSeconds: retryDelay(attempt: n + 1))])
    case (.reconnecting(let n), .ioFailed):
        return (.reconnecting(attempt: n + 1), [.scheduleRetry(afterSeconds: retryDelay(attempt: n + 1))])
    case (.reconnecting, .inputLost): return (.waitingForInput, [.stopInputOnly, .cancelRetry])
    case (.reconnecting, .outputLost): return (.outputUnavailable, [.stopIO, .cancelRetry])

    case (.starting, .ioHung(let r)), (.running, .ioHung(let r)): return (.failed(reason: r), [.stopIO])
    case (.reconnecting, .ioHung(let r)): return (.failed(reason: r), [.stopIO, .cancelRetry])
    // Reported by a stop that found the hang, so the I/O is already stopped.
    case (.outputUnavailable, .ioHung(let r)), (.failed, .ioHung(let r)): return (.failed(reason: r), [])

    case (.waitingForInput, .inputAvailable), (.failed, .inputAvailable): return (.starting, [.startIO])
    case (.outputUnavailable, .outputAvailable): return (.starting, [.startIO])

    default: return (state, [])
    }
}
