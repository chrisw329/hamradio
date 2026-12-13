// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation
import RadioDSP
import RadioEngine
import RadioNNR

func fail(_ msg: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(code)
}

let usage = """
usage: radiodsp-cli <in.wav> <out.wav> [--profile voice|cw|am|raw] [--bandpass <low>,<high>] [--notch <hz>]
                    [--no-crash-limiter] [--gain <dB>] [--compare] [--nr off|standard|premium] [--strength 0..100]
  defaults: --profile voice  --nr standard
  --bandpass and --notch override the profile's settings and turn that filter on.
  --nr picks the noise-reduction model (premium is experimental); off turns noise reduction off
  whatever the profile says (only the voice profile turns it on). --strength overrides the
  profile's strength.
"""

var positional: [String] = []
var profileName = "voice"
var bandpass: (Float, Float)?
var notch: Float?
var noCrash = false
var gain: Float = 0
var compare = false
var nrModel: NRModel? = .defaultModel   // nil: --nr off
var strength: Float?

let argv = Array(CommandLine.arguments.dropFirst())
var argIndex = 0
@MainActor func value(_ flag: String) -> String {
    guard argIndex < argv.count else { fail("missing value for \(flag)\n\(usage)", code: 64) }
    defer { argIndex += 1 }
    return argv[argIndex]
}
while argIndex < argv.count {
    let a = argv[argIndex]
    argIndex += 1
    switch a {
    case "--profile": profileName = value(a).lowercased()
    case "--bandpass":
        let parts = value(a).split(separator: ",").compactMap { Float($0) }
        guard parts.count == 2 else { fail("--bandpass expects <low>,<high>", code: 64) }
        bandpass = (parts[0], parts[1])
    case "--notch":
        guard let hz = Float(value(a)) else { fail("--notch expects a number", code: 64) }
        notch = hz
    case "--no-crash-limiter": noCrash = true
    case "--gain":
        guard let g = Float(value(a)) else { fail("--gain expects a number", code: 64) }
        gain = g
    case "--compare": compare = true
    case "--nr":
        let v = value(a).lowercased()
        if v == "off" {
            nrModel = nil
        } else {
            guard let m = NRModel(rawValue: v) else { fail("--nr expects off, standard or premium", code: 64) }
            nrModel = m
        }
    case "--strength":
        guard let s = Float(value(a)), (0...100).contains(s) else { fail("--strength expects a number from 0 to 100", code: 64) }
        strength = s
    default:
        if a.hasPrefix("--") { fail("unknown option \(a)\n\(usage)", code: 64) }
        positional.append(a)
    }
}
guard positional.count == 2 else { fail(usage, code: 64) }
guard var profile = Profile.builtIn.first(where: { $0.name.lowercased() == profileName }) else {
    fail("unknown profile \(profileName)", code: 64)
}
if let (lo, hi) = bandpass { profile.bandpassOn = true; profile.bandpassLowHz = lo; profile.bandpassHighHz = hi }
if let hz = notch { profile.notchOn = true; profile.notchHz = hz }
if noCrash { profile.crashLimiterOn = false }
if nrModel == nil { profile.nrOn = false }
if let s = strength { profile.nrStrength = s }

do {
    let inFile = try AVAudioFile(forReading: URL(fileURLWithPath: positional[0]))
    let fmt = inFile.processingFormat
    guard fmt.sampleRate == Double(RDSP_RATE), fmt.channelCount == 1 else {
        fail("input must be 48 kHz mono (got \(fmt.sampleRate) Hz, \(fmt.channelCount) ch)", code: 2)
    }
    let total = Int(inFile.length)
    guard let inBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(max(total, 1))) else {
        fail("cannot allocate buffer", code: 1)
    }
    try inFile.read(into: inBuf)
    let frames = Int(inBuf.frameLength)

    let block = Int(RDSP_BLOCK)
    let padded = (frames + block - 1) / block * block
    var input = [Float](repeating: 0, count: padded)
    if frames > 0, let ch = inBuf.floatChannelData { input.replaceSubrange(0..<frames, with: UnsafeBufferPointer(start: ch[0], count: frames)) }
    var output = [Float](repeating: 0, count: padded)

    guard let chain = rdsp_chain_create() else { fail("cannot create chain", code: 1) }
    defer { rdsp_chain_destroy(chain) }
    var params = profile.params(inputGainDb: gain, outputGainDb: 0, compare: compare)
    rdsp_chain_set_params(chain, &params)
    // The chain owns an offered engine (rdsp_chain_destroy frees the installed one); offered
    // before the first block, it is installed at its start.
    if profile.nrOn, let model = nrModel {
        guard let engine = rdsp_nnr_create(model.slot) else { fail("noise reduction could not start", code: 1) }
        rdsp_nr_engine_free(rdsp_chain_offer_nr_engine(chain, engine))   // NULL on a fresh chain
    }

    let t0 = DispatchTime.now().uptimeNanoseconds
    input.withUnsafeBufferPointer { src in
        output.withUnsafeMutableBufferPointer { dst in
            var off = 0
            while off < padded {
                rdsp_chain_process(chain, src.baseAddress! + off, dst.baseAddress! + off)
                off += block
            }
        }
    }
    let seconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
    while let retired = rdsp_chain_take_retired_nr_engine(chain) { rdsp_nr_engine_free(retired) }

    let outFile = try AVAudioFile(forWriting: URL(fileURLWithPath: positional[1]),
                                  settings: inFile.fileFormat.settings,
                                  commonFormat: fmt.commonFormat, interleaved: fmt.isInterleaved)
    if frames > 0, let outBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)) {
        outBuf.frameLength = AVAudioFrameCount(frames)
        output.withUnsafeBufferPointer { outBuf.floatChannelData![0].update(from: $0.baseAddress!, count: frames) }
        try outFile.write(from: outBuf)
    }

    let duration = Double(frames) / Double(RDSP_RATE)
    print("latency_frames=\(rdsp_chain_latency_frames(chain))")
    print("rtf=\(duration > 0 ? seconds / duration : 0)")
} catch {
    fail("error: \(error)", code: 1)
}
