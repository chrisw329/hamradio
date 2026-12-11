import Testing
import RadioDSP
@testable import RadioEngine

// MARK: - Fakes

private final class FakeIO: AudioIO {
    var starts: [(input: UInt32, output: UInt32)] = []
    var stopCount = 0
    var stopInputCount = 0
    var startResult: Int32 = 0
    var inputCallbackCount: UInt64 = 0
    var params: [rdsp_params] = []

    func start(inputID: UInt32, outputID: UInt32) -> Int32 {
        starts.append((inputID, outputID))
        return startResult
    }
    func stop() { stopCount += 1 }
    func stopInput() { stopInputCount += 1 }
    func setParams(_ p: rdsp_params) { params.append(p) }
    func levels() -> (input: Float, output: Float) { (0.5, 0.25) }
    func stats() -> EngineStats {
        EngineStats(captureFill: 256, playbackFill: 512, overruns: 1, underruns: 2, latencyMs: 16)
    }

    /// Simulates audio arriving from the input device.
    func deliver() { inputCallbackCount += 7 }
}

private final class FakeCatalog: DeviceCatalog {
    var list: [AudioDevice]
    var defaultUID: String?
    var onChange: (@Sendable () -> Void)?

    init(_ list: [AudioDevice], defaultUID: String?) {
        self.list = list
        self.defaultUID = defaultUID
    }
    func devices() -> [AudioDevice] { list }
    func defaultOutputUID() -> String? { defaultUID }
    func fire() { onChange?() }
}

private struct FakePermission: PermissionProviding {
    let granted: Bool
    func request() async -> Bool { granted }
}

// MARK: - Fixtures

private let digirig = AudioDevice(id: 10, uid: "digirig-uid", name: "USB PnP Sound Device",
                                  manufacturer: "C-Media Electronics Inc.",
                                  inputChannels: 1, outputChannels: 2, sampleRate: 48000)
private let digirigRef = DeviceRef(uid: "digirig-uid", name: "USB PnP Sound Device",
                                   manufacturer: "C-Media Electronics Inc.")
private let speakers = AudioDevice(id: 20, uid: "speakers-uid", name: "Mac mini Speakers",
                                   manufacturer: "Apple Inc.", inputChannels: 0, outputChannels: 2,
                                   sampleRate: 48000)
private let headphones = AudioDevice(id: 30, uid: "headphones-uid", name: "External Headphones",
                                     manufacturer: "Apple Inc.", inputChannels: 0, outputChannels: 2,
                                     sampleRate: 48000)
private let headphonesRef = DeviceRef(uid: "headphones-uid", name: "External Headphones",
                                      manufacturer: "Apple Inc.")

@MainActor
private struct Rig {
    let io = FakeIO()
    let catalog: FakeCatalog
    let engine: Engine

    init(devices: [AudioDevice] = [digirig, speakers, headphones],
         defaultUID: String? = "speakers-uid", granted: Bool = true) {
        catalog = FakeCatalog(devices, defaultUID: defaultUID)
        engine = Engine(catalog: catalog, permission: FakePermission(granted: granted), io: io,
                        timersEnabled: false)
        engine.input = digirigRef
    }

    /// start() and wait until the permission request has been answered.
    func start() async {
        engine.start()
        await engine.permissionTask?.value
    }

    /// Start, deliver audio, tick once: the engine is running.
    func startRunning() async {
        await start()
        io.deliver()
        engine.watchdogTick()
    }
}

// MARK: - Tests

