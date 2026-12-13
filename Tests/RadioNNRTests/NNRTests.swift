// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
import Foundation
import AVFoundation
import Synchronization
import RadioDSP
import RadioNNR

// MARK: - Helpers

let block = Int(RDSP_BLOCK)

/// `seconds` of audio rounded up to whole blocks.
func blockCount(seconds: Double) -> Int {
    (Int(seconds * Double(RDSP_RATE)) + block - 1) / block * block
}

func sine(hz: Double, amplitude: Float, frames: Int) -> [Float] {
    (0..<frames).map { amplitude * Float(sin(2.0 * Double.pi * hz * Double($0) / Double(RDSP_RATE))) }
}

/// Uniform white noise in [-amplitude, amplitude]. Deterministic (splitmix64).
func whiteNoise(amplitude: Float, frames: Int, seed: UInt64) -> [Float] {
    var state = seed
    func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
    return (0..<frames).map { _ in amplitude * Float(next() * 2 - 1) }
}

func rmsDb(_ x: ArraySlice<Float>) -> Double {
    let sum = x.reduce(0.0) { $0 + Double($1) * Double($1) }
    return 10 * log10(max(sum / Double(max(x.count, 1)), 1e-30))
}

/// Runs `x` (a whole number of blocks) through the engine's process callback.
func runEngine(_ e: UnsafeMutablePointer<rdsp_nr_engine>, _ x: [Float]) -> [Float] {
    precondition(x.count % block == 0)
    var y = [Float](repeating: 0, count: x.count)
    let process = e.pointee.process!
    x.withUnsafeBufferPointer { src in
        y.withUnsafeMutableBufferPointer { dst in
            for off in stride(from: 0, to: x.count, by: block) {
                process(e.pointee.state, src.baseAddress! + off, dst.baseAddress! + off)
            }
        }
    }
    return y
}

/// Up to the first `seconds` of a 48 kHz mono WAV, padded to whole blocks.
func readWav(_ url: URL, seconds: Double) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let fmt = file.processingFormat
    guard fmt.sampleRate == Double(RDSP_RATE), fmt.channelCount == 1 else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let want = AVAudioFrameCount(min(Int(file.length), Int(seconds * Double(RDSP_RATE))))
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: max(want, 1))!
    try file.read(into: buf, frameCount: want)
    let n = Int(buf.frameLength)
    var x = [Float](repeating: 0, count: (n + block - 1) / block * block)
    if n > 0 { x.replaceSubrange(0..<n, with: UnsafeBufferPointer(start: buf.floatChannelData![0], count: n)) }
    return x
}

let fixturesDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/raw")

// MARK: - Tests

@Suite struct NNRTests {
    @Test func createsBothModels() throws {
        for model in [RDSP_NNR_STANDARD, RDSP_NNR_PREMIUM] {
            let e = try #require(rdsp_nnr_create(model), "model \(model)")
            #expect(e.pointee.latency_frames!(e.pointee.state) == 2456)
            rdsp_nr_engine_free(e)
        }
    }

    @Test func rejectsOtherSlots() {
        #expect(rdsp_nnr_create(2) == nil)
        #expect(rdsp_nnr_create(-1) == nil)
    }

    /// NaN acts as the default strength 38, and strengths outside 0...100 are clamped.
    @Test func strengthIsSanitised() throws {
        let x = whiteNoise(amplitude: 0.1, frames: blockCount(seconds: 1), seed: 6)
        func output(_ strength: Float) throws -> [Float] {
            let e = try #require(rdsp_nnr_create(RDSP_NNR_STANDARD))
            defer { rdsp_nr_engine_free(e) }
            e.pointee.set_strength!(e.pointee.state, strength)
            return runEngine(e, x)
        }
        #expect(try output(.nan) == output(38))
        #expect(try output(1000) == output(100))
        #expect(try output(-5) == output(0))
        #expect(try output(100) != output(0))
    }

    @Test func carrierDrops15dB() throws {
        let e = try #require(rdsp_nnr_create(RDSP_NNR_PREMIUM))
        defer { rdsp_nr_engine_free(e) }
        e.pointee.set_strength!(e.pointee.state, 38)
        let x = sine(hz: 1000, amplitude: 0.3, frames: blockCount(seconds: 3))
        let y = runEngine(e, x)
        let lastSecond = x.count - Int(RDSP_RATE)
        let inDb = rmsDb(x[lastSecond...])
        let outDb = rmsDb(y[lastSecond...])
        #expect(outDb <= inDb - 15, "in \(inDb) dB, out \(outDb) dB")
    }

    @Test(.enabled(if: FileManager.default.fileExists(
        atPath: fixturesDir.appendingPathComponent("voice-strong.wav").path)))
    func outputFiniteOnFixtures() throws {
        let wavs = try FileManager.default.contentsOfDirectory(at: fixturesDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        #expect(!wavs.isEmpty)
        for model in [RDSP_NNR_STANDARD, RDSP_NNR_PREMIUM] {
            let e = try #require(rdsp_nnr_create(model))
            defer { rdsp_nr_engine_free(e) }
            e.pointee.set_strength!(e.pointee.state, 38)
            for wav in wavs {
                e.pointee.reset!(e.pointee.state)
                let y = runEngine(e, try readWav(wav, seconds: 10))
                #expect(y.allSatisfy { $0.isFinite }, "\(wav.lastPathComponent), model \(model)")
            }
        }
    }

    @Test func concurrentCreateIsSafe() {
        let created = Atomic<Int>(0)
        DispatchQueue.concurrentPerform(iterations: 4) { thread in
            for i in 0..<3 {
                let model = (thread + i) % 2 == 0 ? RDSP_NNR_STANDARD : RDSP_NNR_PREMIUM
                if let e = rdsp_nnr_create(model) {
                    created.add(1, ordering: .relaxed)
                    rdsp_nr_engine_free(e)
                }
            }
        }
        #expect(created.load(ordering: .relaxed) == 12)
    }
}
