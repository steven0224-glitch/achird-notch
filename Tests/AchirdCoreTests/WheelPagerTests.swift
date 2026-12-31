import XCTest
import CoreGraphics
@testable import AchirdCore

final class WheelPagerTests: XCTestCase {
    private typealias P = WheelPager

    /// 트랙패드 한 번(시작 → 변화들 → 끝 → 관성)에 한 페이지만.
    private func swipe(_ pager: inout WheelPager, dx: CGFloat = 0, dy: CGFloat = 0, steps: Int = 10, at t0: TimeInterval,
                       listCanScroll: Bool = false) -> [P.Outcome] {
        var out = [pager.feed(dx: 0, dy: 0, precise: true, phase: .began, time: t0, listCanScroll: listCanScroll)]
        for i in 1...steps {
            out.append(pager.feed(dx: dx, dy: dy, precise: true, phase: .changed, time: t0 + Double(i) * 0.01,
                                  listCanScroll: listCanScroll))
        }
        out.append(pager.feed(dx: 0, dy: 0, precise: true, phase: .ended, time: t0 + 0.2, listCanScroll: listCanScroll))
        for i in 0..<20 {
            out.append(pager.feed(dx: dx, dy: dy, precise: true, phase: .momentum, time: t0 + 0.21 + Double(i) * 0.01,
                                  listCanScroll: listCanScroll))
        }
        return out
    }

    private func turns(_ o: [P.Outcome]) -> [Int] {
        o.compactMap { if case .turn(let s) = $0 { s } else { nil } }
    }

    func testTrackpadSwipeTurnsOncePerGestureIncludingMomentum() {
        var p = WheelPager()
        let out = swipe(&p, dx: -8, at: 0)
        XCTAssertEqual(turns(out), [1])
        // 문턱(30)을 넘는 넷째 변화에서 넘기고, 나머지(관성 포함)는 삼킨다.
        XCTAssertEqual(out[4], .turn(1))
        XCTAssertTrue(out[5...].allSatisfy { $0 == .hold })
        // 다음 제스처는 다시 한 번.
        XCTAssertEqual(turns(swipe(&p, dx: 8, at: 1)), [-1])
    }

    func testVerticalTrackpadUsesSameRule() {
        var p = WheelPager()
        XCTAssertEqual(turns(swipe(&p, dy: -8, at: 0)), [1], "아래로 스크롤(음수) = 다음")
        XCTAssertEqual(turns(swipe(&p, dy: 8, at: 1)), [-1])
    }

    func testSmallSwipeDoesNotTurnAndMomentumNeverTurns() {
        var p = WheelPager()
        XCTAssertEqual(turns(swipe(&p, dx: -2, steps: 5, at: 0)), [])
    }

    func testDominantAxisDecides() {
        var p = WheelPager()
        XCTAssertEqual(turns(swipe(&p, dx: 4, dy: -9, at: 0)), [1])
    }

    func testWheelTurnsOncePerBurstThenAgainAfterQuietGap() {
        var p = WheelPager()
        var out: [P.Outcome] = []
        // 한 번 굴림: 0.03초 간격 10틱.
        for i in 0..<10 {
            out.append(p.feed(dx: 0, dy: -1, precise: false, phase: .none, time: Double(i) * 0.03, listCanScroll: false))
        }
        XCTAssertEqual(out.first, .turn(1), "한 칸이면 넘긴다")
        XCTAssertEqual(turns(out), [1])
        // 짧은 틈(잠금 안)은 같은 동작.
        XCTAssertEqual(p.feed(dx: 0, dy: -1, precise: false, phase: .none, time: 0.27 + P.wheelGestureGap - 0.01,
                              listCanScroll: false), .hold)
        // 조용한 틈 뒤 새 동작.
        XCTAssertEqual(p.feed(dx: 0, dy: 1, precise: false, phase: .none, time: 5, listCanScroll: false), .turn(-1))
    }

    func testPreciseWheelWithoutPhaseAccumulates() {
        var p = WheelPager()
        XCTAssertEqual(p.feed(dx: 0, dy: -10, precise: true, phase: .none, time: 0, listCanScroll: false), .hold)
        XCTAssertEqual(p.feed(dx: 0, dy: -10, precise: true, phase: .none, time: 0.02, listCanScroll: false), .hold)
        XCTAssertEqual(p.feed(dx: 0, dy: -10, precise: true, phase: .none, time: 0.04, listCanScroll: false), .turn(1))
    }