@MainActor
@Suite struct EngineTests {
    @Test func startsWhenEverythingIsPresent() async {
        let r = Rig()
        await r.start()
        #expect(r.engine.state == .starting)
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .running)
        #expect(r.io.starts.count == 1)
        #expect(r.io.starts.first?.input == 10)
        #expect(r.io.starts.first?.output == 20)
    }

    @Test func staysStartingUntilAudioArrives() async {
        let r = Rig()
        await r.start()
        #expect(r.io.starts.count == 1)
        r.engine.watchdogTick()
        #expect(r.engine.state == .starting)
    }

    @Test func deniedPermissionNeverStartsIO() async {
        let r = Rig(granted: false)
        await r.start()
        #expect(r.engine.state == .permissionNeeded)
        #expect(r.io.starts.isEmpty)
    }

    @Test func missingInputWaits() async {
        let r = Rig(devices: [speakers])
        await r.start()
        #expect(r.engine.state == .waitingForInput)
        #expect(r.io.starts.isEmpty)
    }

    @Test func stallTriggersReconnect() async {
        let r = Rig()
        await r.startRunning()
        #expect(r.engine.state == .running)
        r.engine.watchdogTick()
        #expect(r.engine.state == .running)
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 1))
        #expect(r.io.stopInputCount == 1)
        #expect(r.engine.pendingRetry == 2)
    }

    @Test func deadInputBacksOffWithoutFlapping() async {
        let r = Rig()
        var seen: [EngineState] = []
        r.engine.onStateChange = { seen.append($0) }
        await r.start()
        for _ in 0..<3 { r.engine.watchdogTick() }
        #expect(r.engine.state == .starting)
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 1))
        #expect(r.engine.pendingRetry == 2)

        r.engine.fireRetry()
        #expect(r.io.starts.count == 2)
        for _ in 0..<3 { r.engine.watchdogTick() }
        #expect(r.engine.state == .reconnecting(attempt: 1))
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 2))
        #expect(r.engine.pendingRetry == 4)
        #expect(!seen.contains(.running))
    }

    @Test func unplugGoesToWaiting() async {
        let r = Rig()
        await r.startRunning()
        r.catalog.list = [speakers, headphones]
        r.catalog.fire()
        #expect(r.engine.state == .waitingForInput)
        #expect(r.io.stopInputCount == 1)
    }

    @Test func replugResumes() async {
        let r = Rig()
        await r.startRunning()
        r.catalog.list = [speakers, headphones]
        r.catalog.fire()
        #expect(r.engine.state == .waitingForInput)

        let replugged = AudioDevice(id: 11, uid: "digirig-uid-port2", name: digirig.name,
                                    manufacturer: digirig.manufacturer, inputChannels: 1,
                                    outputChannels: 2, sampleRate: 48000)
        r.catalog.list = [replugged, speakers, headphones]
        r.catalog.fire()
        #expect(r.engine.state == .starting)
        #expect(r.io.starts.count == 2)
        #expect(r.io.starts.last?.input == 11)
        r.io.deliver()
        r.engine.watchdogTick()
        #expect(r.engine.state == .running)
    }

    @Test func outputLostStops() async {
        let r = Rig()
        r.engine.output = .device(headphonesRef)
        await r.startRunning()
        #expect(r.io.starts.first?.output == 30)
        r.catalog.list = [digirig, speakers]
        r.catalog.fire()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.stopCount == 1)
        #expect(r.io.starts.count == 1)
    }

    @Test func outputSameAsInputIsRefused() async {
        let r = Rig()
        r.engine.output = .device(digirigRef)
        await r.start()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.starts.isEmpty)
    }

    @Test func defaultOutputChangeRestarts() async {
        let r = Rig()
        await r.startRunning()
        #expect(r.io.starts.last?.output == 20)
        r.catalog.defaultUID = "headphones-uid"
        r.catalog.fire()
        #expect(r.io.starts.count == 2)
        #expect(r.io.starts.last?.input == 10)
        #expect(r.io.starts.last?.output == 30)
    }

    @Test func rateFailureIsReported() async {
        let r = Rig()
        r.io.startResult = -1
        await r.start()
        #expect(r.engine.state == .failed(reason: "The radio interface must run at 48 kHz"))
    }

    @Test func setOutputWhileRunningRestarts() async {
        let r = Rig()
        await r.startRunning()
        #expect(r.io.starts.last?.output == 20)
        r.engine.output = .device(headphonesRef)
        #expect(r.io.starts.count == 2)
        #expect(r.io.starts.last?.input == 10)
        #expect(r.io.starts.last?.output == 30)
        #expect(r.engine.state == .starting)
    }

    @Test func outputLostDuringReconnecting() async {
        let r = Rig()
        r.engine.output = .device(headphonesRef)
        await r.startRunning()
        r.engine.watchdogTick()
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 1))
        r.catalog.list = [digirig, speakers]
        r.catalog.fire()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.stopCount == 1)
        #expect(r.engine.pendingRetry == nil)
    }

    @Test func retryFindsNoOutput() async {
        let r = Rig()
        r.engine.output = .device(headphonesRef)
        await r.startRunning()
        r.engine.watchdogTick()
        r.engine.watchdogTick()
        #expect(r.engine.state == .reconnecting(attempt: 1))
        // The output vanishes without a catalog notification reaching the engine first.
        r.catalog.list = [digirig, speakers]
        r.engine.fireRetry()
        #expect(r.engine.state == .outputUnavailable)
        #expect(r.io.starts.count == 1)
        #expect(r.io.stopCount == 1)
    }

    @Test func failedRetriesOnReplug() async {
        let r = Rig()
        r.io.startResult = -1
        await r.start()
        #expect(r.engine.state == .failed(reason: "The radio interface must run at 48 kHz"))
        r.catalog.list = [speakers, headphones]
        r.catalog.fire()
        #expect(r.io.starts.count == 1)
        r.io.startResult = 0
        r.catalog.list = [digirig, speakers, headphones]
        r.catalog.fire()
        #expect(r.io.starts.count == 2)
        #expect(r.engine.state == .starting)
    }

    @Test func stopAlwaysReturnsToOff() async {
        // From running.
        let a = Rig()
        await a.startRunning()
        a.engine.stop()
        #expect(a.engine.state == .off)
        #expect(a.io.stopCount == 1)

        // From waiting for input; a later replug must not start anything.
        let b = Rig(devices: [speakers])
        await b.start()
        b.engine.stop()
        #expect(b.engine.state == .off)
        b.catalog.list = [digirig, speakers]
        b.catalog.fire()
        #expect(b.engine.state == .off)
        #expect(b.io.starts.isEmpty)

        // From reconnecting; the pending retry is cancelled.
        let c = Rig()
        await c.startRunning()
        c.engine.watchdogTick()
        c.engine.watchdogTick()
        #expect(c.engine.state == .reconnecting(attempt: 1))
        c.engine.stop()
        #expect(c.engine.state == .off)
        #expect(c.engine.pendingRetry == nil)

        // Stop while the permission request is outstanding: its answer is ignored.
        let d = Rig()
        d.engine.start()
        d.engine.stop()
        await d.engine.permissionTask?.value
        #expect(d.engine.state == .off)
        #expect(d.io.starts.isEmpty)
    }
}
