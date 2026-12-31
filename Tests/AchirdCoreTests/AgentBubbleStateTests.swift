import XCTest
@testable import AchirdCore

final class AgentBubbleStateTests: XCTestCase {
    func testDismissedEndingsLeaveButNewOnesReturn() {
        let sessions: [(dot: AgentDot, at: Date?)] = [(.failed, t0 - 30), (.done, t0 - 5), (.working, nil)]
        XCTAssertEqual(AgentBubbleState(sessions, dismissed: t0, now: t0).dots, [.working], "일하는 세션은 남는다")
        XCTAssertFalse(AgentBubbleState([(.failed, t0)], dismissed: t0, now: t0).isVisible(at: t0))
        XCTAssertEqual(AgentBubbleState([(.failed, t0), (.failed, t0 + 1)], dismissed: t0, now: t0 + 1).dots, [.failed])
    }

    @MainActor func testDismissEndedClearsGeminiFailureUntilNextOne() {
        var clock = t0
        let center = GeminiCenter(now: { clock })
        func fail() { center.receiveHook(GeminiHookEvent(name: "Stop", conversationId: "h1", terminationReason: "ERROR", fullyIdle: true), requestId: UUID()) { _ in } }
        fail()
        XCTAssertEqual(center.bubbleState.dots, [.failed])
        center.dismissEnded()
        XCTAssertEqual(center.bubbleState.dots, [])
        clock += 5
        fail()
        XCTAssertEqual(center.bubbleState.dots, [.failed])
    }

    func testHideDurations() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let evening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 21, minute: 40))!
        XCTAssertEqual(BubbleHide.hour.end(from: evening), evening + 3600)
        XCTAssertEqual(BubbleHide.today.end(from: evening, calendar: calendar), calendar.date(from: DateComponents(year: 2026, month: 12, day: 31))!)
        XCTAssertEqual(BubbleHide.untilShown.end(from: evening), .distantFuture)
    }

    private let t0 = Date(timeIntervalSince1970: 10_000)

    func testDotsAreUrgentFirstAndDropOldEndings() {
        let state = AgentBubbleState([(.done, t0 - 59), (.done, t0 - 61), (.working, nil), (.failed, t0 - 599), (.failed, t0 - 601), (.attention, nil)], now: t0)
        XCTAssertEqual(state.dots, [.attention, .working, .failed, .done])
        XCTAssertNil(state.visibleUntil, "일하는 세션이 있으면 치울 시각이 없다")
        XCTAssertTrue(state.isVisible(at: t0 + 9_999))
    }

    func testEndedSessionsKeepBubbleForAWhile() {
        let done = AgentBubbleState([(.done, t0)], now: t0)
        XCTAssertTrue(done.isVisible(at: t0 + 6.4))
        XCTAssertFalse(done.isVisible(at: t0 + 6.5))
        let failed = AgentBubbleState([(.done, t0), (.failed, t0 - 100)], now: t0)
        XCTAssertEqual(failed.urgent, .failed)
        XCTAssertEqual(failed.visibleUntil, t0 + 500)
        XCTAssertFalse(AgentBubbleState([], now: t0).isVisible(at: t0))
    }

    func testIdleSessionsHaveNoDot() {
        XCTAssertNil(SessionStatus.idle(stale: false).bubbleDot)
        XCTAssertNil(GeminiSessionStatus.idle(stale: true).bubbleDot)
        XCTAssertEqual(SessionStatus.needsDesktop("x").bubbleDot?.dot, .attention)
    }

    @MainActor func testGeminiFinishAndFailureReachBubble() {
        var clock = t0
        let center = GeminiCenter(now: { clock })
        func stop(_ reason: String? = nil) {
            center.receiveHook(GeminiHookEvent(name: "Stop", conversationId: "h1", terminationReason: reason, fullyIdle: true), requestId: UUID()) { _ in }
        }
        stop()
        XCTAssertEqual(center.finishedAt, t0)
        XCTAssertEqual(center.bubbleState.dots, [.done])
        clock += 5
        stop("ERROR")
        XCTAssertEqual(center.finishedAt, t0, "오류는 끝남 신호를 내지 않는다")
        XCTAssertEqual(center.bubbleState.dots, [.failed])
    }
}
