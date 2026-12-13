// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import os
import RadioAudioIO
import RadioDSP

/// Drives the live audio path through `engineReduce`: resolves devices, starts and stops the
/// I/O, and watches the input callbacks, the output callbacks and the worker so a path that
/// dies while still "running" is noticed.
///
/// Everything runs on the main actor. Events are queued, so an effect or `onStateChange` that
/// feeds another event never re-enters the reducer. Timers: a repeating 250 ms watchdog task
/// while the engine is on, and one task per scheduled retry; both are skipped when the engine
/// is made with `timersEnabled: false` (tests then call `watchdogTick()` and `fireRetry()`).
///
/// Noise reduction: the first `start()` creates an engine for `nrModel` on a private serial queue
/// (QoS utility) and offers it to the chain back on the main actor; so does every later change
/// of `nrModel`. Engines are freed on that queue too. `stop()` leaves the installed engine in
/// place, warm for the next start.
///
/// A worker hung inside the chain poisons the I/O for good: the engine reports the hung failure
/// once and nothing restarts it (catalog changes, retries and `start()` from `.failed` do nothing).
@MainActor public final class Engine {
    public private(set) var state: EngineState = .off
    public var onStateChange: ((EngineState) -> Void)?
    public var input: DeviceRef? { didSet { if input != oldValue { devicesChanged() } } }
    public var output: OutputChoice = .systemDefault { didSet { if output != oldValue { devicesChanged() } } }

    /// The noise-reduction model. Before the first `start()` it only records the choice. Setting
    /// it to the same model while the status is `.failed` retries the creation.
    public var nrModel: NRModel = .defaultModel {
        didSet {
            guard nrLoadedOnce else { return }
            let failed = if case .failed = nrStatus { true } else { false }
            if nrModel != oldValue || failed { loadNR() }
        }
    }
    /// `.idle` until the first `start()` asks for an engine.
    public private(set) var nrStatus: NRStatus = .idle
    /// Called on every status update after the initial `.idle` (which is not reported),
    /// including the `.loading` that each load begins with.
    public var onNRStatusChange: ((NRStatus) -> Void)?

    static let rateFailureReason = "The radio interface must run at 48 kHz"
    static let workerStallReason = "Audio processing stopped"
    static let hungReason = "Audio processing stopped responding. Quit and reopen Radio Monitor."
    static let nrFailureReason = "Noise reduction could not start"
    private static let log = Logger(subsystem: "com.kk7fyc.RadioMonitor", category: "engine")
    private static let startTicks = 4     // 1 s for input and output callbacks to arrive after a start
    private static let stallTicks = 2     // 500 ms without progress while running
    private static let outputRetryTicks = 8   // 2 s between output retries in outputUnavailable
    private static let statsEveryTicks = 40

    private let catalog: DeviceCatalog
    private let permission: PermissionProviding
    private let io: AudioIO
    private let timersEnabled: Bool
    private let nrFactory: NREngineFactory?

    private var queue: [EngineEvent] = []
    private var feeding = false

    /// The outstanding (or last) permission request; tests await it.
    private(set) var permissionTask: Task<Void, Never>?
    private var awaitingPermission = false
    private var generation = 0            // bumped by stop() and each request; stale answers are dropped

    /// Seconds of the scheduled retry, nil when none is pending.
    private(set) var pendingRetry: Double?
    private var retryTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?

    /// A monotonic counter as of the last tick, and how many ticks in a row it has not moved.
    private struct Progress: Equatable {
        var last: UInt64
        var quiet = 0

        func after(_ count: UInt64) -> Progress {
            count != last ? Progress(last: count) : Progress(last: last, quiet: quiet + 1)
        }
    }

    private enum Watch: Equatable {
        case idle
        /// A start returned 0; input and output callbacks not both seen yet. Baselines are the
        /// counters right after the start returned.
        case awaitingAudio(input: UInt64, output: UInt64, ticks: Int)
        /// Audio is flowing (running).
        case monitoring(input: Progress, output: Progress, blocks: Progress)
    }
    private var watch = Watch.idle
    private var inUse: (input: UInt32, output: UInt32)?
    private var tickCount = 0
    private var unavailableTicks = 0      // ticks since entering outputUnavailable or the last retry

