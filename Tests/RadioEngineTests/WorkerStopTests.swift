// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
import Foundation
import Synchronization
import RadioAudioIO
import RadioDSP

/// The fake engine's gate. File-level and never freed: a hung worker keeps calling into it
/// after the test that started it has returned.
private final class HangGate: Sendable {
    let entered = Atomic<Bool>(false)
    let released = Atomic<Bool>(false)
}

private let hangGate = HangGate()

/// A malloc'd noise-reduction engine whose `process` spins until `hangGate.released` is set.
private func hangingEngine() -> UnsafeMutablePointer<rdsp_nr_engine> {
    let e = malloc(MemoryLayout<rdsp_nr_engine>.size)!.bindMemory(to: rdsp_nr_engine.self, capacity: 1)
    e.initialize(to: rdsp_nr_engine(
        state: nil,
        latency_frames: nil,
        set_strength: nil,
        process: { _, _, out in
            hangGate.entered.store(true, ordering: .releasing)
            while !hangGate.released.load(ordering: .acquiring) { usleep(1000) }
            for i in 0..<Int(RDSP_BLOCK) { out![i] = 0 }
        },
        reset: nil,
        destroy: nil
    ))
    return e
}

/// A malloc'd noise-reduction engine whose `process` busy-waits for at least 1.05 ms per block.
private func slowEngine() -> UnsafeMutablePointer<rdsp_nr_engine> {
    let e = malloc(MemoryLayout<rdsp_nr_engine>.size)!.bindMemory(to: rdsp_nr_engine.self, capacity: 1)
    e.initialize(to: rdsp_nr_engine(
        state: nil,
        latency_frames: nil,
        set_strength: nil,
        process: { _, _, out in
            let deadline = DispatchTime.now().uptimeNanoseconds + 1_050_000
            while DispatchTime.now().uptimeNanoseconds < deadline {}
            for i in 0..<Int(RDSP_BLOCK) { out![i] = 0 }
        },
        reset: nil,
        destroy: nil
    ))
    return e
}

/// Polls `condition` every millisecond for up to `timeout` seconds.
private func waitUntil(timeout: Double, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        usleep(1000)
    }
    return condition()
}

private func seconds(_ d: Duration) -> Double {
    Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
}

private let ringFrames: Int32 = 8192

/// The real `raio` worker with rings and a chain made here; no audio units are started.
@Suite(.serialized) struct WorkerStopTests {
    @Test func hungWorkerStopIsBounded() {
        // Never destroyed: the hung worker still uses the io, the chain and both rings.
        let capture = rdsp_ring_create(ringFrames)!
        let playback = rdsp_ring_create(ringFrames)!
        let chain = rdsp_chain_create()!
        var p = rdsp_params_default()
        p.nr_on = 1
        rdsp_chain_set_params(chain, &p)
        #expect(rdsp_chain_offer_nr_engine(chain, hangingEngine()) == nil)   // installed by the worker's first block
        let io = raio_create(capture, playback, chain)!
        defer { hangGate.released.store(true, ordering: .releasing) }

        #expect(raio_test_start_worker(io) == 0)
        let block = [Float](repeating: 0.1, count: Int(RDSP_BLOCK))
        #expect(rdsp_ring_write(capture, block, RDSP_BLOCK) == RDSP_BLOCK)
        let entered = waitUntil(timeout: 2) { hangGate.entered.load(ordering: .acquiring) }
        #expect(entered)
        guard entered else { return }

        let elapsed = ContinuousClock().measure { raio_stop(io) }
        #expect(seconds(elapsed) < 0.6)
        #expect(raio_is_poisoned(io) == 1)
        #expect(raio_start(io, 0, 0) == RAIO_ERR_HUNG)
    }

    @Test func normalWorkerStopsCleanly() {
        let capture = rdsp_ring_create(ringFrames)!
        let playback = rdsp_ring_create(ringFrames)!
        let chain = rdsp_chain_create()!
        defer {
            rdsp_chain_destroy(chain)
            rdsp_ring_destroy(capture)
            rdsp_ring_destroy(playback)
        }
        let io = raio_create(capture, playback, chain)!

        #expect(raio_test_start_worker(io) == 0)
        let audio = [Float](repeating: 0.1, count: 1024)
        #expect(rdsp_ring_write(capture, audio, 1024) == 1024)
        #expect(waitUntil(timeout: 2) { raio_blocks_processed(io) >= 4 })

        let elapsed = ContinuousClock().measure { raio_stop(io) }
        #expect(seconds(elapsed) < 0.3)
        #expect(raio_is_poisoned(io) == 0)
        raio_destroy(io)
    }

    @Test func blockTimesAreReported() {
        let capture = rdsp_ring_create(ringFrames)!
        let playback = rdsp_ring_create(ringFrames)!
        let chain = rdsp_chain_create()!
        defer {
            rdsp_chain_destroy(chain)
            rdsp_ring_destroy(capture)
            rdsp_ring_destroy(playback)
        }
        var p = rdsp_params_default()
        p.nr_on = 1
        rdsp_chain_set_params(chain, &p)
        #expect(rdsp_chain_offer_nr_engine(chain, slowEngine()) == nil)
        let io = raio_create(capture, playback, chain)!
        defer { raio_destroy(io) }

        #expect(raio_test_start_worker(io) == 0)
        // 2560 frames, one block at a time: written at once they would exceed the worker's
        // 2048-frame capture backlog limit and be dropped.
        let block = [Float](repeating: 0.1, count: Int(RDSP_BLOCK))
        for n in 1...10 {
            #expect(rdsp_ring_write(capture, block, RDSP_BLOCK) == RDSP_BLOCK)
            #expect(waitUntil(timeout: 2) { raio_blocks_processed(io) >= UInt64(n) })
        }

        var maxUs: Int32 = -1, meanUs: Int32 = -1
        raio_block_time_us(io, &maxUs, &meanUs)
        #expect(maxUs >= 900)
        #expect(meanUs >= 900)
        raio_block_time_us(io, &maxUs, &meanUs)
        #expect(maxUs == 0)
        raio_stop(io)
    }
}
