import XCTest
import CoreGraphics
@testable import AchirdCore

final class NotchShapeGeometryTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 760, height: 240)
    private let notch = CGSize(width: 185, height: 32)
    private let collapsed = CGSize(width: 425, height: 32)
    private let expanded = CGSize(width: 640, height: 212)

    private func assertRect(_ a: CGRect, _ b: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.minX, b.minX, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(a.minY, b.minY, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(a.width, b.width, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(a.height, b.height, accuracy: 0.01, file: file, line: line)
    }

    func testPathBoundsCoverBodyAndEarsAtTopCenter() {
        let m = NotchShapeMetrics(width: 640, height: 212, earRadius: 19, bottomRadius: 24)
        let bounds = NotchShapeGeometry.path(m, in: canvas).boundingBoxOfPath
        // 몸통 640 은 캔버스 가운데(60…700), 귀가 양옆으로 19 씩 나간다.
        assertRect(bounds, CGRect(x: 41, y: 0, width: 678, height: 212))
    }

    /// 테두리 빛은 윗변(하드웨어 노치 쪽)을 긋지 않는다. 채움 모양은 같다.
    func testOpenPathSkipsOnlyTheTopEdge() {
        func closes(_ path: CGPath) -> Bool {
            var found = false
            path.applyWithBlock { if $0.pointee.type == .closeSubpath { found = true } }
            return found
        }
        let m = NotchShapeMetrics(width: 640, height: 212, earRadius: 19, bottomRadius: 24)
        let closed = NotchShapeGeometry.path(m, in: canvas), open = NotchShapeGeometry.path(m, in: canvas, closed: false)
        XCTAssertTrue(closes(closed))
        XCTAssertFalse(closes(open))
        assertRect(open.boundingBoxOfPath, closed.boundingBoxOfPath)
    }

    func testNoEarsMeansBoundsEqualBody() {
        let m = NotchShapeMetrics(width: 185, height: 32, earRadius: 0, bottomRadius: 10)
        let bounds = NotchShapeGeometry.path(m, in: canvas).boundingBoxOfPath
        assertRect(bounds, CGRect(x: 287.5, y: 0, width: 185, height: 32))
    }

    func testEarAndBottomRadiusAreCapped() {
        let c = NotchShapeMetrics(width: 40, height: 10, earRadius: 19, bottomRadius: 24).clamped
        XCTAssertEqual(c.earRadius, 5, accuracy: 0.001) // 높이의 절반
        // 연속 모서리 길이(반경 × 계수)가 남은 높이(10 − 5)를 넘지 않는다.
        XCTAssertEqual(c.bottomRadius * NotchShapeGeometry.continuousCornerExtent, 5, accuracy: 0.001)
        let wide = NotchShapeMetrics(width: 20, height: 200, earRadius: 6, bottomRadius: 24).clamped
        // 폭의 절반(10)이 더 작으면 그쪽으로 자른다.
        XCTAssertEqual(wide.bottomRadius * NotchShapeGeometry.continuousCornerExtent, 10, accuracy: 0.001)
        let bounds = NotchShapeGeometry.path(c, in: canvas).boundingBoxOfPath
        XCTAssertEqual(bounds.height, 10, accuracy: 0.01)
    }

    func testZeroNegativeOrNonFiniteSizeIsSafe() {
        let cases = [
            NotchShapeMetrics(width: 0, height: 0, earRadius: 6, bottomRadius: 10),
            NotchShapeMetrics(width: -5, height: 32, earRadius: 6, bottomRadius: 10),
            NotchShapeMetrics(width: .nan, height: 32, earRadius: 6, bottomRadius: 10),
            NotchShapeMetrics(width: 185, height: .infinity, earRadius: 6, bottomRadius: 10),
        ]
        for m in cases {
            XCTAssertTrue(NotchShapeGeometry.path(m, in: canvas).isEmpty, "\(m)")
            let c = m.clamped
            for v in [c.width, c.height, c.earRadius, c.bottomRadius] {
                XCTAssertTrue(v.isFinite && v >= 0, "\(m) → \(c)")
            }
        }
        // 반경만 이상해도 경로는 몸통 크기 그대로 그린다.
        let badRadii = NotchShapeMetrics(width: 185, height: 32, earRadius: -3, bottomRadius: .nan)
        let bounds = NotchShapeGeometry.path(badRadii, in: canvas).boundingBoxOfPath
        assertRect(bounds, CGRect(x: 287.5, y: 0, width: 185, height: 32))
    }

    func testTargetsPerState() {
        func t(_ s: NotchState) -> NotchShapeMetrics {
            NotchShapeMetrics.target(for: s, notch: notch, collapsed: collapsed, expanded: expanded)
        }
        XCTAssertEqual(t(.idle), NotchShapeMetrics(width: 185, height: 32, earRadius: 0, bottomRadius: 10))
        XCTAssertEqual(t(.collapsed(.music)), NotchShapeMetrics(width: 425, height: 32, earRadius: 6, bottomRadius: 10))
        XCTAssertEqual(t(.expanded(page: 1)), NotchShapeMetrics(width: 640, height: 212, earRadius: 19, bottomRadius: 24))
        XCTAssertEqual(t(.dropZone), t(.expanded(page: 0)))
    }

    /// 애니메이션이 지나는 중간값(접힘 → 펼침 직선 보간)에서 모양이 한 방향으로만 커진다.
    func testIntermediateShapesGrowMonotonically() {
        let a = NotchShapeMetrics.target(for: .idle, notch: notch, collapsed: collapsed, expanded: expanded)
        let b = NotchShapeMetrics.target(for: .expanded(page: 0), notch: notch, collapsed: collapsed, expanded: expanded)
        func lerp(_ x: CGFloat, _ y: CGFloat, _ t: CGFloat) -> CGFloat { x + (y - x) * t }
        var last = CGRect.zero
        for i in 0...20 {
            let t = CGFloat(i) / 20
            let m = NotchShapeMetrics(width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t),
                                      earRadius: lerp(a.earRadius, b.earRadius, t),
                                      bottomRadius: lerp(a.bottomRadius, b.bottomRadius, t))
            let r = NotchShapeGeometry.path(m, in: canvas).boundingBoxOfPath
            XCTAssertFalse(r.isEmpty, "t=\(t)")
            XCTAssertGreaterThanOrEqual(r.width, last.width - 0.001, "t=\(t)")
            XCTAssertGreaterThanOrEqual(r.height, last.height - 0.001, "t=\(t)")
            XCTAssertEqual(r.midX, canvas.midX, accuracy: 0.01, "t=\(t)")
            XCTAssertEqual(r.minY, 0, accuracy: 0.01, "t=\(t)")
            last = r
        }
    }

    func testRevealFollowsProgressMonotonically() {
        var last = NotchReveal(progress: -0.2, reduceMotion: false)
        XCTAssertEqual(last.opacity, 0)
        for i in -3...24 {
            let p = CGFloat(i) / 20 // −0.15 … 1.2 (스프링 넘침 포함)
            let r = NotchReveal(progress: p, reduceMotion: false)
            XCTAssertGreaterThanOrEqual(r.opacity, last.opacity, "p=\(p)")
            XCTAssertLessThanOrEqual(r.blur, last.blur, "p=\(p)")
            XCTAssertGreaterThanOrEqual(r.scale, last.scale, "p=\(p)")
            XCTAssertTrue((0...1).contains(r.opacity) && r.blur >= 0 && r.scale <= 1, "p=\(p)")
            last = r
        }
        XCTAssertEqual(NotchReveal(progress: 0, reduceMotion: false).opacity, 0)
        // 짧은 지연: 모양이 조금 커질 때까지는 보이지 않는다.
        XCTAssertEqual(NotchReveal(progress: 0.25, reduceMotion: false).opacity, 0)
        XCTAssertEqual(NotchReveal(progress: 1, reduceMotion: false),
                       NotchReveal(progress: 1.1, reduceMotion: false))
        XCTAssertEqual(NotchReveal(progress: 1, reduceMotion: false), NotchReveal(opacity: 1, blur: 0, scale: 1))
    }

    /// 날개는 좌우 따로: 몸통이 노치 가운데에서 왼쪽·오른쪽으로 다른 거리만큼 나간다.
    func testAsymmetricBodyExtendsEachSideSeparately() {
        let m = NotchShapeMetrics(left: 120, right: 200, height: 32, earRadius: 6, bottomRadius: 10)
        XCTAssertEqual(m.width, 320)
        let bounds = NotchShapeGeometry.path(m, in: canvas).boundingBoxOfPath
        assertRect(bounds, CGRect(x: 380 - 120 - 6, y: 0, width: 320 + 12, height: 32))
        // 대칭 생성자는 반씩 나눈다.
        XCTAssertEqual(NotchShapeMetrics(width: 640, height: 212, earRadius: 19, bottomRadius: 24),
                       NotchShapeMetrics(left: 320, right: 320, height: 212, earRadius: 19, bottomRadius: 24))
    }

    func testOneSidedBodyIsClampedPerSide() {
        let c = NotchShapeMetrics(left: -40, right: 100, height: 32, earRadius: 6, bottomRadius: 10).clamped
        XCTAssertEqual(c.left, 0)
        XCTAssertEqual(c.right, 100)
        XCTAssertTrue(NotchShapeGeometry.path(NotchShapeMetrics(left: .nan, right: 100, height: 32, earRadius: 6,
                                                                bottomRadius: 10), in: canvas).isEmpty)
        XCTAssertTrue(NotchShapeGeometry.path(NotchShapeMetrics(left: 0, right: 0, height: 32, earRadius: 6,
                                                                bottomRadius: 10), in: canvas).isEmpty)
    }

    func testTargetsWithFittedWingsAndPage() {
        let wings = NotchWingWidths(left: 36, right: 30)
        let page = CGSize(width: 512, height: 214)
        func t(_ s: NotchState) -> NotchShapeMetrics {
            NotchShapeMetrics.target(for: s, notch: notch, wings: wings, large: page)
        }
        XCTAssertEqual(t(.idle), NotchShapeMetrics(width: 185, height: 32, earRadius: 0, bottomRadius: 10))
        XCTAssertEqual(t(.collapsed(.music)),
                       NotchShapeMetrics(left: 92.5 + 36, right: 92.5 + 30, height: 32, earRadius: 6, bottomRadius: 10))
        XCTAssertEqual(t(.expanded(page: 2)), NotchShapeMetrics(width: 512, height: 214, earRadius: 19, bottomRadius: 24))
        XCTAssertEqual(t(.dropZone), t(.expanded(page: 0)))
        // 곡 변경 띠: 폭은 음악 날개와 같고 띠만큼 아래로 길다.
        let peek = t(.collapsed(.musicPeek)), music = t(.collapsed(.music))
        XCTAssertEqual(peek.left, music.left)
        XCTAssertEqual(peek.right, music.right)
        XCTAssertEqual(peek.height, 32 + NotchLayout.peekStripHeight)
        XCTAssertEqual(peek.earRadius, music.earRadius)
        // 날개가 없는 접힘은 하드웨어 노치 크기(귀만 다름).
        let bare = NotchShapeMetrics.target(for: .collapsed(.power), notch: notch, wings: .zero, large: page)
        XCTAssertEqual(bare.left, 92.5)
        XCTAssertEqual(bare.right, 92.5)
    }

    func testShadowOnlyWhenLarge() {
        typealias G = NotchShapeGeometry
        XCTAssertEqual(G.shadowOpacity(for: .idle, hovering: true), 0)
        XCTAssertEqual(G.shadowOpacity(for: .collapsed(.music), hovering: true), 0)
        XCTAssertEqual(G.shadowOpacity(for: .expanded(page: 1), hovering: false), 0.3)
        XCTAssertEqual(G.shadowOpacity(for: .expanded(page: 1), hovering: true), 0.55)
        XCTAssertEqual(G.shadowOpacity(for: .dropZone, hovering: false), 0.3)
        // 패널 여유가 그림자 번짐(반경의 두 배)을 덮어 잘리지 않는다.
        XCTAssertGreaterThanOrEqual(G.panelMargin, 2 * G.shadowRadius)
    }

    func testPrehoverWidensOnlySmallShapes() {
        let wings = NotchWingWidths(left: 36, right: 30)
        let page = CGSize(width: 512, height: 214)
        func t(_ s: NotchState, _ p: Bool) -> NotchShapeMetrics {
            .target(for: s, notch: notch, wings: wings, large: page, prehover: p)
        }
        for s: NotchState in [.idle, .collapsed(.music)] {
            let plain = t(s, false), bumped = t(s, true)
            XCTAssertEqual(bumped.left - plain.left, 3.5)
            XCTAssertEqual(bumped.right - plain.right, 3.5)
            XCTAssertEqual(bumped.height, plain.height)
            XCTAssertEqual(bumped.earRadius, plain.earRadius)
        }
        for s: NotchState in [.expanded(page: 0), .dropZone] { XCTAssertEqual(t(s, true), t(s, false)) }
        XCTAssertEqual(t(.collapsed(.music), false),
                       NotchShapeMetrics.target(for: .collapsed(.music), notch: notch, wings: wings, large: page))
    }

    func testReduceMotionRevealIsFadeOnly() {
        var last = -1.0
        for i in -2...22 {
            let r = NotchReveal(progress: CGFloat(i) / 20, reduceMotion: true)
            XCTAssertEqual(r.blur, 0)
            XCTAssertEqual(r.scale, 1)
            XCTAssertGreaterThanOrEqual(r.opacity, last)
            last = r.opacity
        }
        XCTAssertEqual(NotchReveal(progress: 0, reduceMotion: true).opacity, 0)
        XCTAssertEqual(NotchReveal(progress: 1, reduceMotion: true).opacity, 1)
    }
}