    private var nrLoadedOnce = false      // the first start() has asked for an engine
    private var nrGeneration = 0          // bumped by each load; an older creation is dropped
    /// Creations and frees run here, one after another. NNR's create and destroy share a
    /// process-wide lock, so neither may run on the main actor (nor ever on the worker).
    private let nrQueue = DispatchQueue(label: "com.kk7fyc.RadioMonitor.nr", qos: .utility)
    /// Creations still running, by generation; each hops back to the main actor when done.
    private var nrLoads: [Int: Task<Void, Never>] = [:]
    /// Frees handed to `nrQueue` so far; `nrSettled` uses it to see that none was added.
    private var nrFreesQueued = 0
    /// The model of the engine last offered to the chain: installed and audible.
    private var nrActive: NRModel?

    public convenience init(catalog: DeviceCatalog, permission: PermissionProviding) {
        self.init(catalog: catalog, permission: permission, io: CoreAudioIO(), nrFactory: NNRFactory())
    }

    /// `nrFactory` nil: no noise-reduction engine is ever created.
    init(catalog: DeviceCatalog, permission: PermissionProviding, io: AudioIO, timersEnabled: Bool = true,
         nrFactory: NREngineFactory? = nil) {
        self.catalog = catalog
        self.permission = permission
        self.io = io
        self.timersEnabled = timersEnabled
        self.nrFactory = nrFactory
        catalog.onChange = { [weak self] in
            let engine = self
            if Thread.isMainThread {
                MainActor.assumeIsolated { engine?.devicesChanged() }
            } else {
                Task { @MainActor in engine?.devicesChanged() }
            }
        }
    }

    // MARK: - Public controls

