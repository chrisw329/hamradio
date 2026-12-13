// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
import Foundation
import Synchronization
import RadioDSP

// MARK: - Fake engines

/// Per-engine state for the fake noise-reduction engine (no globals: tests run in parallel).
/// Owned by the test, so its counters can still be read after the engine itself is freed.
struct FakeEngineState {
    var latency: Int32 = 512
    var passThrough = false          // process copies in to out; otherwise it outputs zeros
    var oneBlockLate = false         // process outputs the previous input block; reset clears it
    var held = [Float](repeating: 0, count: Int(RDSP_BLOCK))
    var latencyCalls = 0
    var lastStrength: Float = -1
    var strengthCalls = 0
    var strengthLog: UnsafeMutableBufferPointer<Float>? = nil   // set_strength values, while there is room
    var processCalls = 0
    var resetCalls = 0
    var destroyCalls = 0
    var destroyThread: UInt = 0      // pthread_self of the last destroy
}

func newFakeState(_ edit: (inout FakeEngineState) -> Void = { _ in }) -> UnsafeMutablePointer<FakeEngineState> {
    var s = FakeEngineState()
    edit(&s)
    let p = UnsafeMutablePointer<FakeEngineState>.allocate(capacity: 1)
    p.initialize(to: s)
    return p
}

func freeFakeState(_ p: UnsafeMutablePointer<FakeEngineState>) {
    p.deinitialize(count: 1)
    p.deallocate()
}

private func fake(_ st: UnsafeMutableRawPointer?) -> UnsafeMutablePointer<FakeEngineState> {
    st!.assumingMemoryBound(to: FakeEngineState.self)
}

/// A malloc'd engine over `s` (rdsp_nr_engine_free calls free). Offering it hands it to the chain.
func newFakeEngine(_ s: UnsafeMutablePointer<FakeEngineState>) -> UnsafeMutablePointer<rdsp_nr_engine> {
    let e = malloc(MemoryLayout<rdsp_nr_engine>.size)!.bindMemory(to: rdsp_nr_engine.self, capacity: 1)
    e.initialize(to: rdsp_nr_engine(
        state: UnsafeMutableRawPointer(s),
        latency_frames: { st in
            let f = fake(st)
            f.pointee.latencyCalls += 1
            return f.pointee.latency
        },
        set_strength: { st, v in
            let f = fake(st)
            if let log = f.pointee.strengthLog, f.pointee.strengthCalls < log.count {
                log[f.pointee.strengthCalls] = v
            }
            f.pointee.lastStrength = v
            f.pointee.strengthCalls += 1
        },
        process: { st, inp, out in
            let f = fake(st)
            f.pointee.processCalls += 1
            for i in 0..<Int(RDSP_BLOCK) {
                if f.pointee.oneBlockLate {
                    out![i] = f.pointee.held[i]
                    f.pointee.held[i] = inp![i]
                } else {
                    out![i] = f.pointee.passThrough ? inp![i] : 0
                }
            }
        },
        reset: { st in
            let f = fake(st)
            f.pointee.resetCalls += 1
            for i in 0..<Int(RDSP_BLOCK) { f.pointee.held[i] = 0 }
        },
        destroy: { st in
            let f = fake(st)
            f.pointee.destroyCalls += 1
            f.pointee.destroyThread = UInt(bitPattern: pthread_self())
        }
    ))
    return e
}

// MARK: - Helpers

private let blockLen = Int(RDSP_BLOCK)

/// Processes one block of `value` and returns the output.
@discardableResult
private func oneBlock(_ c: OpaquePointer, _ value: Float = 0) -> [Float] {
    let x = [Float](repeating: value, count: blockLen)
    var y = [Float](repeating: 0, count: blockLen)
    rdsp_chain_process(c, x, &y)
    return y
}

private func setParams(_ c: OpaquePointer, _ edit: (inout rdsp_params) -> Void) {
    var p = rdsp_params_default()
    edit(&p)
    rdsp_chain_set_params(c, &p)
}

/// Offers `e` into an empty pending slot and runs one block, which installs it.
private func install(_ c: OpaquePointer, _ e: UnsafeMutablePointer<rdsp_nr_engine>) {
    #expect(rdsp_chain_offer_nr_engine(c, e) == nil)
    oneBlock(c)
}

