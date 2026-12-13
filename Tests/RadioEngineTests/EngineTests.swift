// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
import RadioDSP
@testable import RadioEngine

// MARK: - Fakes (shared with NoiseReductionTests)

final class FakeIO: AudioIO {
    var starts: [(input: UInt32, output: UInt32)] = []
    var stopCount = 0
    var stopInputCount = 0
    var startResult: Int32 = 0
    var inputCallbackCount: UInt64 = 0
    var outputCallbackCount: UInt64 = 0
    var blocksProcessed: UInt64 = 0
    /// Simulated faults: the output device stops calling back / the worker stops processing.
    var outputFrozen = false
    var workerFrozen = false
    var params: [rdsp_params] = []
    /// Noise-reduction engines offered, in order. Like a chain whose worker never runs, the
    /// pending one is displaced (and handed back) by the next offer.
    var offers: [EngineBox] = []
    private var pending: EngineBox?
    /// Engines to hand back from `takeRetiredNREngine`, oldest first.
    var retired: [EngineBox] = []
    /// When set, the next `stop()` finds a hung worker and poisons the io.
    var poisonOnStop = false
    var isPoisoned = false

    func start(inputID: UInt32, outputID: UInt32) -> Int32 {
        starts.append((inputID, outputID))
        return startResult
    }
    func stop() {
        stopCount += 1
        if poisonOnStop { isPoisoned = true }
    }
    func stopInput() { stopInputCount += 1 }
    func setParams(_ p: rdsp_params) { params.append(p) }
    func levels() -> (input: Float, output: Float) { (0.5, 0.25) }
    func stats() -> EngineStats {
        EngineStats(captureFill: 256, playbackFill: 512, overruns: 1, underruns: 2, latencyMs: 16)
    }
    var blockTimeTakes = 0
    func takeBlockTimes() -> (maxUs: Int, meanUs: Int) {
        blockTimeTakes += 1
        return (4000, 1500)
    }
    func offerNREngine(_ e: EngineBox) -> EngineBox? {
        offers.append(e)
        defer { pending = e }
        return pending
    }
    func takeRetiredNREngine() -> EngineBox? { retired.isEmpty ? nil : retired.removeFirst() }

    /// Simulates a quarter second of live audio: input callbacks, output callbacks and
    /// processed blocks all advance, except those frozen by a simulated fault.
    func deliver() {
        inputCallbackCount += 7
        if !outputFrozen { outputCallbackCount += 7 }
        if !workerFrozen { blocksProcessed += 7 }
    }
}

final class FakeCatalog: DeviceCatalog {
    var list: [AudioDevice]
    var defaultUID: String?
    var onChange: (@Sendable () -> Void)?

    init(_ list: [AudioDevice], defaultUID: String?) {
        self.list = list
        self.defaultUID = defaultUID
    }
    func devices() -> [AudioDevice] { list }
    func defaultOutputUID() -> String? { defaultUID }
    func fire() { onChange?() }
}

struct FakePermission: PermissionProviding {
    let granted: Bool
    func request() async -> Bool { granted }
}

// MARK: - Fixtures

let digirig = AudioDevice(id: 10, uid: "digirig-uid", name: "USB PnP Sound Device",
                                  manufacturer: "C-Media Electronics Inc.",
                                  inputChannels: 1, outputChannels: 2, sampleRate: 48000)
let digirigRef = DeviceRef(uid: "digirig-uid", name: "USB PnP Sound Device",
                                   manufacturer: "C-Media Electronics Inc.")
let speakers = AudioDevice(id: 20, uid: "speakers-uid", name: "Mac mini Speakers",
                                   manufacturer: "Apple Inc.", inputChannels: 0, outputChannels: 2,
                                   sampleRate: 48000)
let headphones = AudioDevice(id: 30, uid: "headphones-uid", name: "External Headphones",
                                     manufacturer: "Apple Inc.", inputChannels: 0, outputChannels: 2,
                                     sampleRate: 48000)
let headphonesRef = DeviceRef(uid: "headphones-uid", name: "External Headphones",
                                      manufacturer: "Apple Inc.")

@MainActor
struct Rig {
    let io = FakeIO()
    let catalog: FakeCatalog
    let engine: Engine

    init(devices: [AudioDevice] = [digirig, speakers, headphones],
         defaultUID: String? = "speakers-uid", granted: Bool = true, nrFactory: NREngineFactory? = nil) {
        catalog = FakeCatalog(devices, defaultUID: defaultUID)
        engine = Engine(catalog: catalog, permission: FakePermission(granted: granted), io: io,
                        timersEnabled: false, nrFactory: nrFactory)
        engine.input = digirigRef
    }

