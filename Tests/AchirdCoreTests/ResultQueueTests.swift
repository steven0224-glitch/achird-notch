import XCTest
@testable import AchirdCore

final class ResultQueueTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_000)

    func testSecondStartsOnlyAfterFirstLeaves() {
        var q = ResultQueue()
        q.add("a", seconds: 6, now: t)
        XCTAssertEqual(q.deadline, t + 6)
        q.add("b", seconds: 5, now: t)
        XCTAssertEqual(q.ids, ["a", "b"])
        XCTAssertEqual(q.deadline, t + 3) // 기다리는 것이 있으면 앞이 빨리 비킨다.
        q.remove("a", now: t + 3)
        XCTAssertEqual(q.deadline, t + 8) // b 는 자기 5초를 온전히 쓴다.
        q.remove("b", now: t + 8)
        XCTAssertNil(q.deadline)
        XCTAssertTrue(q.ids.isEmpty)
    }

    func testLateArrivalNeverExtendsHead() {
        var q = ResultQueue()
        q.add("a", seconds: 6, now: t)
        q.add("b", seconds: 5, now: t + 5)
        XCTAssertEqual(q.deadline, t + 6)
    }

    func testSameIDRestartsInPlaceAndWaitingRemovalKeepsHead() {
        var q = ResultQueue()
        q.add("a", seconds: 4, now: t)
        q.add("a", seconds: 4, now: t + 2)
        XCTAssertEqual(q.ids, ["a"])
        XCTAssertEqual(q.deadline, t + 6)
        q.add("b", seconds: 5, now: t + 5)
        q.remove("b", now: t + 5)
        XCTAssertEqual(q.deadline, t + 6)
        q.remove("없음", now: t)
        XCTAssertEqual(q.ids, ["a"])
    }
}
