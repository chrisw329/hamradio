import AVFoundation
import Foundation
import RadioDSP
import RadioEngine

func fail(_ msg: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(code)
}

let usage = "usage: radiodsp-cli <in.wav> <out.wav> [--profile voice|cw|am|raw] [--bandpass <low>,<high>] [--notch <hz>] [--no-crash-limiter] [--gain <dB>] [--compare]"

var positional: [String] = []
var profileName = "voice"
var bandpass: (Float, Float)?
var notch: Float?
var noCrash = false
var gain: Float = 0
var compare = false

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