/// Runs `x` (a whole number of blocks) block by block; `before(k)` runs before block k.
private func runBlocks(_ c: OpaquePointer, _ x: [Float], before: (Int) -> Void) -> [Float] {
    precondition(x.count % blockLen == 0)
    var out = [Float](repeating: 0, count: x.count)
    x.withUnsafeBufferPointer { i in
        out.withUnsafeMutableBufferPointer { o in
            for k in 0..<(x.count / blockLen) {
                before(k)
                rdsp_chain_process(c, i.baseAddress! + k * blockLen, o.baseAddress! + k * blockLen)
            }
        }
    }
    return out
}

/// A 200 Hz sine at 0.5 starting at phase 0, `blocks` blocks long.
private func sine200(blocks: Int) -> [Float] {
    (0..<(blocks * blockLen)).map { Float(0.5 * sin(2.0 * Double.pi * 200.0 * Double($0) / 48000.0)) }
}

private func maxStep(_ y: [Float]) -> Float {
    var worst: Float = 0
    for i in 1..<y.count { worst = max(worst, abs(y[i] - y[i - 1])) }
    return worst
}

/// All stages off except noise reduction, gains 0 dB.
private func nrOnly(_ p: inout rdsp_params) {
    p.crash_limiter_on = 0; p.bandpass_on = 0; p.notch_on = 0
    p.input_gain_db = 0; p.output_gain_db = 0
}

private struct Shared: @unchecked Sendable {
    let chain: OpaquePointer
    let engines: [UnsafeMutablePointer<rdsp_nr_engine>]
}

private final class Gate: Sendable {
    let ready = Atomic<Int>(0)
    let writersDone = Atomic<Int>(0)
    let workerThread = Atomic<UInt>(0)
    let blocks = Atomic<Int>(0)
    let workerDone = Atomic<Bool>(false)
    func arrive(_ n: Int) {
        ready.add(1, ordering: .sequentiallyConsistent)
        while ready.load(ordering: .sequentiallyConsistent) < n {}
    }
}

// MARK: - Tests

@Suite struct ChainEngineTests {
    @Test func offeredEngineInstallsOnNextBlock() {
        let st = newFakeState { $0.latency = 700 }
        defer { freeFakeState(st) }
        let c = makeChain { $0.nr_on = 1 }

        #expect(rdsp_chain_offer_nr_engine(c, newFakeEngine(st)) == nil)
        #expect(st.pointee.latencyCalls == 0)            // nothing happens off the worker
        #expect(rdsp_chain_latency_frames(c) == 0)

        oneBlock(c)
        #expect(st.pointee.processCalls == 1)
        #expect(st.pointee.latencyCalls == 1)
        #expect(st.pointee.strengthCalls == 1)
        #expect(st.pointee.lastStrength == 38)
        #expect(st.pointee.resetCalls == 1)
        #expect(rdsp_chain_latency_frames(c) == 700)

        rdsp_chain_destroy(c)
        #expect(st.pointee.destroyCalls == 1)
    }

    @Test func swapRetiresOldEngine() {
        let sa = newFakeState(), sb = newFakeState()
        defer { freeFakeState(sa); freeFakeState(sb) }
        let c = makeChain { $0.nr_on = 1 }
        let a = newFakeEngine(sa), b = newFakeEngine(sb)

        install(c, a)
        #expect(rdsp_chain_offer_nr_engine(c, b) == nil)
        #expect(rdsp_chain_take_retired_nr_engine(c) == nil)   // not swapped until the next block
        oneBlock(c)
        #expect(sb.pointee.processCalls == 1)
        let retired = rdsp_chain_take_retired_nr_engine(c)
        #expect(retired == a)
        #expect(sa.pointee.destroyCalls == 0)
        #expect(rdsp_chain_take_retired_nr_engine(c) == nil)
        rdsp_nr_engine_free(retired)
        #expect(sa.pointee.destroyCalls == 1)

        rdsp_chain_destroy(c)
        #expect(sa.pointee.destroyCalls == 1)
        #expect(sb.pointee.destroyCalls == 1)
    }

