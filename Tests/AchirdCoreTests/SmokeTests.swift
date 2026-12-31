import XCTest
@testable import AchirdCore

final class SmokeTests: XCTestCase {
    func testBundleID() {
        XCTAssertEqual(AchirdCore.bundleID, "local.achird.notch")
    }
}
