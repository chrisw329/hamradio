import Testing
import Foundation
import Synchronization
import RadioDSP

/// Runs `x` through `chain` in RDSP_BLOCK blocks. The input is zero-padded to a
/// whole number of blocks and the output truncated back to `x.count`.
private func run(_ chain: OpaquePointer, _ x: [Float]) -> [Float] {
    let block = Int(RDSP_BLOCK)
    let padded = (x.count + block - 1) / block * block
    var inp = x + [Float](repeating: 0, count: padded - x.count)
    var out = [Float](repeating: 0, count: padded)
    inp.withUnsafeMutableBufferPointer { i in
        out.withUnsafeMutableBufferPointer { o in
            var k = 0
            while k < padded {
                rdsp_chain_process(chain, i.baseAddress! + k, o.baseAddress! + k)
                k += block
            }
        }
    }
    return Array(out[0..<x.count])
}

private func makeChain(_ edit: (inout rdsp_params) -> Void = { _ in }) -> OpaquePointer {
    let c = rdsp_chain_create()!
    var p = rdsp_params_default()
    edit(&p)
    rdsp_chain_set_params(c, &p)
    return c
}

/// Per-test state for the fake noise-reduction engine (no globals: tests run in parallel).
private struct FakeEngineState {
    var latency: Int32 = 512
    var lastStrength: Float = -1
    var strengthCalls = 0
    var processCalls = 0
    var resetCalls = 0
    var destroyCalls = 0
}

private func fakeEngine(_ s: UnsafeMutablePointer<FakeEngineState>) -> rdsp_nr_engine {
    rdsp_nr_engine(
        state: UnsafeMutableRawPointer(s),
        latency_frames: { st in st!.assumingMemoryBound(to: FakeEngineState.self).pointee.latency },
        set_strength: { st, v in
            let f = st!.assumingMemoryBound(to: FakeEngineState.self)
            f.pointee.lastStrength = v
            f.pointee.strengthCalls += 1
        },
        process: { st, _, out in
            st!.assumingMemoryBound(to: FakeEngineState.self).pointee.processCalls += 1
            for i in 0..<Int(RDSP_BLOCK) { out![i] = 0 }
        },
        reset: { st in st!.assumingMemoryBound(to: FakeEngineState.self).pointee.resetCalls += 1 },
        destroy: { st in st!.assumingMemoryBound(to: FakeEngineState.self).pointee.destroyCalls += 1 }
    )
}

private struct ChainBox: @unchecked Sendable { let c: OpaquePointer }

private final class CrossThreadState: Sendable {
    let ready = Atomic<Int>(0)
    let allFinite = Atomic<Bool>(true)
}

@Suite struct ChainTests {
    @Test func compareIsBitExactWithNoEngine() {
        let c = makeChain { $0.compare = 1 }
        defer { rdsp_chain_destroy(c) }
        let x = uniformNoise(rmsDb: -12, seconds: 0.5, seed: 11)   // peak ~0.43
        #expect(x.map { abs($0) }.max()! <= 0.5)
        let y = run(c, x)
        #expect(y == x)
        #expect(rdsp_chain_latency_frames(c) == 0)
    }

    @Test func allStagesOffIsTransparent() {
        let c = makeChain {
            $0.crash_limiter_on = 0; $0.bandpass_on = 0; $0.notch_on = 0; $0.nr_on = 0
            $0.input_gain_db = 0; $0.output_gain_db = 0
        }
        defer { rdsp_chain_destroy(c) }
        let x = sine(hz: 1000, amplitude: 0.5, seconds: 0.5)
        let y = run(c, x)
        var worst: Float = 0
        for i in 0..<x.count { worst = max(worst, abs(y[i] - x[i])) }
        print("allStagesOffIsTransparent max diff", worst)
        #expect(worst <= 1e-6)
        #expect(y == x)
    }

    @Test func defaultsFilter() {
        func gain(_ hz: Float) -> Float {
            let c = makeChain()
            defer { rdsp_chain_destroy(c) }
            return steadyGainDb(hz: hz) { $0 = run(c, $0) }
        }
        let g1k = gain(1000), g100 = gain(100)
        print("defaultsFilter 1 kHz", g1k, "100 Hz", g100)
        #expect(abs(g1k) <= 1.5)
        #expect(g100 <= -30)
    }

    @Test func outputGainApplies() {
        let ref = makeChain()
        let low = makeChain { $0.output_gain_db = -6 }
        defer { rdsp_chain_destroy(ref); rdsp_chain_destroy(low) }
        let x = sine(hz: 1000, amplitude: 0.5, seconds: 1)
        let a = run(ref, x), b = run(low, x)
        let ratio = pow(10, (rmsDb(b[24000...]) - rmsDb(a[24000...])) / 20)
        print("outputGainApplies ratio", ratio)
        #expect(abs(ratio - 0.501) <= 0.01)
    }

