// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import RadioEngine

struct Row: Sendable, CustomTestStringConvertible {
    let state: EngineState
    let event: EngineEvent
    let next: EngineState
    let effects: [EngineEffect]
    var testDescription: String { "\(state) + \(event)" }
}

let rows: [Row] = [
    Row(state: .off, event: .stop, next: .off, effects: [.stopIO, .cancelRetry]),
    Row(state: .running, event: .stop, next: .off, effects: [.stopIO, .cancelRetry]),
    Row(state: .reconnecting(attempt: 3), event: .stop, next: .off, effects: [.stopIO, .cancelRetry]),
    Row(state: .waitingForInput, event: .stop, next: .off, effects: [.stopIO, .cancelRetry]),
    Row(state: .failed(reason: "x"), event: .stop, next: .off, effects: [.stopIO, .cancelRetry]),
    Row(state: .off, event: .start, next: .starting, effects: [.requestPermission]),
    Row(state: .permissionNeeded, event: .start, next: .starting, effects: [.requestPermission]),
    Row(state: .failed(reason: "x"), event: .start, next: .starting, effects: [.requestPermission]),
    Row(state: .starting, event: .permissionGranted, next: .starting, effects: [.startIO]),
    Row(state: .starting, event: .permissionDenied, next: .permissionNeeded, effects: []),
    Row(state: .starting, event: .ioStarted, next: .running, effects: []),
    Row(state: .starting, event: .ioFailed(reason: "boom"), next: .failed(reason: "boom"), effects: [.stopIO]),
    Row(state: .running, event: .ioFailed(reason: "boom"), next: .failed(reason: "boom"), effects: [.stopIO]),
    Row(state: .starting, event: .inputLost, next: .waitingForInput, effects: [.stopInputOnly]),
    Row(state: .running, event: .inputLost, next: .waitingForInput, effects: [.stopInputOnly]),
    Row(state: .starting, event: .outputLost, next: .outputUnavailable, effects: [.stopIO]),
    Row(state: .running, event: .outputLost, next: .outputUnavailable, effects: [.stopIO]),
    Row(state: .starting, event: .inputStalled, next: .reconnecting(attempt: 1), effects: [.stopInputOnly, .scheduleRetry(afterSeconds: 2)]),
    Row(state: .running, event: .inputStalled, next: .reconnecting(attempt: 1), effects: [.stopInputOnly, .scheduleRetry(afterSeconds: 2)]),
    Row(state: .running, event: .selectionChanged, next: .starting, effects: [.startIO]),
    Row(state: .reconnecting(attempt: 2), event: .retryTimerFired, next: .reconnecting(attempt: 2), effects: [.startIO]),
    Row(state: .reconnecting(attempt: 2), event: .ioStarted, next: .running, effects: [.cancelRetry]),
    Row(state: .reconnecting(attempt: 1), event: .inputStalled, next: .reconnecting(attempt: 2), effects: [.stopInputOnly, .scheduleRetry(afterSeconds: 4)]),
    Row(state: .reconnecting(attempt: 3), event: .inputStalled, next: .reconnecting(attempt: 4), effects: [.stopInputOnly, .scheduleRetry(afterSeconds: 10)]),
    Row(state: .reconnecting(attempt: 1), event: .ioFailed(reason: "a"), next: .reconnecting(attempt: 2), effects: [.scheduleRetry(afterSeconds: 4)]),
    Row(state: .reconnecting(attempt: 5), event: .ioFailed(reason: "b"), next: .reconnecting(attempt: 6), effects: [.scheduleRetry(afterSeconds: 10)]),
    Row(state: .reconnecting(attempt: 2), event: .inputLost, next: .waitingForInput, effects: [.stopInputOnly, .cancelRetry]),
    Row(state: .reconnecting(attempt: 2), event: .outputLost, next: .outputUnavailable, effects: [.stopIO, .cancelRetry]),
    Row(state: .starting, event: .selectionChanged, next: .starting, effects: [.startIO]),
    Row(state: .failed(reason: "x"), event: .inputAvailable, next: .starting, effects: [.startIO]),
    Row(state: .waitingForInput, event: .inputAvailable, next: .starting, effects: [.startIO]),
    Row(state: .outputUnavailable, event: .outputAvailable, next: .starting, effects: [.startIO]),
    // A hung worker (the io is poisoned) fails for good, whatever the state.
    Row(state: .starting, event: .ioHung(reason: "h"), next: .failed(reason: "h"), effects: [.stopIO]),
    Row(state: .running, event: .ioHung(reason: "h"), next: .failed(reason: "h"), effects: [.stopIO]),
    Row(state: .reconnecting(attempt: 2), event: .ioHung(reason: "h"), next: .failed(reason: "h"), effects: [.stopIO, .cancelRetry]),
    Row(state: .outputUnavailable, event: .ioHung(reason: "h"), next: .failed(reason: "h"), effects: []),
    Row(state: .failed(reason: "x"), event: .ioHung(reason: "h"), next: .failed(reason: "h"), effects: []),
    Row(state: .off, event: .ioHung(reason: "h"), next: .off, effects: []),
]

@Test(arguments: rows)
func transitionTable(_ row: Row) {
    let (s, e) = engineReduce(row.state, row.event)
    #expect(s == row.next)
    #expect(e == row.effects)
}

@Test func retryDelays() {
    #expect([1, 2, 3, 4, 9].map(retryDelay) == [2, 4, 8, 10, 10])
}

@Test func neverRestartsWithoutDevice() {
    for ev: EngineEvent in [.retryTimerFired, .inputStalled, .ioFailed(reason: "x")] {
        let (_, effects) = engineReduce(.waitingForInput, ev)
        #expect(!effects.contains(.startIO))
    }
}

@Test func unlistedPairsAreNoOps() {
    let (s, e) = engineReduce(.off, .inputStalled)
    #expect(s == .off)
    #expect(e.isEmpty)
}
