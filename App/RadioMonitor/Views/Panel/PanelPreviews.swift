// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

#if DEBUG
import Foundation
import RadioDSP
import RadioEngine
import SwiftUI

/// An engine that stands still in one state, for previews and the panel renders. It never
/// opens a device or plays audio.
@MainActor
final class PreviewEngine: EngineControlling {
    var state: EngineState
    var onStateChange: ((EngineState) -> Void)?
    var input: DeviceRef?
    var output: OutputChoice = .systemDefault
    var nrModel: NRModel = .defaultModel
    var nrStatus: NRStatus
    var onNRStatusChange: ((NRStatus) -> Void)?
    var canRetry = true
    var peaks: (input: Float, output: Float)
    var latencyMs: Int

    init(state: EngineState, nrStatus: NRStatus, peaks: (input: Float, output: Float), latencyMs: Int) {
        self.state = state
        self.nrStatus = nrStatus
        self.peaks = peaks
        self.latencyMs = latencyMs
    }

    func start() {}
    func stop() {}
    func setParams(_ p: rdsp_params) {}
    func levels() -> (input: Float, output: Float) { peaks }
    func stats() -> EngineStats {
        EngineStats(captureFill: 0, playbackFill: 0, overruns: 0, underruns: 0, latencyMs: latencyMs)
    }
}

/// A volume control that stands still, for previews: it never touches a device.
@MainActor
struct PreviewVolume: InputVolumeControlling {
    var volume: Float
    func inputVolume(of id: UInt32) -> Float? { volume }
    func setInputVolume(_ v: Float, of id: UInt32) -> Bool { false }
}

/// A fixed device list for previews: the design's devices.
struct PreviewDevices: DeviceListing {
    var includeHeadphones = true
    /// The Mac's sound output, by UID.
    var macOutput: String? = "preview-speakers"

    func defaultOutputUID() -> String? { macOutput }

    func devices() -> [AudioDevice] {
        let all = [
            AudioDevice(id: 1, uid: "preview-radio", name: "USB PnP Sound Device",
                        manufacturer: "C-Media Electronics Inc.", inputChannels: 1, outputChannels: 2,
                        sampleRate: 48_000),
            AudioDevice(id: 2, uid: "preview-headphones", name: "External Headphones", manufacturer: "Apple Inc.",
                        inputChannels: 0, outputChannels: 2, sampleRate: 48_000),
            AudioDevice(id: 3, uid: "preview-speakers", name: "Mac mini Speakers", manufacturer: "Apple Inc.",
                        inputChannels: 0, outputChannels: 2, sampleRate: 48_000),
            AudioDevice(id: 4, uid: "preview-display", name: "LG HDR WFHD", manufacturer: "LG",
                        inputChannels: 0, outputChannels: 2, sampleRate: 48_000),
        ]
        return includeHeadphones ? all : all.filter { $0.uid != "preview-headphones" }
    }
}

/// The panel states the previews and renders show (PanelStates.dc.html).
enum PanelScenario: String, CaseIterable {
    case off, starting, monitoring, waiting, outputUnavailable, macOutputIsRadio, nrProblem, cw, firstRun, lowVolume

    /// A model in this state, monitoring on where the state needs it. Settings go to `defaults`.
    @MainActor
    func model(defaults: UserDefaults) -> AppModel {
        /// The peak for a meter fraction (the design's bar widths).
        func peak(_ fraction: Double) -> Float { Float(pow(10, (fraction * 60 - 60) / 20)) }
        let engine: PreviewEngine
        var devices = PreviewDevices()
        switch self {
        case .off, .firstRun:
            engine = PreviewEngine(state: .off, nrStatus: .idle, peaks: (0, 0), latencyMs: 0)
        case .starting:
            engine = PreviewEngine(state: .starting, nrStatus: .loading(.standard), peaks: (0, 0), latencyMs: 0)
        case .monitoring, .cw, .lowVolume:
            engine = PreviewEngine(state: .running, nrStatus: .ready(.standard),
                                   peaks: (peak(0.62), peak(0.48)), latencyMs: 78)
        case .waiting:
            engine = PreviewEngine(state: .waitingForInput, nrStatus: .idle, peaks: (0, 0), latencyMs: 0)
        case .outputUnavailable:
            engine = PreviewEngine(state: .outputUnavailable, nrStatus: .ready(.standard),
                                   peaks: (peak(0.55), 0), latencyMs: 0)
            devices.includeHeadphones = false
        case .macOutputIsRadio:
            engine = PreviewEngine(state: .outputUnavailable, nrStatus: .ready(.standard),
                                   peaks: (peak(0.55), 0), latencyMs: 0)
            devices.macOutput = "preview-radio"
        case .nrProblem:
            engine = PreviewEngine(state: .running,
                                   nrStatus: .failed(reason: "The NNR Standard model could not be created.", active: nil),
                                   peaks: (peak(0.60), peak(0.58)), latencyMs: 24)
        }
        let model = AppModel(engine: engine, store: SettingsStore(defaults: defaults), deviceList: devices,
                             inputVolume: self == .lowVolume ? PreviewVolume(volume: 0) : nil,
                             showsFirstRun: self == .firstRun)
        if self != .macOutputIsRadio {          // that one follows the Mac's sound output
            model.setOutput(.device(DeviceRef(uid: "preview-headphones", name: "External Headphones",
                                              manufacturer: "Apple Inc.")))
        }
        model.selectProfile(named: self == .cw ? "CW" : "Voice")
        if self == .firstRun {
            model.setOn(true)       // shows the explanation
        } else if self != .off {
            model.setOn(true)
            model.refreshMeters()
        }
        model.refreshDevices()
        return model
    }
}

@MainActor
private func previewPanel(_ scenario: PanelScenario) -> some View {
    PanelView(model: scenario.model(defaults: UserDefaults(suiteName: "RadioMonitor.Previews")!))
}

#Preview("Monitoring") { previewPanel(.monitoring) }
#Preview("Waiting for radio interface") { previewPanel(.waiting) }
#Preview("Starting") { previewPanel(.starting) }
#Preview("Output not available") { previewPanel(.outputUnavailable) }
#Preview("Mac output is the radio interface") { previewPanel(.macOutputIsRadio) }
#Preview("Noise reduction unavailable") { previewPanel(.nrProblem) }
#Preview("CW") { previewPanel(.cw) }
#Preview("Off") { previewPanel(.off) }
#Preview("First run") { previewPanel(.firstRun) }
#Preview("Input volume low") { previewPanel(.lowVolume) }
#endif
