import Testing
import Foundation
import RadioDSP

private func runBlocks(_ x: inout [Float], _ body: (UnsafeMutablePointer<Float>, Int32) -> Void) {
    let n = x.count
    x.withUnsafeMutableBufferPointer { buf in
        var i = 0
        while i < n {
            let c = min(Int(RDSP_BLOCK), n - i)
            body(buf.baseAddress! + i, Int32(c))
            i += c
        }
    }
}

private func crash(_ x: [Float]) -> [Float] {
    var l = rdsp_crash_limiter()
    rdsp_crash_limiter_init(&l, 12, 1.0)
    var y = x
    runBlocks(&y) { rdsp_crash_limiter_process(&l, $0, $1) }
    return y
}

private func outLimit(_ x: [Float], ceilingDb: Float) -> [Float] {
    var l = rdsp_out_limiter()
    rdsp_out_limiter_init(&l, ceilingDb, 100)
    var y = x
    runBlocks(&y) { rdsp_out_limiter_process(&l, $0, $1) }
    return y
}

@Suite struct LimiterTests {
    @Test func crashIsClamped() {
        var x = uniformNoise(rmsDb: -30, seconds: 2, seed: 7)
        let start = 72000, end = start + 240   // 5 ms at 1.5 s
        for i in start..<end { x[i] = (i % 2 == 0) ? 1.0 : -1.0 }
        let y = crash(x)
        let peak = y[start..<end].map { abs($0) }.max()!
        print("crashIsClamped burst peak", peak)
        #expect(peak <= 0.2)
    }

    @Test func steadyToneUntouched() {
        let x = sine(hz: 1000, amplitude: pow(10, -30.0 / 20), seconds: 2)
        let y = crash(x)
        var worst: Float = 0
        for i in 24000..<x.count { worst = max(worst, abs(y[i] - x[i])) }
        print("steadyToneUntouched max diff", worst)
        #expect(worst <= 1e-6)
    }

    @Test func startsWithoutFadeIn() {
        let x = sine(hz: 1000, amplitude: pow(10, -20.0 / 20), seconds: 0.2)
        let y = crash(x)
        let d = rmsDb(y[2400..<4800]) - rmsDb(x[2400..<4800])
        print("startsWithoutFadeIn dB diff", d)
        #expect(abs(d) <= 1.0)
    }

    @Test func ceilingHolds() {
        let x = sine(hz: 1000, amplitude: 1.0, seconds: 1)
        let y = outLimit(x, ceilingDb: -1)
        let peak = y.map { abs($0) }.max()!
        print("ceilingHolds peak", peak)
        #expect(peak <= 0.8914)
    }

    @Test func quietAudioUntouched() {
        let x = sine(hz: 1000, amplitude: 0.1, seconds: 1)
        let y = outLimit(x, ceilingDb: -1)
        var worst: Float = 0
        for i in 0..<x.count { worst = max(worst, abs(y[i] - x[i])) }
        print("quietAudioUntouched max diff", worst)
        #expect(worst <= 1e-6)
    }
}