    @Test func nanInputProducesSilence() {
        let c = makeChain()
        defer { rdsp_chain_destroy(c) }
        var bad = [Float](repeating: 0, count: Int(RDSP_BLOCK))
        for i in 0..<bad.count {
            switch i % 4 {
            case 0: bad[i] = .nan
            case 1: bad[i] = .infinity
            case 2: bad[i] = -.infinity
            default: bad[i] = .signalingNaN
            }
        }
        let y = run(c, bad)
        #expect(y.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(y.allSatisfy { $0 == 0 })   // all-non-finite input is silence
        // Mixed block, then normal audio: the chain is not poisoned.
        var mixed = sine(hz: 1000, amplitude: 0.5, seconds: 0.1)
        for i in stride(from: 0, to: mixed.count, by: 7) { mixed[i] = (i % 2 == 0) ? .nan : .infinity }
        let z = run(c, mixed + sine(hz: 1000, amplitude: 0.5, seconds: 0.2))
        #expect(z.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(rmsDb(z[(z.count - 4800)...]) > -10)   // still passing audio
    }

    @Test func compareMatchesEngineDelay() {
        let st = UnsafeMutablePointer<FakeEngineState>.allocate(capacity: 1)
        st.initialize(to: FakeEngineState())
        defer { st.deallocate() }

        let c = makeChain { $0.nr_on = 1; $0.compare = 1 }
        var e = fakeEngine(st)
        rdsp_chain_set_nr_engine(c, &e)
        #expect(st.pointee.strengthCalls == 1)       // once on install
        #expect(st.pointee.lastStrength == 38)

        var x = [Float](repeating: 0, count: 1024)
        x[0] = 0.5
        let y = run(c, x)
        #expect(rdsp_chain_latency_frames(c) == 512)
        #expect(y[512] == 0.5)
        for i in 0..<y.count where i != 512 { #expect(y[i] == 0) }
        #expect(st.pointee.processCalls == 4)        // processed path keeps running in compare

        rdsp_chain_destroy(c)
        #expect(st.pointee.destroyCalls == 1)
    }

    @Test func nrOnWithoutEngineIsOff() {
        let off = makeChain()
        let on = makeChain { $0.nr_on = 1 }
        defer { rdsp_chain_destroy(off); rdsp_chain_destroy(on) }
        let x = gaussianNoise(rmsDb: -20, seconds: 0.5, seed: 3)
        #expect(run(on, x) == run(off, x))
        #expect(rdsp_chain_latency_frames(on) == 0)
    }

    @Test func paramsCrossThreads() {
        let box = ChainBox(c: rdsp_chain_create()!)
        defer { rdsp_chain_destroy(box.c) }
        let sh = CrossThreadState()
        let group = DispatchGroup()
        // Dedicated threads with a start gate, so the two loops really overlap
        // (two GCD blocks could otherwise run one after the other on one thread).
        func gate() {
            sh.ready.add(1, ordering: .sequentiallyConsistent)
            while sh.ready.load(ordering: .sequentiallyConsistent) < 2 {}
        }

        group.enter()
        Thread {
            gate()
            for i in 0..<10_000 {
                var p = rdsp_params_default()
                p.input_gain_db = Float(i % 49) - 24
                p.crash_limiter_on = Int32(i & 1)
                p.bandpass_on = Int32((i >> 1) & 1)
                p.bandpass_low_hz = 100 + Float(i % 500)
                p.bandpass_high_hz = 2000 + Float(i % 3000)
                p.notch_on = Int32((i >> 2) & 1)
                p.notch_hz = 300 + Float(i % 2500)
                p.nr_on = Int32((i >> 3) & 1)
                p.nr_strength = Float(i % 101)
                p.output_gain_db = Float(i % 73) - 60
                p.compare = Int32((i >> 4) & 1)
                rdsp_chain_set_params(box.c, &p)
            }
            group.leave()
        }.start()

        group.enter()
        Thread {
            let x = gaussianNoise(rmsDb: -20, seconds: 0.1, seed: 5)
            var out = [Float](repeating: 0, count: Int(RDSP_BLOCK))
            var finite = true
            gate()
            x.withUnsafeBufferPointer { xin in
                out.withUnsafeMutableBufferPointer { o in
                    for b in 0..<2000 {
                        let off = (b * Int(RDSP_BLOCK)) % (xin.count - Int(RDSP_BLOCK))
                        rdsp_chain_process(box.c, xin.baseAddress! + off, o.baseAddress!)
                        for v in o where !v.isFinite || abs(v) > 1 { finite = false }
                    }
                }
            }
            sh.allFinite.store(finite, ordering: .sequentiallyConsistent)
            group.leave()
        }.start()

        group.wait()
        let finite = sh.allFinite.load(ordering: .sequentiallyConsistent)
        #expect(finite)
    }
}
