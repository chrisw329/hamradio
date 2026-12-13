// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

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
    rdsp_crash_limiter_init(&l, 12)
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
        var x = gaussianNoise(rmsDb: -30, seconds: 2, seed: 7)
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

    /// Milliseconds after `step` of the last sample where out != in (0 if none).
    private func lastAlteredMs(_ x: [Float], _ y: [Float], after step: Int) -> Double {
        var last = -1
        for i in step..<x.count where y[i] != x[i] { last = i }
        return last < 0 ? 0 : Double(last - step) / 48.0
    }

    @Test func keyUpIsNotMangled() {
        let step = 48000
        let sineRms = Float(pow(10.0, -10.0 / 20.0))
        let tone = sine(hz: 1000, amplitude: sineRms * Float(2.0).squareRoot(), seconds: 1)
        let x = gaussianNoise(rmsDb: -40, seconds: 1, seed: 11) + tone
        let y = crash(x)
        let ms = lastAlteredMs(x, y, after: step)
        print("keyUpIsNotMangled last altered ms after step", ms)
        #expect(ms <= 60)
    }

    @Test func recoversAfterSilence() {
        let step = 4800
        let amp = Float(pow(10.0, -23.0 / 20.0)) * Float(2.0).squareRoot()
        let x = [Float](repeating: 0, count: step) + sine(hz: 1000, amplitude: amp, seconds: 1)
        let y = crash(x)
        let ms = lastAlteredMs(x, y, after: step)
        print("recoversAfterSilence last altered ms after onset", ms)
        #expect(ms <= 60)
    }

    @Test func outLimiterReturnsToBitExact() {
        let x = [Float(1.0)] + sine(hz: 1000, amplitude: 0.1, seconds: 3)
        let y = outLimit(x, ceilingDb: -1)
        var bad = 0
        for i in 96000..<x.count where y[i] != x[i] { bad += 1 }
        print("outLimiterReturnsToBitExact mismatches after 2 s", bad)
        #expect(bad == 0)
    }
}