    @Test func pendingWaitsWhileRetiredUntaken() {
        let sa = newFakeState(), sb = newFakeState(), sc = newFakeState()
        defer { freeFakeState(sa); freeFakeState(sb); freeFakeState(sc) }
        let c = makeChain { $0.nr_on = 1 }
        let a = newFakeEngine(sa), b = newFakeEngine(sb), e3 = newFakeEngine(sc)

        install(c, a)
        #expect(rdsp_chain_offer_nr_engine(c, b) == nil)
        oneBlock(c)                                             // a retired, b installed
        #expect(rdsp_chain_offer_nr_engine(c, e3) == nil)
        oneBlock(c)
        #expect(sb.pointee.processCalls == 2)                   // b still runs
        #expect(sc.pointee.processCalls == 0)
        #expect(sc.pointee.latencyCalls == 0)

        let r1 = rdsp_chain_take_retired_nr_engine(c)
        #expect(r1 == a)
        rdsp_nr_engine_free(r1)
        oneBlock(c)                                             // now c is installed
        #expect(sc.pointee.processCalls == 1)
        #expect(sb.pointee.processCalls == 3)                   // outgoing b runs the swap block too
        let r2 = rdsp_chain_take_retired_nr_engine(c)
        #expect(r2 == b)
        rdsp_nr_engine_free(r2)

        rdsp_chain_destroy(c)
        #expect(sa.pointee.destroyCalls == 1)
        #expect(sb.pointee.destroyCalls == 1)
        #expect(sc.pointee.destroyCalls == 1)
    }

    @Test func offerDisplacesUntakenPending() {
        let sa = newFakeState(), sb = newFakeState()
        defer { freeFakeState(sa); freeFakeState(sb) }
        let c = makeChain { $0.nr_on = 1 }
        let a = newFakeEngine(sa), b = newFakeEngine(sb)

        #expect(rdsp_chain_offer_nr_engine(c, a) == nil)
        let displaced = rdsp_chain_offer_nr_engine(c, b)
        #expect(displaced == a)
        rdsp_nr_engine_free(displaced)
        #expect(sa.pointee.processCalls == 0)
        #expect(sa.pointee.latencyCalls == 0)

        rdsp_chain_destroy(c)                                   // frees the pending b
        #expect(sa.pointee.destroyCalls == 1)
        #expect(sb.pointee.destroyCalls == 1)
    }

    @Test func reofferingInstalledEngineIsIgnored() {
        let sa = newFakeState()
        defer { freeFakeState(sa) }
        let c = makeChain { $0.nr_on = 1 }
        let a = newFakeEngine(sa)

        install(c, a)
        #expect(rdsp_chain_offer_nr_engine(c, a) == nil)
        oneBlock(c)
        #expect(rdsp_chain_take_retired_nr_engine(c) == nil)
        #expect(sa.pointee.processCalls == 2)
        #expect(sa.pointee.resetCalls == 1)                     // not installed a second time
        #expect(sa.pointee.destroyCalls == 0)
        rdsp_chain_destroy(c)
        #expect(sa.pointee.destroyCalls == 1)

        // The worker-side guard: the installed engine can still reach the pending
        // slot by displacing a newer offer. The worker ignores it, and destroy
        // with it still pending frees it once.
        for processFirst in [true, false] {
            let s2 = newFakeState(), sf = newFakeState()
            defer { freeFakeState(s2); freeFakeState(sf) }
            let c2 = makeChain { $0.nr_on = 1 }
            let e2 = newFakeEngine(s2)
            install(c2, e2)
            #expect(rdsp_chain_offer_nr_engine(c2, newFakeEngine(sf)) == nil)
            let displaced = rdsp_chain_offer_nr_engine(c2, e2)
            #expect(displaced != nil && displaced != e2)
            rdsp_nr_engine_free(displaced)
            #expect(sf.pointee.destroyCalls == 1)
            if processFirst {
                oneBlock(c2)
                #expect(rdsp_chain_take_retired_nr_engine(c2) == nil)
                #expect(s2.pointee.processCalls == 2)
                #expect(s2.pointee.resetCalls == 1)
            }
            rdsp_chain_destroy(c2)
            #expect(s2.pointee.destroyCalls == 1)
        }
    }

    @Test func reofferThenOfferDoesNotDisplaceInstalled() {
        let sa = newFakeState(), sb = newFakeState()
        defer { freeFakeState(sa); freeFakeState(sb) }
        let c = makeChain { $0.nr_on = 1 }
        let a = newFakeEngine(sa), b = newFakeEngine(sb)

        install(c, a)
        #expect(rdsp_chain_offer_nr_engine(c, a) == nil)
        #expect(rdsp_chain_offer_nr_engine(c, b) == nil)        // nothing displaced: a was never pending again
        oneBlock(c)
        #expect(sb.pointee.processCalls == 1)                   // b installed
        let retired = rdsp_chain_take_retired_nr_engine(c)
        #expect(retired == a)
        #expect(sa.pointee.destroyCalls == 0)
        rdsp_nr_engine_free(retired)
        #expect(sa.pointee.destroyCalls == 1)

        rdsp_chain_destroy(c)
        #expect(sa.pointee.destroyCalls == 1)
        #expect(sb.pointee.destroyCalls == 1)
    }

