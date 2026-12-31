import XCTest
@testable import AchirdCore

final class ClaudeConnectionLimitsTests: XCTestCase {
    /// 덜 받은 연결은 16개까지만. 승인 대기는 그 몫을 쓰지 않아 쓰레기 연결이 승인을 밀어내지 못한다.
    func testAdmitsReservesRoomForWaitingApprovals() {
        XCTAssertTrue(ClaudeConnectionLimits.admits(open: 0, waiting: 0))
        XCTAssertTrue(ClaudeConnectionLimits.admits(open: 15, waiting: 0))
        XCTAssertFalse(ClaudeConnectionLimits.admits(open: 16, waiting: 0))
        XCTAssertTrue(ClaudeConnectionLimits.admits(open: 16, waiting: 1))
        XCTAssertTrue(ClaudeConnectionLimits.admits(open: 63, waiting: 48))
        XCTAssertFalse(ClaudeConnectionLimits.admits(open: 64, waiting: 64), "전체 상한")
        XCTAssertFalse(ClaudeConnectionLimits.admits(open: 63, waiting: 47))
    }

    /// 마감은 승인 대기(사용자 답을 12시간까지 기다림)와 이미 답한 연결을 자르지 않는다.
    func testDeadlineCutsOnlyUnfinishedRequests() {
        XCTAssertEqual(ClaudeConnectionLimits.headDeadline, 10)
        XCTAssertTrue(ClaudeConnectionLimits.expiresAtDeadline(waiting: false, responded: false))
        XCTAssertFalse(ClaudeConnectionLimits.expiresAtDeadline(waiting: true, responded: false))
        XCTAssertFalse(ClaudeConnectionLimits.expiresAtDeadline(waiting: false, responded: true))
    }
}
