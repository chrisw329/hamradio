import Foundation
import os
import RadioAudioIO
import RadioDSP

/// Drives the live audio path through `engineReduce`: resolves devices, starts and stops the
/// I/O, and watches the input so a stream that dies while still "running" is noticed.
///
/// Everything runs on the main actor. Events are queued, so an effect or `onStateChange` that
/// feeds another event never re-enters the reducer. Timers: a repeating 250 ms watchdog task
/// while the engine is on, and one task per scheduled retry; both are skipped when the engine
/// is made with `timersEnabled: false` (tests then call `watchdogTick()` and `fireRetry()`).
@MainActor public final class Engine {
    public private(set) var state: EngineState = .off
    public var onStateChange: ((EngineState) -> Void)?
    public var input: DeviceRef? { didSet { if input != oldValue { devicesChanged() } } }
    public var output: OutputChoice = .systemDefault { didSet { if output != oldValue { devicesChanged() } } }

    static let rateFailureReason = "The radio interface must run at 48 kHz"
    private static let log = Logger(subsystem: "com.chris.RadioMonitor", category: "engine")
    private static let startTicks = 4     // 1 s for audio to arrive after a start
    private static let stallTicks = 2     // 500 ms without a callback while running
    private static let statsEveryTicks = 40

    private let catalog: DeviceCatalog
    private let permission: PermissionProviding
    private let io: AudioIO
    private let timersEnabled: Bool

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

    private enum Watch: Equatable {
        case idle
        case awaitingAudio(baseline: UInt64, ticks: Int)   // a start returned 0; no callback seen yet
        case monitoring(last: UInt64, quiet: Int)          // audio is flowing
    }
    private var watch = Watch.idle
    private var inUse: (input: UInt32, output: UInt32)?
    private var tickCount = 0

    public convenience init(catalog: DeviceCatalog, permission: PermissionProviding) {
        self.init(catalog: catalog, permission: permission, io: CoreAudioIO())
    }

    init(catalog: DeviceCatalog, permission: PermissionProviding, io: AudioIO, timersEnabled: Bool = true) {
        self.catalog = catalog
        self.permission = permission
        self.io = io
        self.timersEnabled = timersEnabled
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
        if timersEnabled && watchdogTask == nil {
            watchdogTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self else { return }
                    self.watchdogTick()
                }
            }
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

    public func setParams(_ p: rdsp_params) { io.setParams(p) }
    public func levels() -> (input: Float, output: Float) { io.levels() }
    public func stats() -> EngineStats { io.stats() }

    // MARK: - Watchdog

    func watchdogTick() {
        tickCount += 1
        if tickCount % Self.statsEveryTicks == 0 && state != .off { logStats() }
        let count = io.inputCallbackCount
        switch watch {
        case .idle:
            return
        case .awaitingAudio(let baseline, let ticks):
            if count != baseline {
                watch = .monitoring(last: count, quiet: 0)
                feed(.ioStarted)
                // The reducer ignores selectionChanged while starting; catch up now.
                devicesChanged()
            } else if ticks + 1 >= Self.startTicks {
                watch = .idle
                feed(.inputStalled)
            } else {
                watch = .awaitingAudio(baseline: baseline, ticks: ticks + 1)
            }
        case .monitoring(let last, let quiet):
            guard state == .running else { return }
            if count != last {
                watch = .monitoring(last: count, quiet: 0)
            } else if quiet + 1 >= Self.stallTicks {
                watch = .idle
                feed(.inputStalled)
            } else {
                watch = .monitoring(last: last, quiet: quiet + 1)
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
        let devices = catalog.devices()
        let inDev = resolvedInput(devices)
        let outDev = resolvedOutput(devices, inputID: inDev?.id)
        switch state {
        case .waitingForInput:
            if inDev != nil { feed(.inputAvailable) }
        case .outputUnavailable:
            if outDev != nil { feed(.outputAvailable) }
        case .starting, .running, .reconnecting:
            if inDev == nil {
                feed(.inputLost)
            } else if outDev == nil {
                feed(.outputLost)   // a no-op in reconnecting; the next retry's startIO handles it
            } else if state == .running, let inDev, let outDev, let used = inUse,
                      used.input != inDev.id || used.output != outDev.id {
                feed(.selectionChanged)
            }
        case .off, .permissionNeeded, .failed:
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
            let (next, effects) = engineReduce(state, queue.removeFirst())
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
            io.stop()
            watch = .idle
            inUse = nil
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

    private func startIO() {
        let devices = catalog.devices()
        guard let inDev = resolvedInput(devices) else { feed(.inputLost); return }
        guard let outDev = resolvedOutput(devices, inputID: inDev.id) else {
            if case .reconnecting = state {
                // engineReduce has no (reconnecting, outputLost) row; failing the attempt keeps
                // the retries going instead of stranding the engine with no timer.
                io.stop()
                watch = .idle
                inUse = nil
                feed(.ioFailed(reason: "Output not available"))
            } else {
                feed(.outputLost)
            }
            return
        }
        let status = io.start(inputID: inDev.id, outputID: outDev.id)
        if status == 0 {
            inUse = (inDev.id, outDev.id)
            // Baseline after start returns: any callback counted before this belongs to a run
            // that raio_start has already stopped.
            watch = .awaitingAudio(baseline: io.inputCallbackCount, ticks: 0)
        } else {
            inUse = nil
            watch = .idle
            feed(.ioFailed(reason: status == RAIO_ERR_RATE ? Self.rateFailureReason
                                                           : "Audio device error (OSStatus \(status))"))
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
