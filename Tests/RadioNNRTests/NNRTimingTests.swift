// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
import Foundation
import RadioDSP
import RadioNNR

/// Wall-clock bounds: run alone (`swift test --no-parallel --filter NNRTiming`), never under TSan.
@Suite(.serialized) struct NNRTiming {
    /// Seconds spent in each process call over 10 s of white noise at 0.1.
    func blockTimes(model: Int32) throws -> [Double] {
        let e = try #require(rdsp_nnr_create(model))
        defer { rdsp_nr_engine_free(e) }
        e.pointee.set_strength!(e.pointee.state, 38)
        let x = whiteNoise(amplitude: 0.1, frames: blockCount(seconds: 10), seed: 16)
        var y = [Float](repeating: 0, count: block)
        let process = e.pointee.process!
        var times = [Double]()
        times.reserveCapacity(x.count / block)
        x.withUnsafeBufferPointer { src in
            y.withUnsafeMutableBufferPointer { dst in
                for off in stride(from: 0, to: x.count, by: block) {
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    process(e.pointee.state, src.baseAddress! + off, dst.baseAddress!)
                    times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9)
                }
            }
        }
        return times
    }

    @Test func rtfFits() throws {
        let audio = Double(blockCount(seconds: 10)) / Double(RDSP_RATE)
        let standard = try blockTimes(model: RDSP_NNR_STANDARD).reduce(0, +)
        let premium = try blockTimes(model: RDSP_NNR_PREMIUM).reduce(0, +)
        print("NNR rtf: Standard \(standard / audio), Premium \(premium / audio)")
        #expect(standard <= 0.25 * audio)
        #expect(premium <= 0.35 * audio)
    }

    @Test func premiumWorstBlockFits() throws {
        let times = try blockTimes(model: RDSP_NNR_PREMIUM)
        let worst = times.max()! * 1000
        let mean = times.reduce(0, +) / Double(times.count) * 1000
        print(String(format: "NNR Premium process: max %.3f ms, mean %.3f ms over %d blocks", worst, mean, times.count))
        #expect(worst < 8)
    }
}
