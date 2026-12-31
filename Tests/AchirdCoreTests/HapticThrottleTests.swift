import XCTest
@testable import AchirdCore

final class HapticThrottleTests: XCTestCase {
    func testDropsRepeatsInsideIntervalOnly() {
        var t = HapticThrottle()
        XCTAssertTrue(t.allows(at: 10))
        XCTAssertFalse(t.allows(at: 10.1))
        XCTAssertFalse(t.allows(at: 10.29))
        XCTAssertTrue(t.allows(at: 10.3))
        // 막힌 시도는 창을 늘리지 않는다(마지막으로 친 시각 기준).
        XCTAssertFalse(t.allows(at: 10.5))
        XCTAssertTrue(t.allows(at: 10.61))
    }

    func testClockGoingBackDoesNotBlockForever() {
        var t = HapticThrottle()
        XCTAssertTrue(t.allows(at: 100))
        XCTAssertTrue(t.allows(at: 5)) // 시계가 뒤로 가면(재부팅 뒤 값 등) 새로 시작.
    }
}
