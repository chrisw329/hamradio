import RadioDSP
import RadioEngine

/// Everything `AppModel` uses of the engine. The app's `Engine` conforms; tests use a fake.
@MainActor
protocol EngineControlling: AnyObject {
    var state: EngineState { get }
    var onStateChange: ((EngineState) -> Void)? { get set }
    var input: DeviceRef? { get set }
    var output: OutputChoice { get set }
    var nrModel: NRModel { get set }
    var nrStatus: NRStatus { get }
    var onNRStatusChange: ((NRStatus) -> Void)? { get set }

    func start()
    func stop()
    func setParams(_ p: rdsp_params)
    func levels() -> (input: Float, output: Float)
    func stats() -> EngineStats
}

extension Engine: EngineControlling {}
