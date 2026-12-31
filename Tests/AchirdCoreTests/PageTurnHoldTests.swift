import XCTest
import CoreGraphics
@testable import AchirdCore

final class PageTurnHoldTests: XCTestCase {
    /// 화면 좌표(원점 좌하단). 노치 가운데 x 756, 화면 위 y 1117.
    private func body(_ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: 756 - w / 2, y: 1117 - h, width: w, height: h)
    }

    private lazy var page1 = body(512, 214)
    private lazy var page2 = body(592, 142)
    private lazy var page3 = body(624, 186)

    /// 컨트롤러 실측 재현: 1쪽에서 위 끝 아래 150 pt 에 포인터를 둔 채 휠로 2쪽(더 낮음)으로 넘긴다.
    func testShorterPageDoesNotPushPointerOut() {
        var hold = PageTurnHold()
        let p = CGPoint(x: 756, y: 1117 - 150)
        XCTAssertFalse(page2.contains(p), "재현 조건: 포인터가 새 모양 밖")
        hold.turned(from: page1, to: page2, pointer: p, wasInside: true)
        XCTAssertTrue(hold.contains(p, shape: page2), "넘긴 직후 그대로면 안")
        // 옛·새 모양 합집합 안에서 움직이는 동안은 안.
        XCTAssertTrue(hold.contains(CGPoint(x: 900, y: 1117 - 200), shape: page2))
        // 합집합 밖으로 나가면 보통 규칙으로 돌아가고, 다시 합집합에 들어와도 붙잡지 않는다.
        XCTAssertFalse(hold.contains(CGPoint(x: 756, y: 1117 - 240), shape: page2))
        XCTAssertFalse(hold.isActive)
        XCTAssertFalse(hold.contains(p, shape: page2))
        XCTAssertTrue(hold.contains(CGPoint(x: 756, y: 1117 - 50), shape: page2))
    }

    func testEnteringNewShapeEndsTheHold() {
        var hold = PageTurnHold()
        let p = CGPoint(x: 756, y: 1117 - 150)
        hold.turned(from: page1, to: page2, pointer: p, wasInside: true)
        XCTAssertTrue(hold.contains(CGPoint(x: 756, y: 1117 - 100), shape: page2))
        XCTAssertFalse(hold.isActive, "새 모양에 들어오면 붙잡기 끝")
        XCTAssertFalse(hold.contains(p, shape: page2), "그 뒤 새 모양 밖은 보통 규칙(밖)")
    }

    func testNoHoldWhenPointerWasNotInside() {
        var hold = PageTurnHold()
        let p = CGPoint(x: 756, y: 1117 - 150)
        hold.turned(from: page1, to: page2, pointer: p, wasInside: false)
        XCTAssertFalse(hold.isActive)
        XCTAssertFalse(hold.contains(p, shape: page2))
    }

    /// 끌기를 모양 밖에서 놓은 경우: 포인터가 움직이기 전까지는 안, 움직여 밖이면 보통 규칙.
    func testReleaseOutsideHoldsUntilPointerMoves() {
        var hold = PageTurnHold()
        let release = CGPoint(x: 756 - 400, y: 1117 - 60)
        XCTAssertFalse(page1.union(page2).contains(release))
        hold.turned(from: page1, to: page2, pointer: release, wasInside: true)
        XCTAssertTrue(hold.contains(release, shape: page2))
        XCTAssertTrue(hold.contains(CGPoint(x: release.x + PageTurnHold.stillTolerance, y: release.y), shape: page2),
                      "떨림 정도는 움직임이 아니다")
        XCTAssertFalse(hold.contains(CGPoint(x: release.x - 10, y: release.y), shape: page2))
        XCTAssertFalse(hold.isActive)
    }

    /// 연달아 넘기면 지나온 모양을 모두 합친다.
    func testSuccessiveTurnsAccumulate() {
        var hold = PageTurnHold()
        let p = CGPoint(x: 756, y: 1117 - 150)
        hold.turned(from: page1, to: page2, pointer: p, wasInside: true)
        hold.turned(from: page2, to: page3, pointer: p, wasInside: true)
        XCTAssertTrue(hold.contains(CGPoint(x: 756, y: 1117 - 205), shape: page3), "1쪽 높이(214) 안이면 아직 안")
        XCTAssertTrue(hold.isActive)
    }

    func testResetAndInsideWithoutHold() {
        var hold = PageTurnHold()
        XCTAssertTrue(hold.contains(CGPoint(x: 756, y: 1117 - 10), shape: page2))
        XCTAssertFalse(hold.contains(CGPoint(x: 756, y: 1117 - 150), shape: page2))
        hold.turned(from: page1, to: page2, pointer: CGPoint(x: 756, y: 1117 - 150), wasInside: true)
        hold.reset()
        XCTAssertFalse(hold.isActive)
        XCTAssertFalse(hold.contains(CGPoint(x: 756, y: 1117 - 150), shape: page2))
    }

    /// 탭을 눌러 낮은 쪽으로 넘긴 직후 같은 줄에서 다음 탭을 누르면 탭으로 친다.
    func testTabRowStaysPressableRightAfterTurningToShorterPage() {
        var echo = TabEcho()
        let y = page1.minY + NotchLayout.dotsBottomPadding + 10
        XCTAssertFalse(page2.contains(CGPoint(x: 756, y: y)), "재현 조건: 옛 탭 줄이 새 모양 밖")
        XCTAssertNil(echo.tab(at: CGPoint(x: 756, y: y), page: page2, count: 7, now: 0))
        echo.turned(from: page1, pointer: CGPoint(x: 756, y: y), at: 10)
        XCTAssertEqual(echo.tab(at: CGPoint(x: 756, y: y), page: page2, count: 7, now: 10.2), 3)
        XCTAssertEqual(echo.tab(at: CGPoint(x: 756 + 26, y: y), page: page2, count: 7, now: 10.2), 4)
        XCTAssertNil(echo.tab(at: CGPoint(x: 756 + 150, y: y), page: page2, count: 7, now: 10.2), "탭이 없는 옆 빈 곳은 보통 누름")
        XCTAssertNil(echo.tab(at: CGPoint(x: 756, y: y + 40), page: page2, count: 7, now: 10.2), "카드 자리는 보통 누름")
        XCTAssertNil(echo.tab(at: CGPoint(x: 756, y: y), page: page1, count: 7, now: 10.2), "높이가 같으면 탭 단추가 받는다")
        // 이어받은 자리에서 또 넘기면 그만큼 더 이어진다.
        echo.turned(from: page2, pointer: CGPoint(x: 756 + 26, y: y), at: 10.2)
        XCTAssertEqual(echo.tab(at: CGPoint(x: 756 + 26, y: y), page: page3, count: 7, now: 10.5), 4)
        XCTAssertNil(echo.tab(at: CGPoint(x: 756 + 26, y: y), page: page3, count: 7, now: 10.7), "0.4초 뒤에는 보통 누름")
    }

    func testWheelTurnAwayFromTabRowLeavesNoEcho() {
        var echo = TabEcho()
        echo.turned(from: page1, pointer: CGPoint(x: 756, y: 1117 - 100), at: 10)
        XCTAssertNil(echo.tab(at: CGPoint(x: 756, y: page1.minY + 14), page: page2, count: 7, now: 10.1))
    }
}
