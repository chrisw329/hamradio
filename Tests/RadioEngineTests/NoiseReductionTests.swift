// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Synchronization
import Testing
import RadioDSP
@testable import RadioEngine

// MARK: - Fakes

/// The state behind one fake engine: which model it was made for and how often it was destroyed.
/// Destroy runs on whatever thread frees the engine, so the count is atomic.
final class FakeNR: Sendable {
    let model: NRModel
    let destroyed = Atomic<Int>(0)
    init(_ model: NRModel) { self.model = model }
}

/// A malloc'd `rdsp_nr_engine` whose destroy counts itself on `state`.
private func fakeEngine(_ state: FakeNR) -> EngineBox {
    let e = malloc(MemoryLayout<rdsp_nr_engine>.size)!.bindMemory(to: rdsp_nr_engine.self, capacity: 1)
    e.initialize(to: rdsp_nr_engine(
        state: Unmanaged.passRetained(state).toOpaque(),
        latency_frames: nil,
        set_strength: nil,
        process: { _, _, _ in },
        reset: nil,
        destroy: { raw in
            let s = Unmanaged<FakeNR>.fromOpaque(raw!)
            s.takeUnretainedValue().destroyed.add(1, ordering: .relaxed)
            s.release()
        }
    ))
    return EngineBox(e)
}

/// The fake behind an engine made by `FakeFactory`. Only while the box is not yet freed.
private func fake(_ box: EngineBox) -> FakeNR {
    Unmanaged<FakeNR>.fromOpaque(box.pointer.pointee.state!).takeUnretainedValue()
}

/// Makes fake engines off the main actor. While `failing` is set every creation fails;
/// `premiumGate` holds Premium creations until it is signalled.
final class FakeFactory: NREngineFactory {
    let failing: Atomic<Bool>
    let premiumGate: DispatchSemaphore?
    let made = Mutex<[FakeNR]>([])

    init(failing: Bool = false, premiumGate: DispatchSemaphore? = nil) {
        self.failing = Atomic(failing)
        self.premiumGate = premiumGate
    }

    func make(_ model: NRModel) -> EngineBox? {
        if model == .premium { premiumGate?.wait() }
        if failing.load(ordering: .relaxed) { return nil }
        let state = FakeNR(model)
        made.withLock { $0.append(state) }
        return fakeEngine(state)
    }
}

// MARK: - Tests