    /// 포인터 아래 목록이 그쪽으로 더 스크롤되면 목록이 이 동작 전체를 받는다(끝에 닿아도 이번 동작은 넘기지 않음).
    func testScrollableListTakesTheWholeGesture() {
        var p = WheelPager()
        let out = swipe(&p, dy: -8, at: 0, listCanScroll: true)
        XCTAssertTrue(out.allSatisfy { $0 == .pass }, "\(out)")
        // 같은 동작 중 목록이 끝에 닿아도(listCanScroll false) 계속 목록 몫.
        var q = WheelPager()
        _ = q.feed(dx: 0, dy: 0, precise: true, phase: .began, time: 0, listCanScroll: true)
        XCTAssertEqual(q.feed(dx: 0, dy: -8, precise: true, phase: .changed, time: 0.01, listCanScroll: true), .pass)
        for i in 2...10 {
            XCTAssertEqual(q.feed(dx: 0, dy: -8, precise: true, phase: .changed, time: Double(i) * 0.01,
                                  listCanScroll: false), .pass)
        }
        // 새 동작은 다시 판정: 목록이 끝이면 페이지.
        XCTAssertEqual(turns(swipe(&q, dy: -8, at: 1, listCanScroll: false)), [1])
    }

    func testHorizontalSwipeOverListStillPages() {
        var p = WheelPager()
        XCTAssertEqual(turns(swipe(&p, dx: -8, at: 0, listCanScroll: true)), [1])
    }

    func testZeroAndNonFiniteDeltasAreSafe() {
        var p = WheelPager()
        XCTAssertEqual(p.feed(dx: .nan, dy: .infinity, precise: true, phase: .none, time: 0, listCanScroll: false), .pass)
        XCTAssertEqual(p.feed(dx: 0, dy: 0, precise: false, phase: .none, time: 0.01, listCanScroll: false), .pass)
        XCTAssertEqual(p.feed(dx: 0, dy: -1, precise: false, phase: .none, time: 0.02, listCanScroll: false), .turn(1))
    }

    func testListCanScrollGeometry() {
        let doc = CGRect(x: 0, y: 0, width: 288, height: 300)
        // 뒤집힌 좌표(위가 0): 맨 위에 있을 때 위(+)로는 못 가고 아래(−)로는 간다.
        let top = CGRect(x: 0, y: 0, width: 288, height: 100)
        XCTAssertFalse(P.listCanScroll(visible: top, document: doc, flipped: true, deltaY: 5))
        XCTAssertTrue(P.listCanScroll(visible: top, document: doc, flipped: true, deltaY: -5))
        let bottom = CGRect(x: 0, y: 200, width: 288, height: 100)
        XCTAssertTrue(P.listCanScroll(visible: bottom, document: doc, flipped: true, deltaY: 5))
        XCTAssertFalse(P.listCanScroll(visible: bottom, document: doc, flipped: true, deltaY: -5))
        // 안 뒤집힌 좌표(위가 maxY): 맨 위 = 보이는 영역이 문서 위쪽 끝.
        let upTop = CGRect(x: 0, y: 200, width: 288, height: 100)
        XCTAssertFalse(P.listCanScroll(visible: upTop, document: doc, flipped: false, deltaY: 5))
        XCTAssertTrue(P.listCanScroll(visible: upTop, document: doc, flipped: false, deltaY: -5))
        // 내용이 영역보다 짧으면 어느 쪽으로도 못 간다. 세로 움직임이 없으면 목록 몫이 아니다.
        let short = CGRect(x: 0, y: 0, width: 288, height: 80)
        XCTAssertFalse(P.listCanScroll(visible: top, document: short, flipped: true, deltaY: -5))
        XCTAssertFalse(P.listCanScroll(visible: top, document: doc, flipped: true, deltaY: 0))
    }

    /// 넘기는 중 승인 카드가 열리면 남은 손동작이 그 카드를 밀어내지 않는다.
    func testConsumedGestureDoesNotTurnNewPage() {
        var p = WheelPager()
        _ = p.feed(dx: 0, dy: 0, precise: true, phase: .began, time: 0, listCanScroll: false)
        XCTAssertEqual(p.feed(dx: -20, dy: 0, precise: true, phase: .changed, time: 0.01, listCanScroll: false), .hold)
        p.consume()
        XCTAssertEqual(p.feed(dx: -40, dy: 0, precise: true, phase: .changed, time: 0.02, listCanScroll: false), .hold)
        XCTAssertEqual(turns(swipe(&p, dx: -8, at: 1)), [1], "새 동작은 넘긴다")
    }
}
