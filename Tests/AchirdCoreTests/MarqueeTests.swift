import XCTest
@testable import AchirdCore

final class MarqueeTests: XCTestCase {
    func testOverflowsOnlyWhenWiderThanSpace() {
        XCTAssertFalse(Marquee.overflows(textWidth: 120, available: 206))
        XCTAssertFalse(Marquee.overflows(textWidth: 206, available: 206))
        // 반올림 차이(0.5 pt 이하)는 넘침이 아니다. 짧은 글을 흘리지 않게.
        XCTAssertFalse(Marquee.overflows(textWidth: 206.4, available: 206))
        XCTAssertTrue(Marquee.overflows(textWidth: 207, available: 206))
        // 아직 칸 폭을 못 쟀으면(0) 흘리지 않는다.
        XCTAssertFalse(Marquee.overflows(textWidth: 300, available: 0))
    }

    func testOffsetWaitsThenScrollsOneLoopAndRepeats() {
        let width: CGFloat = 280, delay: TimeInterval = 3
        let loop = width + Marquee.gap
        let travel = TimeInterval(loop / Marquee.speed)
        XCTAssertEqual(Marquee.offset(elapsed: 0, textWidth: width, delay: delay), 0)
        XCTAssertEqual(Marquee.offset(elapsed: 2.9, textWidth: width, delay: delay), 0)
        XCTAssertEqual(Marquee.offset(elapsed: 4, textWidth: width, delay: delay), Marquee.speed, accuracy: 0.001)
        XCTAssertEqual(Marquee.offset(elapsed: delay + travel - 0.001, textWidth: width, delay: delay), loop, accuracy: 0.1)
        // 한 바퀴(두 번째 벌이 첫 벌 자리에 옴)가 끝나면 0 으로 돌아가 다시 기다린다.
        XCTAssertEqual(Marquee.offset(elapsed: delay + travel + 1, textWidth: width, delay: delay), 0)
        XCTAssertEqual(Marquee.offset(elapsed: 2 * (delay + travel) + delay + 1, textWidth: width, delay: delay),
                       Marquee.speed, accuracy: 0.001)
    }

    func testOffsetIsZeroForBadInput() {
        XCTAssertEqual(Marquee.offset(elapsed: -5, textWidth: 280, delay: 3), 0)
        XCTAssertEqual(Marquee.offset(elapsed: 10, textWidth: 0, delay: 3), 0)
        XCTAssertEqual(Marquee.offset(elapsed: 4, textWidth: 280, delay: 0), 4 * Marquee.speed, accuracy: 0.001)
    }
}
