@testable import BarnKit
import XCTest

final class RexTests: XCTestCase {
    func testReadsAProcessEnvironment() {
        XCTAssertNotNil(Rex.environment(of: getpid())["PATH"])
        if ProcessInfo.processInfo.environment["REX_BLOCK"] == nil { XCTAssertNil(Rex.pane(of: getpid())) }
    }
}
