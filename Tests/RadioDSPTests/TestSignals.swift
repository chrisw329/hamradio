// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

func sine(hz: Float, amplitude: Float, seconds: Float) -> [Float] {
    let n = Int(seconds * 48000)
    return (0..<n).map { amplitude * Float(sin(2.0 * Double.pi * Double(hz) * Double($0) / 48000.0)) }
}

/// Uniform white noise scaled to the requested RMS level (dBFS). Deterministic (splitmix64).
func uniformNoise(rmsDb: Float, seconds: Float, seed: UInt64) -> [Float] {
    var state = seed
    func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
    // Uniform in [-a, a] has RMS a/sqrt(3).
    let rms = pow(10.0, Double(rmsDb) / 20.0)
    let a = rms * 3.0.squareRoot()
    return (0..<Int(seconds * 48000)).map { _ in Float((next() * 2 - 1) * a) }
}

func rmsDb(_ x: ArraySlice<Float>) -> Float {
    guard !x.isEmpty else { return -Float.infinity }
    let sum = x.reduce(0.0) { $0 + Double($1) * Double($1) }
    return Float(10 * log10(max(sum / Double(x.count), 1e-30)))
}

/// 1 s sine at amplitude 0.5 through `process`; gain in dB measured over the last 0.5 s.
func steadyGainDb(hz: Float, _ process: (inout [Float]) -> Void) -> Float {
    var x = sine(hz: hz, amplitude: 0.5, seconds: 1)
    let ref = rmsDb(x[24000...])
    process(&x)
    return rmsDb(x[24000...]) - ref
}

/// Gaussian noise at the requested RMS level (dBFS). Deterministic (Box-Muller on splitmix64).
func gaussianNoise(rmsDb: Float, seconds: Float, seed: UInt64) -> [Float] {
    var state = seed
    func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return (Double(z >> 11) + 0.5) / Double(1 << 53)   // in (0, 1)
    }
    let rms = pow(10.0, Double(rmsDb) / 20.0)
    return (0..<Int(seconds * 48000)).map { _ in
        Float(rms * (-2.0 * log(next())).squareRoot() * cos(2.0 * Double.pi * next()))
    }
}