    public func start() {
        // A hung worker poisoned the I/O: nothing can start again, so a failed engine stays
        // failed instead of flickering through starting.
        if io.isPoisoned, case .failed = state { return }
        if timersEnabled && watchdogTask == nil {
            watchdogTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self else { return }
                    self.watchdogTick()
                }
            }
        }
        if !nrLoadedOnce {
            nrLoadedOnce = true
            loadNR()
        }
        feed(.start)
    }

    public func stop() {
        generation += 1
        awaitingPermission = false
        watchdogTask?.cancel()
        watchdogTask = nil
        feed(.stop)
    }

    /// False once a hung worker has poisoned the I/O: nothing can start again until the app is
    /// quit and reopened, so the app offers no "Try now".
    public var canRetry: Bool { !io.isPoisoned }

    public func setParams(_ p: rdsp_params) { io.setParams(p) }
    public func levels() -> (input: Float, output: Float) { io.levels() }
    /// The block times (`blockMaxUs`, `blockMeanUs`) cover the time since the previous call, so
    /// call this from one periodic place only. The engine's own stats log does not take them.
    public func stats() -> EngineStats {
        var s = io.stats()
        (s.blockMaxUs, s.blockMeanUs) = io.takeBlockTimes()
        return s
    }

    // MARK: - Watchdog

    func watchdogTick() {
        while let retired = io.takeRetiredNREngine() { freeOnQueue(retired) }
        tickCount += 1
        if tickCount % Self.statsEveryTicks == 0 && state != .off { logStats() }
        if state == .outputUnavailable {
            // An output that stays listed but stopped calling back (a sleeping display, AirPlay)
            // raises no catalog event, so retry on a timer while it still resolves. The retry
            // only reaches running once its callbacks are seen (awaitingAudio below).
            unavailableTicks += 1
            if unavailableTicks >= Self.outputRetryTicks {
                unavailableTicks = 0
                devicesChanged()
            }
            return
        }
        let inCount = io.inputCallbackCount
        let outCount = io.outputCallbackCount
        switch watch {
        case .idle:
            return
        case .awaitingAudio(let inBase, let outBase, let ticks):
            let inMoved = inCount != inBase
            if inMoved && outCount != outBase {
                watch = .monitoring(input: Progress(last: inCount), output: Progress(last: outCount),
                                    blocks: Progress(last: io.blocksProcessed))
                feed(.ioStarted)
                // Re-check the selection now that audio flows: covers reconnecting -> running,
                // where a selection change is not acted on and the I/O may be on the old device.
                devicesChanged()
            } else if ticks + 1 >= Self.startTicks {
                watch = .idle
                feed(inMoved ? .outputLost : .inputStalled)
            } else {
                watch = .awaitingAudio(input: inBase, output: outBase, ticks: ticks + 1)
            }
        case .monitoring(let input, let output, let blocks):
            guard state == .running else { return }
            let i = input.after(inCount)
            let o = output.after(outCount)
            // The worker idles without input, so only ticks on which input moved count as quiet.
            let blockCount = io.blocksProcessed
            let b = blockCount != blocks.last || i.quiet == 0 ? blocks.after(blockCount) : blocks
            if i.quiet >= Self.stallTicks {
                watch = .idle
                feed(.inputStalled)
            } else if o.quiet >= Self.stallTicks {
                watch = .idle
                feed(.outputLost)
            } else if b.quiet >= Self.stallTicks {
                watch = .idle
                feed(.ioFailed(reason: Self.workerStallReason))
            } else {
                watch = .monitoring(input: i, output: o, blocks: b)
            }
        }
    }

    /// Fires the pending retry now. Called by the retry timer, and by tests.
    func fireRetry() {
        guard pendingRetry != nil else { return }
        pendingRetry = nil
        retryTask = nil
        feed(.retryTimerFired)
    }

    // MARK: - Noise reduction

    /// The creation for the current `nrModel`, while it runs; tests await it.
    var nrLoadTask: Task<Void, Never>? { nrLoads[nrGeneration] }

    /// Waits until no creation or free is outstanding. For tests.
    func nrSettled() async {
        while true {
            if let load = nrLoads.values.first {
                await load.value
                continue
            }
            // The queue is serial: once this block runs, every free queued before it is done.
            let queued = nrFreesQueued
            let queue = nrQueue
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                queue.async { done.resume() }
            }
            if nrLoads.isEmpty && nrFreesQueued == queued { return }
        }
    }

    private func setNRStatus(_ status: NRStatus) {
        nrStatus = status
        Self.log.info("nr \(String(describing: status), privacy: .public)")
        onNRStatusChange?(status)
    }

    /// Creates an engine for `nrModel` on `nrQueue` and offers it back on the main actor when it
    /// arrives, unless a newer load has superseded it.
    private func loadNR() {
        guard let factory = nrFactory else { return }
        nrGeneration += 1
        let token = nrGeneration
        let model = nrModel
        let queue = nrQueue
        setNRStatus(.loading(model))
        nrLoads[token] = Task { [weak self] in
            let box = await withCheckedContinuation { (made: CheckedContinuation<EngineBox?, Never>) in
                queue.async { made.resume(returning: factory.make(model)) }
            }
            guard let self else {
                if let box { queue.async { box.free() } }
                return
            }
            self.nrCreated(box, model: model, token: token)
        }
    }

    private func nrCreated(_ box: EngineBox?, model: NRModel, token: Int) {
        nrLoads[token] = nil
        guard token == nrGeneration else {
            if let box { freeOnQueue(box) }
            return
        }
        guard let box else {
            setNRStatus(.failed(reason: Self.nrFailureReason, active: nrActive))
            return
        }
        if let displaced = io.offerNREngine(box) { freeOnQueue(displaced) }
        nrActive = model
        setNRStatus(.ready(model))
    }

    private func freeOnQueue(_ box: EngineBox) {
        nrFreesQueued += 1
        nrQueue.async { box.free() }
    }

    // MARK: - Devices

    private func resolvedInput(_ devices: [AudioDevice]) -> AudioDevice? {
        input.flatMap { resolve($0, in: devices, needsInput: true) }
    }

    /// The output to use; an output that is the input device (the radio's transmit audio) is
    /// treated as missing.
    private func resolvedOutput(_ devices: [AudioDevice], inputID: UInt32?) -> AudioDevice? {
        let found: AudioDevice?
        switch output {
        case .systemDefault:
            let uid = catalog.defaultOutputUID()
            found = devices.first { $0.uid == uid && $0.outputChannels > 0 }
        case .device(let ref):
            found = resolve(ref, in: devices, needsInput: false)
        }
        guard let found, found.id != inputID else { return nil }
        return found
    }

    /// Re-resolves after a catalog change or a new selection and feeds what changed.
    func devicesChanged() {
        if awaitingPermission { return }   // startIO resolves once permission is answered
        if io.isPoisoned { return }        // a hung worker: nothing can start again
        let devices = catalog.devices()
        let inDev = resolvedInput(devices)
        let outDev = resolvedOutput(devices, inputID: inDev?.id)
        switch state {
        case .waitingForInput:
            if inDev != nil { feed(.inputAvailable) }
        case .outputUnavailable:
            if outDev != nil { feed(.outputAvailable) }
        case .failed:
            // A failed start retries when the radio interface reappears (catalog events only,
            // so this cannot loop).
            if inDev != nil { feed(.inputAvailable) }
        case .starting, .running, .reconnecting:
            if inDev == nil {
                feed(.inputLost)
            } else if outDev == nil {
                feed(.outputLost)
            } else if state == .running || state == .starting, let inDev, let outDev, let used = inUse,
                      used.input != inDev.id || used.output != outDev.id {
                feed(.selectionChanged)
            }
        case .off, .permissionNeeded:
            break
        }
    }

    // MARK: - Reducer and effects

    private func feed(_ event: EngineEvent) {
        queue.append(event)
        guard !feeding else { return }
        feeding = true
        defer { feeding = false }
        while !queue.isEmpty {
            var (next, effects) = engineReduce(state, queue.removeFirst())
            // Stop before publishing: a stop that gives up on a hung worker poisons the I/O,
            // whatever the stop was for, and the state to report is then the hung failure,
            // once (not the stop's own reason followed by the hang). From off it stays off.
            if effects.contains(.stopIO) {
                effects.removeAll { $0 == .stopIO }
                stopIO()
                if io.isPoisoned {
                    let (hung, more) = engineReduce(next, .ioHung(reason: Self.hungReason))
                    next = hung
                    effects += more
                }
            }
            if next != state {
                state = next
                Self.log.info("state \(String(describing: next), privacy: .public)")
                onStateChange?(next)
            }
            for effect in effects { perform(effect) }
        }
    }

    private func perform(_ effect: EngineEffect) {
        switch effect {
        case .requestPermission:
            generation += 1
            let token = generation
            let permission = self.permission
            awaitingPermission = true
            permissionTask = Task { [weak self] in
                let granted = await permission.request()
                guard let self, self.generation == token else { return }
                self.awaitingPermission = false
                self.feed(granted ? .permissionGranted : .permissionDenied)
            }
        case .startIO:
            startIO()
        case .stopIO:
            stopIO()                  // feed() runs every stopIO itself; kept for completeness
        case .stopInputOnly:
            io.stopInput()
            watch = .idle
        case .scheduleRetry(let seconds):
            retryTask?.cancel()
            pendingRetry = seconds
            guard timersEnabled else { return }
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                self?.fireRetry()
            }
        case .cancelRetry:
            retryTask?.cancel()
            retryTask = nil
            pendingRetry = nil
        }
    }

    private func stopIO() {
        io.stop()
        watch = .idle
        inUse = nil
        unavailableTicks = 0          // every way into outputUnavailable stops the I/O
    }

    private func startIO() {
        let devices = catalog.devices()
        guard let inDev = resolvedInput(devices) else { feed(.inputLost); return }
        guard let outDev = resolvedOutput(devices, inputID: inDev.id) else { feed(.outputLost); return }
        let status = io.start(inputID: inDev.id, outputID: outDev.id)
        if status == 0 {
            inUse = (inDev.id, outDev.id)
            // Baselines after start returns: any callback counted before this belongs to a run
            // that raio_start has already stopped.
            watch = .awaitingAudio(input: io.inputCallbackCount, output: io.outputCallbackCount, ticks: 0)
        } else {
            inUse = nil
            watch = .idle
            switch status {
            case RAIO_ERR_HUNG: feed(.ioHung(reason: Self.hungReason))
            case RAIO_ERR_RATE: feed(.ioFailed(reason: Self.rateFailureReason))
            default: feed(.ioFailed(reason: "Audio device error (OSStatus \(status))"))
            }
        }
    }

    private func logStats() {
        let s = io.stats()
        Self.log.info("""
            stats captureFill=\(s.captureFill, privacy: .public) playbackFill=\(s.playbackFill, privacy: .public) \
            overruns=\(s.overruns, privacy: .public) underruns=\(s.underruns, privacy: .public) \
            latencyMs=\(s.latencyMs, privacy: .public)
            """)
    }
}