@MainActor
@Suite struct NoiseReductionTests {
    @Test func startLoadsDefaultStandard() async {
        let r = Rig(nrFactory: FakeFactory())
        var seen: [NRStatus] = []
        r.engine.onNRStatusChange = { seen.append($0) }
        #expect(r.engine.nrModel == .standard)
        r.engine.start()
        #expect(r.engine.nrStatus == .loading(.standard))
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .ready(.standard))
        #expect(seen == [.loading(.standard), .ready(.standard)])
        #expect(r.io.offers.count == 1)
        #expect(r.io.offers.map { fake($0).model } == [.standard])
    }

    @Test func premiumIsExperimental() {
        #expect(NRModel.premium.isExperimental)
        #expect(!NRModel.standard.isExperimental)
        #expect(NRModel.standard.displayName == "NNR Standard")
        #expect(NRModel.premium.displayName == "NNR Premium")
    }

    /// Before the first start the status is idle, a model choice does not change it, and no
    /// callback fires.
    @Test func statusIdleBeforeStart() async {
        let r = Rig(nrFactory: FakeFactory())
        var seen: [NRStatus] = []
        r.engine.onNRStatusChange = { seen.append($0) }
        #expect(r.engine.nrStatus == .idle)
        r.engine.nrModel = .premium
        #expect(r.engine.nrStatus == .idle)
        #expect(seen.isEmpty)
        r.engine.start()
        #expect(seen == [.loading(.premium)])
        await r.engine.nrSettled()
    }

    @Test func modelChangeOffersNewEngine() async throws {
        let r = Rig(nrFactory: FakeFactory())
        await r.startRunning()
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .ready(.standard))
        try #require(r.io.offers.count == 1)
        let standard = fake(r.io.offers[0])     // read now: the engine frees the box below
        r.engine.nrModel = .premium
        #expect(r.engine.nrStatus == .loading(.premium))
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .ready(.premium))
        try #require(r.io.offers.count == 2)
        let premium = fake(r.io.offers[1])
        #expect(standard.model == .standard)
        #expect(premium.model == .premium)
        // The worker never ran, so the Premium offer displaced Standard: the engine frees it.
        #expect(standard.destroyed.load(ordering: .relaxed) == 1)
        #expect(premium.destroyed.load(ordering: .relaxed) == 0)
    }

    /// A creation overtaken by a newer model change is freed, never offered. Creations run one
    /// after another on the engine's queue, so the held Premium one is released before the
    /// Standard one can run.
    @Test func staleCreationIsDropped() async throws {
        let gate = DispatchSemaphore(value: 0)
        let factory = FakeFactory(premiumGate: gate)
        let r = Rig(nrFactory: factory)
        r.engine.nrModel = .premium
        r.engine.start()
        #expect(r.engine.nrStatus == .loading(.premium))
        r.engine.nrModel = .standard
        #expect(r.engine.nrStatus == .loading(.standard))
        gate.signal()
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .ready(.standard))
        try #require(r.io.offers.count == 1)    // before fake(): a displaced box is already freed
        #expect(fake(r.io.offers[0]).model == .standard)
        let made = factory.made.withLock { $0 }
        let premium = made.filter { $0.model == .premium }
        #expect(premium.count == 1)
        #expect(premium.first?.destroyed.load(ordering: .relaxed) == 1)
        #expect(made.filter { $0.model == .standard }.map { $0.destroyed.load(ordering: .relaxed) } == [0])
    }

    @Test func factoryFailureKeepsAudio() async {
        let r = Rig(nrFactory: FakeFactory(failing: true))
        await r.startRunning()
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .failed(reason: "Noise reduction could not start", active: nil))
        #expect(r.engine.state == .running)
        #expect(r.io.offers.isEmpty)
    }

    /// A failed model change leaves the previous engine installed, and the status says so.
    @Test func failedModelChangeKeepsActive() async throws {
        let factory = FakeFactory()
        let r = Rig(nrFactory: factory)
        await r.startRunning()
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .ready(.standard))
        factory.failing.store(true, ordering: .relaxed)
        r.engine.nrModel = .premium
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .failed(reason: "Noise reduction could not start", active: .standard))
        try #require(r.io.offers.count == 1)
        #expect(fake(r.io.offers[0]).destroyed.load(ordering: .relaxed) == 0)
    }

    /// Choosing the same model again retries after a failure, and does nothing otherwise.
    @Test func sameModelRetriesAfterFailure() async {
        let factory = FakeFactory(failing: true)
        let r = Rig(nrFactory: factory)
        await r.startRunning()
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .failed(reason: "Noise reduction could not start", active: nil))
        factory.failing.store(false, ordering: .relaxed)
        r.engine.nrModel = .standard
        #expect(r.engine.nrStatus == .loading(.standard))
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .ready(.standard))
        #expect(r.io.offers.map { fake($0).model } == [.standard])
        r.engine.nrModel = .standard
        await r.engine.nrSettled()
        #expect(r.engine.nrStatus == .ready(.standard))
        #expect(r.io.offers.count == 1)
    }

    @Test func retiredEnginesAreFreed() async {
        let r = Rig(nrFactory: FakeFactory())
        let old = FakeNR(.standard)
        r.io.retired = [fakeEngine(old)]
        r.engine.watchdogTick()
        await r.engine.nrSettled()
        #expect(old.destroyed.load(ordering: .relaxed) == 1)
        #expect(r.io.retired.isEmpty)
    }

    /// stop() keeps the installed engine warm, and a later start() does not load another.
    @Test func stopKeepsEngineAndRestartDoesNotReload() async throws {
        let r = Rig(nrFactory: FakeFactory())
        await r.startRunning()
        await r.engine.nrSettled()
        r.engine.stop()
        await r.startRunning()
        await r.engine.nrSettled()
        try #require(r.io.offers.count == 1)
        #expect(fake(r.io.offers[0]).destroyed.load(ordering: .relaxed) == 0)
        #expect(r.engine.nrStatus == .ready(.standard))
    }

    /// Choosing a model before the first start loads only that model, once.
    @Test func modelChosenBeforeStartLoadsOnce() async {
        let r = Rig(nrFactory: FakeFactory())
        r.engine.nrModel = .premium
        await r.start()
        await r.engine.nrSettled()
        #expect(r.io.offers.map { fake($0).model } == [.premium])
        #expect(r.engine.nrStatus == .ready(.premium))
    }
}
