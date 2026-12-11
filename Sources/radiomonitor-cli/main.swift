import Foundation
import RadioDSP
import RadioEngine

let usage = """
usage: radiomonitor-cli devices
       radiomonitor-cli run [--input <name>] [--output <name>|default] [--profile voice|cw|am|raw]
  defaults: --input "USB PnP Sound Device"  --output default  --profile voice
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(64)
}

/// The CLI runs from a terminal, which carries its own microphone permission.
struct AlwaysGranted: PermissionProviding {
    func request() async -> Bool { true }
}

func describe(_ s: EngineState) -> String {
    switch s {
    case .reconnecting(let attempt): return "reconnecting(attempt: \(attempt))"
    case .failed(let reason): return "failed(reason: \(reason))"
    default: return "\(s)"
    }
}

func deviceList(_ devices: [AudioDevice], input: Bool) -> String {
    let names = devices.filter { input ? $0.inputChannels > 0 : $0.outputChannels > 0 }.map { "  \($0.name)" }
    return names.isEmpty ? "  (none)" : names.joined(separator: "\n")
}

struct RunOptions {
    var input = "USB PnP Sound Device"
    var output = "default"
    var profile = "voice"
}

func parseRun(_ args: [String]) -> RunOptions {
    var o = RunOptions()
    var i = 0
    while i < args.count {
        guard i + 1 < args.count else { fail("missing value for \(args[i])\n\(usage)") }
        let value = args[i + 1]
        switch args[i] {
        case "--input": o.input = value
        case "--output": o.output = value
        case "--profile": o.profile = value
        default: fail("unknown option \(args[i])\n\(usage)")
        }
        i += 2
    }
    return o
}

@MainActor func runCommand(_ o: RunOptions) -> Never {
    guard let profile = Profile.builtIn.first(where: { $0.name.lowercased() == o.profile.lowercased() }) else {
        fail("unknown profile \(o.profile); choose voice, cw, am or raw")
    }
    let catalog = CoreAudioDeviceCatalog()
    let devices = catalog.devices()

    let inputRef: DeviceRef
    if let d = devices.first(where: { $0.name == o.input && $0.inputChannels > 0 }) {
        inputRef = DeviceRef(uid: d.uid, name: d.name, manufacturer: d.manufacturer)
    } else if o.input == "USB PnP Sound Device" {
        // Not plugged in yet: start anyway and wait for it.
        inputRef = DeviceRef(uid: "", name: o.input, manufacturer: "C-Media Electronics Inc.")
    } else {
        fail("no input device named \"\(o.input)\". Input devices:\n\(deviceList(devices, input: true))")
    }

    let outputChoice: OutputChoice
    if o.output.lowercased() == "default" {
        outputChoice = .systemDefault
    } else if let d = devices.first(where: { $0.name == o.output && $0.outputChannels > 0 }) {
        outputChoice = .device(DeviceRef(uid: d.uid, name: d.name, manufacturer: d.manufacturer))
    } else {
        fail("no output device named \"\(o.output)\". Output devices:\n\(deviceList(devices, input: false))")
    }

    if profile.nrOn { print("note: noise reduction is not available yet; the \(profile.name) profile runs without it") }

    let engine = Engine(catalog: catalog, permission: AlwaysGranted())
    engine.input = inputRef
    engine.output = outputChoice
    engine.setParams(profile.params(inputGainDb: 0, outputGainDb: 0, compare: false))
    engine.onStateChange = { print("state=\(describe($0))"); fflush(stdout) }

    signal(SIGINT, SIG_IGN)
    let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sigint.setEventHandler {
        engine.stop()   // prints state=off through onStateChange
        exit(0)
    }
    sigint.resume()

    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 10, repeating: 10)
    timer.setEventHandler {
        let s = engine.stats()
        let l = engine.levels()
        print("stats captureFill=\(s.captureFill) playbackFill=\(s.playbackFill) overruns=\(s.overruns) "
              + "underruns=\(s.underruns) latencyMs=\(s.latencyMs) "
              + "in=\(String(format: "%.3f", l.input)) out=\(String(format: "%.3f", l.output))")
        fflush(stdout)
    }
    timer.resume()

    engine.start()
    dispatchMain()
}

switch CommandLine.arguments.dropFirst().first {
case "devices":
    for d in CoreAudioDeviceCatalog().devices() {
        print("\(d.name) | \(d.manufacturer) | in \(d.inputChannels) | out \(d.outputChannels) | \(Int(d.sampleRate)) | \(d.uid)")
    }
case "run":
    runCommand(parseRun(Array(CommandLine.arguments.dropFirst(2))))
default:
    fail(usage)
}