    /// start() and wait until the permission request has been answered.
    func start() async {
        engine.start()
        await engine.permissionTask?.value
    }

    /// Start, deliver audio, tick once: the engine is running.
    func startRunning() async {
        await start()
        io.deliver()
        engine.watchdogTick()
    }
}

// MARK: - Tests

@MainActor
@Suite struct EngineTests {
    @Test func startsWhenEverythingIsPresent() async {
        let r = Rig()
        await r.start()
        #expect(r.engine.state == .starting)
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .running)
        #expect(r.io.starts.count == 1)
        #expect(r.io.starts.first?.input == 10)
        #expect(r.io.starts.first?.output == 20)
    }

    @Test func staysStartingUntilAudioArrives() async {
        let r = Rig()
        await r.start()
        #expect(r.io.starts.count == 1)
        r.engine.watchdogTick()
        #expect(r.engine.state == .starting)
    }

    @Test func deniedPermissionNeverStartsIO() async {
        let r = Rig(granted: false)
        await r.start()
        #expect(r.engine.state == .permissionNeeded)
        #expect(r.io.starts.isEmpty)
    }

    @Test func missingInputWaits() async {
        let r = Rig(devices: [speakers])
        await r.start()
        #expect(r.engine.state == .waitingForInput)
        #expect(r.io.starts.isEmpty)
    }

    @Test func stallTriggersReconnect() async {
        let r = Rig()
        await r.startRunning()
        #expect(r.engine.state == .running)
        r.engine.watchdogTick()
        #expect(r.engine.state == .running)
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 1))
        #expect(r.io.stopInputCount == 1)
        #expect(r.engine.pendingRetry == 2)
    }

    @Test func deadInputBacksOffWithoutFlapping() async {
        let r = Rig()
        var seen: [EngineState] = []
        r.engine.onStateChange = { seen.append($0) }
        await r.start()
        for _ in 0..<3 { r.engine.watchdogTick() }
        #expect(r.engine.state == .starting)
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 1))
        #expect(r.engine.pendingRetry == 2)

        r.engine.fireRetry()
        #expect(r.io.starts.count == 2)
        for _ in 0..<3 { r.engine.watchdogTick() }
        #expect(r.engine.state == .reconnecting(attempt: 1))
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 2))
        #expect(r.engine.pendingRetry == 4)
        #expect(!seen.contains(.running))
    }

    @Test func unplugGoesToWaiting() async {
        let r = Rig()
        await r.startRunning()
        r.catalog.list = [speakers, headphones]
        r.catalog.fire()
        #expect(r.engine.state == .waitingForInput)
        #expect(r.io.stopInputCount == 1)
    }

    @Test func replugResumes() async {
        let r = Rig()
        await r.startRunning()
        r.catalog.list = [speakers, headphones]
        r.catalog.fire()
        #expect(r.engine.state == .waitingForInput)

        let replugged = AudioDevice(id: 11, uid: "digirig-uid-port2", name: digirig.name,
                                    manufacturer: digirig.manufacturer, inputChannels: 1,
                                    outputChannels: 2, sampleRate: 48000)
        r.catalog.list = [replugged, speakers, headphones]
        r.catalog.fire()
        #expect(r.engine.state == .starting)
        #expect(r.io.starts.count == 2)
        #expect(r.io.starts.last?.input == 11)
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .running)
    }

    @Test func outputLostStops() async {
        let r = Rig()
        r.engine.output = .device(headphonesRef)
        await r.startRunning()
        #expect(r.io.starts.first?.output == 30)
        r.catalog.list = [digirig, speakers]
        r.catalog.fire()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.stopCount == 1)
        #expect(r.io.starts.count == 1)
    }

    @Test func outputSameAsInputIsRefused() async {
        let r = Rig()
        r.engine.output = .device(digirigRef)
        await r.start()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.starts.isEmpty)
    }

    @Test func defaultOutputChangeRestarts() async {
        let r = Rig()
        await r.startRunning()
        #expect(r.io.starts.last?.output == 20)
        r.catalog.defaultUID = "headphones-uid"
        r.catalog.fire()
        #expect(r.io.starts.count == 2)
        #expect(r.io.starts.last?.input == 10)
        #expect(r.io.starts.last?.output == 30)
    }

    @Test func rateFailureIsReported() async {
        let r = Rig()
        r.io.startResult = -1
        await r.start()
        #expect(r.engine.state == .failed(reason: "The radio interface must run at 48 kHz"))
    }

    @Test func hungStartFails() async {
        let r = Rig()
        r.io.startResult = -2
        await r.start()
        #expect(r.engine.state == .failed(reason: "Audio processing stopped responding. Quit and reopen Radio Monitor."))
    }

    /// A retry that finds the worker hung fails for good instead of scheduling another retry.
    @Test func hungDuringReconnectFails() async {
        let r = Rig()
        await r.startRunning()
        r.engine.watchdogTick()
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 1))
        r.io.startResult = -2
        r.engine.fireRetry()
        #expect(r.engine.state == .failed(reason: "Audio processing stopped responding. Quit and reopen Radio Monitor."))
        #expect(r.engine.pendingRetry == nil)
    }

    @Test func setOutputWhileRunningRestarts() async {
        let r = Rig()
        await r.startRunning()
        #expect(r.io.starts.last?.output == 20)
        r.engine.output = .device(headphonesRef)
        #expect(r.io.starts.count == 2)
        #expect(r.io.starts.last?.input == 10)
        #expect(r.io.starts.last?.output == 30)
        #expect(r.engine.state == .starting)
    }

    @Test func outputLostDuringReconnecting() async {
        let r = Rig()
        r.engine.output = .device(headphonesRef)
        await r.startRunning()
        r.engine.watchdogTick()
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 1))
        r.catalog.list = [digirig, speakers]
        r.catalog.fire()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.stopCount == 1)
        #expect(r.engine.pendingRetry == nil)
    }

    @Test func retryFindsNoOutput() async {
        let r = Rig()
        r.engine.output = .device(headphonesRef)
        await r.startRunning()
        r.engine.watchdogTick()
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 1))
        // The output vanishes without a catalog notification reaching the engine first.
        r.catalog.list = [digirig, speakers]
        r.engine.fireRetry()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.starts.count == 1)
        #expect(r.io.stopCount == 1)
    }

    @Test func failedRetriesOnReplug() async {
        let r = Rig()
        r.io.startResult = -1
        await r.start()
        #expect(r.engine.state == .failed(reason: "The radio interface must run at 48 kHz"))
        r.catalog.list = [speakers, headphones]
        r.catalog.fire()
        #expect(r.io.starts.count == 1)
        r.io.startResult = 0
        r.catalog.list = [digirig, speakers, headphones]
        r.catalog.fire()
        #expect(r.io.starts.count == 2)
        #expect(r.engine.state == .starting)
    }

    @Test func stopAlwaysReturnsToOff() async {
        // From running.
        let a = Rig()
        await a.startRunning()
        a.engine.stop()
        #expect(a.engine.state == .off)
        #expect(a.io.stopCount == 1)

        // From waiting for input; a later replug must not start anything.
        let b = Rig(devices: [speakers])
        await b.start()
        b.engine.stop()
        #expect(b.engine.state == .off)
        b.catalog.list = [digirig, speakers]
        b.catalog.fire()
        #expect(b.engine.state == .off)
        #expect(b.io.starts.isEmpty)

        // From reconnecting; the pending retry is cancelled.
        let c = Rig()
        await c.startRunning()
        c.engine.watchdogTick()
        c.engine.watchdogTick()
        #expect(c.engine.state == .reconnecting(attempt: 1))
        c.engine.stop()
        #expect(c.engine.state == .off)
        #expect(c.engine.pendingRetry == nil)

        // Stop while the permission request is outstanding: its answer is ignored.
        let d = Rig()
        d.engine.start()
        d.engine.stop()
        await d.engine.permissionTask?.value
        #expect(d.engine.state == .off)
        #expect(d.io.starts.isEmpty)
    }

    // MARK: Output and worker watchdog

    @Test func outputStallShowsUnavailable() async {
        let r = Rig()
        await r.startRunning()
        r.io.outputFrozen = true
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .running)
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.stopCount == 1)
    }

    @Test func workerStallFails() async {
        let r = Rig()
        await r.startRunning()
        r.io.workerFrozen = true
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .running)
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .failed(reason: "Audio processing stopped"))
        #expect(r.io.stopCount == 1)
    }

    /// A stalled worker that the stop cannot join (the io is poisoned) reports the hung reason.
    @Test func stallThatPoisonsShowsHungReason() async {
        let r = Rig()
        await r.startRunning()
        r.io.workerFrozen = true
        r.io.poisonOnStop = true
        r.io.deliver()
        r.engine.watchdogTick()
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .failed(reason: "Audio processing stopped responding. Quit and reopen Radio Monitor."))
        #expect(r.io.stopCount >= 1)
    }

    /// A stall whose stop finds the worker hung reports the hung failure once, not the stall
    /// reason first.
    @Test func poisoningStallReportsOnce() async {
        let r = Rig()
        await r.startRunning()
        var seen: [EngineState] = []
        r.engine.onStateChange = { seen.append($0) }
        r.io.workerFrozen = true
        r.io.poisonOnStop = true
        r.io.deliver()
        r.engine.watchdogTick()
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(seen == [.failed(reason: "Audio processing stopped responding. Quit and reopen Radio Monitor.")])
    }

    /// Once the io is poisoned nothing restarts it: neither a catalog change with the radio
    /// interface present nor start().
    @Test func hungFailureIsTerminal() async {
        let r = Rig()
        r.io.isPoisoned = true
        r.io.startResult = -2
        await r.start()
        let hung = EngineState.failed(reason: "Audio processing stopped responding. Quit and reopen Radio Monitor.")
        #expect(r.engine.state == hung)
        #expect(r.engine.canRetry == false)         // the app offers no "Try now"
        let starts = r.io.starts.count
        var calls = 0
        r.engine.onStateChange = { _ in calls += 1 }
        r.catalog.fire()                  // the input is listed
        #expect(r.engine.state == hung)
        r.engine.start()
        await r.engine.permissionTask?.value
        #expect(r.engine.state == hung)
        #expect(calls == 0)
        #expect(r.io.starts.count == starts)
    }

    @Test func healthyAudioKeepsRunning() async {
        let r = Rig()
        await r.startRunning()
        #expect(r.engine.canRetry)
        for _ in 0..<20 {
            r.io.deliver()
            r.engine.watchdogTick()
        }
        #expect(r.engine.state == .running)
        #expect(r.io.stopCount == 0)
        #expect(r.io.stopInputCount == 0)
    }

    @Test func startWithDeadOutputNeverShowsRunning() async {
        let r = Rig()
        var seen: [EngineState] = []
        r.engine.onStateChange = { seen.append($0) }
        r.io.outputFrozen = true
        await r.start()
        for _ in 0..<3 {
            r.io.deliver()
            r.engine.watchdogTick()
        }
        #expect(r.engine.state == .starting)
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.stopCount == 1)
        #expect(!seen.contains(.running))
    }

    /// An output that stays listed but stops calling back raises no catalog event, so
    /// outputUnavailable retries on its own every 2 s (8 ticks) while the output resolves.
    @Test func stalledOutputRetriesWithoutFlapping() async {
        let r = Rig()
        await r.startRunning()
        r.io.outputFrozen = true
        r.io.deliver(); r.engine.watchdogTick()
        r.io.deliver(); r.engine.watchdogTick()
        #expect(r.engine.state == .outputUnavailable)

        var seen: [EngineState] = []
        r.engine.onStateChange = { seen.append($0) }
        for _ in 0..<7 { r.engine.watchdogTick() }
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.starts.count == 1)
        r.engine.watchdogTick()
        #expect(r.engine.state == .starting)
        #expect(r.io.starts.count == 2)

        // Still dead: input arrives, output does not; back to outputUnavailable, never running.
        for _ in 0..<4 {
            r.io.deliver()
            r.engine.watchdogTick()
        }
        #expect(r.engine.state == .outputUnavailable)
        #expect(!seen.contains(.running))

        // The output comes back: the next retry reaches running.
        r.io.outputFrozen = false
        for _ in 0..<8 { r.engine.watchdogTick() }
        #expect(r.engine.state == .starting)
        #expect(r.io.starts.count == 3)
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .running)
    }

    @Test func missingOutputDoesNotRetry() async {
        let r = Rig()
        r.engine.output = .device(headphonesRef)
        await r.startRunning()
        r.catalog.list = [digirig, speakers]
        r.catalog.fire()
        #expect(r.engine.state == .outputUnavailable)
        for _ in 0..<20 { r.engine.watchdogTick() }
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.starts.count == 1)
    }

    // MARK: Catalog events off the main thread

    /// The real catalog calls onChange on a CoreAudio thread; the engine must hop to the main actor.
    @Test func catalogChangeOffMainThreadIsHandled() async throws {
        let r = Rig()
        await r.startRunning()
        r.catalog.list = [speakers, headphones]
        let onChange = try #require(r.catalog.onChange)
        DispatchQueue.global().async {
            precondition(!Thread.isMainThread)
            onChange()
        }
        for _ in 0..<200 where r.engine.state != .waitingForInput {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(r.engine.state == .waitingForInput)
        #expect(r.io.stopInputCount == 1)
    }

    @Test func statsLogLeavesBlockTimesToStats() async {
        let r = Rig()
        await r.startRunning()
        for _ in 0..<80 {   // two of the engine's own 10 s stats logs
            r.io.deliver()
            r.engine.watchdogTick()
        }
        #expect(r.engine.state == .running)
        #expect(r.io.blockTimeTakes == 0)
        let s = r.engine.stats()
        #expect(s.blockMaxUs == 4000 && s.blockMeanUs == 1500)
        #expect(r.io.blockTimeTakes == 1)
    }
}