    @Test func rapidOffersFreeEveryEngineOnce() {
        let count = 200
        let states = (0..<count).map { k in newFakeState { $0.latency = Int32(k * 7) } }
        defer { states.forEach(freeFakeState) }
        let sh = Shared(chain: makeChain { $0.nr_on = 1 }, engines: states.map(newFakeEngine))
        let gate = Gate()
        let group = DispatchGroup()

        group.enter()
        Thread {
            gate.arrive(2)
            for (k, e) in sh.engines.enumerated() {
                rdsp_nr_engine_free(rdsp_chain_offer_nr_engine(sh.chain, e))
                rdsp_nr_engine_free(rdsp_chain_take_retired_nr_engine(sh.chain))
                // Every other offer, let the worker get to it, so swaps and displacements both happen.
                if k % 2 == 0 {
                    let seen = gate.blocks.load(ordering: .sequentiallyConsistent)
                    while gate.blocks.load(ordering: .sequentiallyConsistent) < seen + 2
                            && !gate.workerDone.load(ordering: .sequentiallyConsistent) {}
                }
            }
            group.leave()
        }.start()

        group.enter()
        Thread {
            gate.workerThread.store(UInt(bitPattern: pthread_self()), ordering: .sequentiallyConsistent)
            let x = [Float](repeating: 0.1, count: blockLen)
            var y = [Float](repeating: 0, count: blockLen)
            gate.arrive(2)
            for _ in 0..<2000 {
                rdsp_chain_process(sh.chain, x, &y)
                gate.blocks.add(1, ordering: .sequentiallyConsistent)
            }
            gate.workerDone.store(true, ordering: .sequentiallyConsistent)
            group.leave()
        }.start()

        group.wait()
        rdsp_chain_destroy(sh.chain)
        let worker = gate.workerThread.load(ordering: .sequentiallyConsistent)
        let destroyed = states.reduce(0) { $0 + $1.pointee.destroyCalls }
        let onWorker = states.filter { $0.pointee.destroyThread == worker }.count
        let ran = states.filter { $0.pointee.processCalls > 0 }.count
        #expect(ran > 1)
        #expect(destroyed == count)
        #expect(states.allSatisfy { $0.pointee.destroyCalls == 1 })
        #expect(onWorker == 0)
    }

    @Test func setStrengthCalledOnChange() {
        let st = newFakeState()
        defer { freeFakeState(st) }
        let c = makeChain { $0.nr_on = 1 }
        defer { rdsp_chain_destroy(c) }
        install(c, newFakeEngine(st))
        #expect(st.pointee.strengthCalls == 1)                  // on install

        setParams(c) { $0.nr_on = 1; $0.nr_strength = 70 }
        oneBlock(c)
        #expect(st.pointee.strengthCalls == 2)
        #expect(st.pointee.lastStrength == 70)

        setParams(c) { $0.nr_on = 1; $0.nr_strength = 70; $0.output_gain_db = -6; $0.notch_on = 1 }
        oneBlock(c)
        #expect(st.pointee.strengthCalls == 2)
    }

    @Test func resetOnReEnable() {
        let st = newFakeState()
        defer { freeFakeState(st) }
        let c = makeChain { $0.nr_on = 1 }
        defer { rdsp_chain_destroy(c) }
        install(c, newFakeEngine(st))
        #expect(st.pointee.resetCalls == 1)                     // on install

        setParams(c) { $0.nr_on = 0 }
        oneBlock(c)
        #expect(st.pointee.resetCalls == 1)
        setParams(c) { $0.nr_on = 1 }
        oneBlock(c)
        #expect(st.pointee.resetCalls == 2)
    }

    @Test func compareDelayAcrossWrap() {
        let st = newFakeState { $0.latency = 2456 }
        defer { freeFakeState(st) }
        let c = makeChain { $0.nr_on = 1; $0.compare = 1 }
        defer { rdsp_chain_destroy(c) }
        #expect(rdsp_chain_offer_nr_engine(c, newFakeEngine(st)) == nil)   // installed by block 0

        let x = uniformNoise(rmsDb: -12, seconds: 2.2, seed: 21)   // > 2 x (RDSP_MAX_DELAY + block)
        #expect(x.map { abs($0) }.max()! <= 0.5)
        let y = run(c, x)
        #expect(rdsp_chain_latency_frames(c) == 2456)
        var mismatches = 0
        for i in 0..<y.count where y[i] != (i >= 2456 ? x[i - 2456] : 0) { mismatches += 1 }
        #expect(mismatches == 0)
    }

