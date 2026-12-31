import XCTest
import CoreGraphics
@testable import AchirdCore

final class PageStripTests: XCTestCase {
    /// 기본 위젯 구성의 세 페이지.
    private let strip = PageStrip(sizes: [CGSize(width: 512, height: 214), CGSize(width: 592, height: 199),
                                          CGSize(width: 624, height: 209)])

    func testCentersFollowVariableWidths() {
        XCTAssertEqual(strip.totalWidth, 1728)
        XCTAssertEqual(strip.center(of: 0), 256)
        XCTAssertEqual(strip.center(of: 1), 512 + 296)
        XCTAssertEqual(strip.center(of: 2), 512 + 592 + 312)
        XCTAssertEqual(strip.center(of: -4), strip.center(of: 0))
        XCTAssertEqual(strip.center(of: 9), strip.center(of: 2))
    }

    func testSizeInterpolatesBetweenNeighbours() {
        XCTAssertEqual(strip.size(atCenter: strip.center(of: 1)), CGSize(width: 592, height: 199))
        let mid = (strip.center(of: 0) + strip.center(of: 1)) / 2
        let s = strip.size(atCenter: mid)
        XCTAssertEqual(s.width, 552, accuracy: 0.001)
        XCTAssertEqual(s.height, 206.5, accuracy: 0.001)
        // 첫·끝 사이에서도 같은 거리에서 같은 몸통 크기. 양방향에서 같은 가운데를 본다.
        let seam = (strip.center(of: 0) + strip.center(of: 2) - strip.totalWidth) / 2
        let expected = CGSize(width: 568, height: 211.5)
        XCTAssertEqual(strip.size(atCenter: seam), expected)
        XCTAssertEqual(strip.size(atCenter: seam + strip.totalWidth), expected)
    }

    func testDraggingMovesCenterOneToOneInside() {
        // 왼쪽으로 끌면(음수) 다음 페이지 쪽으로.
        XCTAssertEqual(strip.center(page: 1, translation: -100), strip.center(of: 1) + 100)
        XCTAssertEqual(strip.center(page: 1, translation: 100), strip.center(of: 1) - 100)
        XCTAssertEqual(strip.center(page: 1, translation: .nan), strip.center(of: 1))
    }

    func testDragCanReachWrappedNeighboursWithoutPassingThem() {
        let beforeFirst = strip.center(of: 2) - strip.totalWidth
        let afterLast = strip.center(of: 0) + strip.totalWidth
        XCTAssertEqual(strip.center(page: 0, translation: 50), strip.center(of: 0) - 50)
        XCTAssertEqual(strip.center(page: 2, translation: -50), strip.center(of: 2) + 50)
        XCTAssertEqual(strip.center(page: 0, translation: 2_000), beforeFirst)
        XCTAssertEqual(strip.center(page: 2, translation: -2_000), afterLast)
        XCTAssertEqual(strip.size(atCenter: beforeFirst), strip.sizes[2])
        XCTAssertEqual(strip.size(atCenter: afterLast), strip.sizes[0])
    }

    func testSinglePageKeepsItsEdgeResistance() {
        let strip = PageStrip(sizes: [CGSize(width: 512, height: 214)])
        var last: CGFloat = 0
        for t in stride(from: 20 as CGFloat, through: 2000, by: 60) {
            let moved = strip.center(of: 0) - strip.center(page: 0, translation: t)
            XCTAssertGreaterThan(moved, last, "t=\(t)")
            XCTAssertLessThan(moved, t, "저항이 있어 손가락보다 덜 움직인다 t=\(t)")
            XCTAssertLessThan(moved, 512, "페이지 너비를 넘지 않는다 t=\(t)")
            last = moved
        }
        let pastEnd = strip.center(page: 0, translation: -100) - strip.center(of: 0)
        XCTAssertGreaterThan(pastEnd, 0)
        XCTAssertLessThan(pastEnd, 100)
        XCTAssertEqual(PageStrip.rubberBand(0, dimension: 500), 0)
        XCTAssertEqual(PageStrip.rubberBand(50, dimension: 0), 0)
    }

    func testReleasePicksPageByDistance() {
        let far = 592 * PageStrip.swipeDistanceFraction + 1
        XCTAssertEqual(strip.targetPage(from: 1, translation: -far, velocity: 0), 2)
        XCTAssertEqual(strip.targetPage(from: 1, translation: far, velocity: 0), 0)
        XCTAssertEqual(strip.targetPage(from: 1, translation: -(far - 2), velocity: 0), 1)
    }

    func testReleasePicksPageByVelocityInDragDirection() {
        let fast = PageStrip.swipeVelocity + 1
        XCTAssertEqual(strip.targetPage(from: 1, translation: -20, velocity: -fast), 2)
        XCTAssertEqual(strip.targetPage(from: 1, translation: 20, velocity: fast), 0)
        // 끈 방향과 반대로 튕기면 제자리.
        XCTAssertEqual(strip.targetPage(from: 1, translation: -20, velocity: fast), 1)
        XCTAssertEqual(strip.targetPage(from: 1, translation: -20, velocity: -(fast - 2)), 1)
    }

    func testReleaseStaysInsideRangeAndIsSafe() {
        XCTAssertEqual(strip.targetPage(from: 0, translation: 400, velocity: 2000), 2)
        XCTAssertEqual(strip.targetPage(from: 2, translation: -400, velocity: -2000), 0)
        let five = PageStrip(sizes: Array(repeating: CGSize(width: 300, height: 120), count: 5))
        XCTAssertEqual(five.targetPage(from: 0, translation: 90, velocity: 0), 4)
        XCTAssertEqual(five.targetPage(from: 4, translation: -10, velocity: -500), 0)
        XCTAssertEqual(five.targetPage(from: 4, translation: -10, velocity: 0), 4)
        let single = PageStrip(sizes: [CGSize(width: 320, height: 150)])
        XCTAssertEqual(single.targetPage(from: 0, translation: 400, velocity: 2000), 0)
        XCTAssertEqual(strip.targetPage(from: 1, translation: 0, velocity: -2000), 1)
        XCTAssertEqual(strip.targetPage(from: 1, translation: .nan, velocity: .nan), 1)
        XCTAssertEqual(strip.targetPage(from: 7, translation: 0, velocity: 0), 2)
        // 한 번 놓으면 한 페이지만.
        XCTAssertEqual(strip.targetPage(from: 0, translation: -1500, velocity: -5000), 1)
        let empty = PageStrip(sizes: [])
        XCTAssertEqual(empty.targetPage(from: 0, translation: -400, velocity: 0), 0)
        XCTAssertEqual(empty.size(atCenter: 10), .zero)
        XCTAssertEqual(empty.center(page: 0, translation: 50), 0)
        let zero = PageStrip(sizes: [.zero, .zero])
        XCTAssertEqual(zero.size(atCenter: 0), .zero)
    }
}
