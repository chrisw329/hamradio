// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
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

private func gain(_ low: Float, _ high: Float, at hz: Float) -> Float {
    var f = rdsp_bandpass()
    rdsp_bandpass_set(&f, low, high)
    rdsp_bandpass_reset(&f)
    return steadyGainDb(hz: hz) { x in runBlocks(&x) { rdsp_bandpass_process(&f, $0, $1) } }
}

private func notchGain(_ notch: Float, q: Float, at hz: Float) -> Float {
    var f = rdsp_biquad()
    rdsp_biquad_set_notch(&f, notch, q)
    rdsp_biquad_reset(&f)
    return steadyGainDb(hz: hz) { x in runBlocks(&x) { rdsp_biquad_process(&f, $0, $1) } }
}

@Suite struct BiquadTests {
    @Test func bandpassPassesMidband()  { #expect(abs(gain(300, 2700, at: 1000)) <= 1.0) }
    @Test func bandpassRejectsHum()     { #expect(gain(300, 2700, at: 100)  <= -30) }
    @Test func bandpassRejectsHiss()    { #expect(gain(300, 2700, at: 6000) <= -25) }
    @Test func notchRemovesCarrier()    { #expect(notchGain(1000, q: 30, at: 1000) <= -30) }
    @Test func notchLeavesNeighbours()  { #expect(abs(notchGain(1000, q: 30, at: 800)) <= 1.0) }
    @Test func invertedEdgesStayFinite() {
        var f = rdsp_bandpass()
        rdsp_bandpass_set(&f, 5000, 100)
        rdsp_bandpass_reset(&f)
        var x = sine(hz: 1000, amplitude: 0.5, seconds: 1)
        runBlocks(&x) { rdsp_bandpass_process(&f, $0, $1) }
        #expect(x.allSatisfy { $0.isFinite })
    }
}