    @Test func multiWriterParams() {
        let st = newFakeState()
        defer { freeFakeState(st) }
        let sh = Shared(chain: makeChain { $0.nr_on = 1 }, engines: [])
        defer { rdsp_chain_destroy(sh.chain) }
        install(sh.chain, newFakeEngine(st))

        let cap = 1 << 17
        let log = UnsafeMutableBufferPointer<Float>.allocate(capacity: cap)
        defer { log.deallocate() }
        st.pointee.strengthLog = log
        st.pointee.strengthCalls = 0
        let writers = 4
        let gate = Gate()
        let group = DispatchGroup()

        for k in 0..<writers {
            group.enter()
            Thread {
                gate.arrive(writers + 1)
                for _ in 0..<10_000 {
                    var p = rdsp_params_default()
                    p.nr_on = 1
                    p.nr_strength = Float(k * 10 + 1)
                    rdsp_chain_set_params(sh.chain, &p)
                }
                gate.writersDone.add(1, ordering: .sequentiallyConsistent)
                group.leave()
            }.start()
        }

        group.enter()
        Thread {
            let x = [Float](repeating: 0.1, count: blockLen)
            var y = [Float](repeating: 0, count: blockLen)
            gate.arrive(writers + 1)
            var blocks = 0
            while blocks < cap - 1 && gate.writersDone.load(ordering: .sequentiallyConsistent) < writers {
                rdsp_chain_process(sh.chain, x, &y)
                blocks += 1
            }
            group.leave()
        }.start()
        group.wait()

        let calls = st.pointee.strengthCalls
        #expect(calls <= cap)
        let allowed: Set<Float> = Set((0..<writers).map { Float($0 * 10 + 1) })
        var foreign = 0
        for i in 0..<min(calls, cap) where !allowed.contains(log[i]) { foreign += 1 }
        #expect(foreign == 0)

        setParams(sh.chain) { $0.nr_on = 1; $0.nr_strength = 77 }
        oneBlock(sh.chain)
        #expect(st.pointee.lastStrength == 77)
    }

    @Test func nrToggleHasNoStep() {
        let st = newFakeState { $0.latency = 0 }                 // outputs zeros
        defer { freeFakeState(st) }
        let c = makeChain { nrOnly(&$0); $0.nr_on = 0 }
        defer { rdsp_chain_destroy(c) }
        #expect(rdsp_chain_offer_nr_engine(c, newFakeEngine(st)) == nil)

        let x = sine200(blocks: 160)
        let y = runBlocks(c, x) { k in
            if k == 40 { setParams(c) { nrOnly(&$0); $0.nr_on = 1 } }
            if k == 100 { setParams(c) { nrOnly(&$0); $0.nr_on = 0 } }
        }
        let step = maxStep(y)
        #expect(step < 0.02)
        #expect(Array(y[(41 * blockLen)..<(100 * blockLen)]).allSatisfy { $0 == 0 })   // NR really on
        #expect(Array(y[(101 * blockLen)...]) == Array(x[(101 * blockLen)...]))       // and off again
    }

