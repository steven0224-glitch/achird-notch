import XCTest
@testable import AchirdCore

final class DragTrackerTests: XCTestCase {
    func testEnterThenExit() {
        var t = DragTracker()
        XCTAssertEqual(t.move(inside: true), .entered)
        XCTAssertNil(t.move(inside: true))
        XCTAssertEqual(t.move(inside: false), .exited)
        XCTAssertNil(t.move(inside: false))
    }

    func testFinishOnlyOnceAndOnlyWhenInside() {
        var t = DragTracker()
        XCTAssertNil(t.finish(.dropped))
        _ = t.move(inside: true)
        XCTAssertEqual(t.finish(.dropped), .dropped)
        XCTAssertNil(t.finish(.exited))
    }

    /// 컨트롤러가 드롭 존을 직접 빠져나간 뒤(감시·숨김) 다음 드래그가 다시 진입해야 한다.
    func testResetLetsNextDragEnter() {
        var t = DragTracker()
        _ = t.move(inside: true)
        t.reset()
        XCTAssertEqual(t.move(inside: true), .entered)
    }
}
