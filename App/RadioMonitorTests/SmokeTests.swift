// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import RadioEngine
@testable import RadioMonitor

final class SmokeTests: XCTestCase {
    func testEngineTypesLink() {
        XCTAssertEqual(NRModel.defaultModel, .standard)
    }
}