    @Test func engineSwapWhileOnHasNoStep() {
        let sa = newFakeState { $0.latency = 0; $0.passThrough = true }
        let sb = newFakeState { $0.latency = 0 }                 // outputs zeros
        defer { freeFakeState(sa); freeFakeState(sb) }
        let c = makeChain { nrOnly(&$0); $0.nr_on = 1 }
        defer { rdsp_chain_destroy(c) }
        let a = newFakeEngine(sa)
        #expect(rdsp_chain_offer_nr_engine(c, a) == nil)

        let x = sine200(blocks: 120)
        // Block 64 starts near the sine's peak, where a hard switch would step by ~0.5.
        let y = runBlocks(c, x) { k in
            if k == 64 { #expect(rdsp_chain_offer_nr_engine(c, newFakeEngine(sb)) == nil) }
        }
        let step = maxStep(y)
        #expect(step < 0.02)
        #expect(sa.pointee.processCalls == 65)                   // the outgoing engine ran the swap block
        #expect(Array(y[(10 * blockLen)..<(64 * blockLen)]) == Array(x[(10 * blockLen)..<(64 * blockLen)]))
        #expect(Array(y[(65 * blockLen)...]).allSatisfy { $0 == 0 })
        let retired = rdsp_chain_take_retired_nr_engine(c)
        #expect(retired == a)
        rdsp_nr_engine_free(retired)
    }

    @Test func compareToggleHasNoStep() {
        let x = sine200(blocks: 120)
        let delayed = [Float](repeating: 0, count: 2456) + x

        // Toggle compare with NR on.
        do {
            let st = newFakeState { $0.latency = 2456; $0.passThrough = true }
            defer { freeFakeState(st) }
            let c = makeChain { nrOnly(&$0); $0.nr_on = 1 }
            defer { rdsp_chain_destroy(c) }
            #expect(rdsp_chain_offer_nr_engine(c, newFakeEngine(st)) == nil)
            let y = runBlocks(c, x) { k in
                if k == 40 { setParams(c) { nrOnly(&$0); $0.nr_on = 1; $0.compare = 1 } }
                if k == 80 { setParams(c) { nrOnly(&$0); $0.nr_on = 1; $0.compare = 0 } }
            }
            let step = maxStep(y)
            #expect(step < 0.02)
            #expect(Array(y[(41 * blockLen)..<(80 * blockLen)]) == Array(delayed[(41 * blockLen)..<(80 * blockLen)]))
        }

        // Toggle NR while compare is held (the compare delay changes 2456 -> 0 -> 2456).
        do {
            let st = newFakeState { $0.latency = 2456; $0.passThrough = true }
            defer { freeFakeState(st) }
            let c = makeChain { nrOnly(&$0); $0.nr_on = 1; $0.compare = 1 }
            defer { rdsp_chain_destroy(c) }
            #expect(rdsp_chain_offer_nr_engine(c, newFakeEngine(st)) == nil)
            let y = runBlocks(c, x) { k in
                if k == 40 { setParams(c) { nrOnly(&$0); $0.nr_on = 0; $0.compare = 1 } }
                if k == 80 { setParams(c) { nrOnly(&$0); $0.nr_on = 1; $0.compare = 1 } }
            }
            let step = maxStep(y)
            #expect(step < 0.02)
            #expect(Array(y[(41 * blockLen)..<(80 * blockLen)]) == Array(x[(41 * blockLen)..<(80 * blockLen)]))
        }
    }

    @Test func resetDuringSwapPlaysNoOldAudio() {
        // A holds a block of audio; the worker stops on the NR path, B is offered
        // and the restart resets the chain: the first block must not fade from A.
        let sa = newFakeState { $0.latency = 256; $0.oneBlockLate = true }
        let sb = newFakeState { $0.latency = 256; $0.oneBlockLate = true }
        defer { freeFakeState(sa); freeFakeState(sb) }
        let c = makeChain { nrOnly(&$0); $0.nr_on = 1 }
        defer { rdsp_chain_destroy(c) }
        let a = newFakeEngine(sa)
        #expect(rdsp_chain_offer_nr_engine(c, a) == nil)

        let warm = runBlocks(c, sine200(blocks: 20)) { _ in }
        #expect(warm[(19 * blockLen)...].contains { $0 != 0 })    // A was passing audio
        rdsp_chain_reset_audio(c)
        #expect(rdsp_chain_offer_nr_engine(c, newFakeEngine(sb)) == nil)
        let y = oneBlock(c)
        #expect(y.allSatisfy { $0 == 0 })
        #expect(sb.pointee.processCalls == 1)                      // B installed
        let retired = rdsp_chain_take_retired_nr_engine(c)
        #expect(retired == a)
        rdsp_nr_engine_free(retired)
    }

    @Test func resetAudioClearsHistory() {
        let st = newFakeState { $0.latency = 2456 }
        defer { freeFakeState(st) }
        let c = makeChain { $0.nr_on = 1; $0.compare = 1 }
        defer { rdsp_chain_destroy(c) }
        #expect(rdsp_chain_offer_nr_engine(c, newFakeEngine(st)) == nil)

        let warm = run(c, sine(hz: 1000, amplitude: 0.5, seconds: 1))
        #expect(rmsDb(warm[24000...]) > -10)                     // compare path carries audio
        let resets = st.pointee.resetCalls
        rdsp_chain_reset_audio(c)
        let y = run(c, [Float](repeating: 0, count: 10 * blockLen))
        #expect(Array(y[0..<2456]).allSatisfy { $0 == 0 })
        #expect(st.pointee.resetCalls == resets + 1)
    }
}
