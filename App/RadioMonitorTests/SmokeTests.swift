import XCTest
import RadioEngine
@testable import RadioMonitor

final class SmokeTests: XCTestCase {
    func testEngineTypesLink() {
        XCTAssertEqual(NRModel.defaultModel, .standard)
    }
}
