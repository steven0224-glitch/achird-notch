import XCTest
import CoreGraphics
@testable import AchirdCore

final class SatelliteLayoutTests: XCTestCase {
    /// 첫 거품은 몸통 왼쪽 끝에서 5 pt 떨어지고, 다음 거품마다 지름 26 + 간격 5 씩 바깥으로.
    func testBubbleCentersStepOutFromShapeEdge() {
        XCTAssertEqual(SatelliteLayout.diameter, 26)
        XCTAssertEqual(SatelliteLayout.gap, 5)
        XCTAssertEqual(SatelliteLayout.centerDistance(index: 0, shapeLeft: 100), 118)
        XCTAssertEqual(SatelliteLayout.centerDistance(index: 1, shapeLeft: 100), 149)
        XCTAssertEqual(SatelliteLayout.centerDistance(index: 2, shapeLeft: 100), 180)
    }

    /// 전체 폭: 노치 가운데에서 맨 바깥 거품 왼쪽 끝까지(날개 포함). 거품이 없으면 몸통 그대로.
    func testExtentIncludesWingAndBubbles() {
        XCTAssertEqual(SatelliteLayout.extent(count: 0, shapeLeft: 100), 100)
        XCTAssertEqual(SatelliteLayout.extent(count: 1, shapeLeft: 100), 131)
        XCTAssertEqual(SatelliteLayout.extent(count: 3, shapeLeft: 100), 193)
        // 날개가 넓어지면 거품도 그만큼 바깥으로.
        XCTAssertEqual(SatelliteLayout.extent(count: 3, shapeLeft: 140) - SatelliteLayout.extent(count: 3, shapeLeft: 100), 40)
    }

    /// 화면 좌표(원점 좌하단): 노치 왼쪽에 나란히, 세로는 노치 높이 띠의 가운데. 몸통과 거품 사이·거품끼리 5 pt.
    func testScreenRectsSitLeftOfShapeOnNotchRow() {
        let notch = CGRect(x: 600, y: 900, width: 200, height: 32) // 위 끝 932 = 화면 위.
        let rects = SatelliteLayout.rects(count: 2, shapeLeft: 150, notchRect: notch)
        XCTAssertEqual(rects, [CGRect(x: 519, y: 903, width: 26, height: 26),
                               CGRect(x: 488, y: 903, width: 26, height: 26)])
        XCTAssertEqual(rects[0].maxX, notch.midX - 150 - 5)
        XCTAssertEqual(rects[0].minX - rects[1].maxX, 5)
        XCTAssertEqual(rects[0].midY, notch.maxY - notch.height / 2)
        XCTAssertEqual(SatelliteLayout.rects(count: 0, shapeLeft: 150, notchRect: notch), [])
    }

    /// 포인터 아래 거품(클릭 통과·도움말이 함께 쓴다): 거품 사각형 안만 잡고 넓히지 않는다.
    /// 거품 사이 틈, 거품 위아래 빈 곳, 노치 줄 바로 아래(메뉴바 밖)는 거품이 아니다.
    func testBubbleIndexUnderPointer() {
        let notch = CGRect(x: 600, y: 900, width: 200, height: 32)
        let rects = SatelliteLayout.rects(count: 2, shapeLeft: 150, notchRect: notch) // x 519–545, 488–514 · y 903–929
        XCTAssertEqual(SatelliteLayout.index(at: CGPoint(x: 532, y: 916), in: rects), 0)
        XCTAssertEqual(SatelliteLayout.index(at: CGPoint(x: 501, y: 916), in: rects), 1)
        XCTAssertNil(SatelliteLayout.index(at: CGPoint(x: 516.5, y: 916), in: rects), "거품 사이 5 pt 틈")
        XCTAssertNil(SatelliteLayout.index(at: CGPoint(x: 532, y: 930.5), in: rects), "거품 위 빈 곳")
        XCTAssertNil(SatelliteLayout.index(at: CGPoint(x: 532, y: 902.5), in: rects), "거품 아래 빈 곳")
        XCTAssertNil(SatelliteLayout.index(at: CGPoint(x: 532, y: 899), in: rects), "노치 줄 밑(메뉴바 아래 띠)")
        XCTAssertNil(SatelliteLayout.index(at: CGPoint(x: 532, y: 916), in: []))
    }

    func testWaitingLabelAcceptsHoverAcrossItsFullWidthAndMovesOuterBubble() {
        let notch = CGRect(x: 600, y: 900, width: 200, height: 32)
        let rects = SatelliteLayout.rects(widths: [26, 150, 26], shapeLeft: 150, notchRect: notch)
        XCTAssertEqual(rects[1], CGRect(x: 364, y: 903, width: 150, height: 26))
        for x in [365, 439, 513] {
            XCTAssertEqual(SatelliteLayout.index(at: CGPoint(x: x, y: 916), in: rects), 1)
        }
        XCTAssertNil(SatelliteLayout.index(at: CGPoint(x: 361, y: 916), in: rects))
        XCTAssertEqual(rects[2].maxX, rects[1].minX - SatelliteLayout.gap)
        XCTAssertEqual(SatelliteLayout.widestExtent(notch: notch.size, waitingLabelWidth: 150)
                        - SatelliteLayout.widestExtent(notch: notch.size), 150 - SatelliteLayout.diameter)
    }

    /// 거품 자리(= 클릭 통과 경계)는 세로로 노치 높이 줄 안에 든다. 높이 32 노치에서도 메뉴바 아래로 나가지 않는다.
    func testBubbleRectsStayInsideNotchRow() {
        for height: CGFloat in [32, 37, 26] {
            let notch = CGRect(x: 600, y: 900, width: 200, height: height)
            for r in SatelliteLayout.rects(count: SatelliteLayout.maxCount, shapeLeft: 150, notchRect: notch) {
                XCTAssertGreaterThanOrEqual(r.minY, notch.minY, "높이 \(height)")
                XCTAssertLessThanOrEqual(r.maxY, notch.maxY, "높이 \(height)")
            }
        }
    }

    /// 패널이 덮어야 할 거품 폭: 거품 7개(카메라·마이크·잠자기 방지·Claude·Gemini·GPT·타이머)가 가장 넓은 왼쪽 날개(내용 상한) 옆에 붙은 경우.
    func testWidestExtentIsSevenBubblesBesideWidestWing() {
        XCTAssertEqual(SatelliteLayout.maxCount, 7)
        let notch = CGSize(width: 185, height: 32)
        let wing = NotchLayout.wingWidth(content: NotchLayout.wingMaxContentWidth)
        XCTAssertEqual(SatelliteLayout.widestExtent(notch: notch), 92.5 + wing + 7 * (26 + 5))
        XCTAssertEqual(SatelliteLayout.widestExtent(notch: notch), 465.5)
    }

    /// 앞 앱의 메뉴가 길면 바깥 거품부터 빼고, 답을 기다리는 거품은 남긴다.
    func testBubblesYieldToLongMenus() {
        func fit(_ keeps: [Bool], room: CGFloat?) -> [Int] {
            SatelliteLayout.fitting(widths: [26, 26, 90], keeps: keeps, shapeLeft: 100, room: room)
        }
        let all = 100 + 5 + 26 + 5 + 26 + 5 + 90 + SatelliteLayout.gap
        XCTAssertEqual(fit([false, false, false], room: nil), [0, 1, 2])
        XCTAssertEqual(fit([false, false, false], room: all), [0, 1, 2])
        XCTAssertEqual(fit([false, false, false], room: all - 1), [0, 1])
        XCTAssertEqual(fit([false, false, true], room: all - 1), [0, 2])
        XCTAssertEqual(fit([false, false, true], room: 0), [2])
        XCTAssertEqual(SatelliteLayout.fitting(widths: [], keeps: [], shapeLeft: 100, room: 0), [])
    }

    /// 나란한 Claude·Gemini 원만 겹친다. 이름 캡슐이나 다른 거품과는 떨어진다.
    func testAgentCirclesOverlap() {
        XCTAssertEqual(SatelliteLayout.gaps(kinds: [.gemini, .claude, .timer], widths: [26, 26, 26]), [5, -6, 5])
        XCTAssertEqual(SatelliteLayout.gaps(kinds: [.gemini, .claude], widths: [26, 90]), [5, 5])
        XCTAssertEqual(SatelliteLayout.gaps(kinds: [.camera, .claude], widths: [26, 26]), [5, 5])
        let rects = SatelliteLayout.rects(widths: [26, 26], gaps: [5, -6], shapeLeft: 100, notchRect: CGRect(x: 400, y: 0, width: 200, height: 32))
        XCTAssertEqual(rects.map(\.minX), [369, 349])
        XCTAssertEqual(SatelliteLayout.fitting(widths: [26, 26], gaps: [5, -6], keeps: [false, false], shapeLeft: 100, room: 156), [0, 1])
        XCTAssertEqual(SatelliteLayout.fitting(widths: [26, 26], gaps: [5, -6], keeps: [false, false], shapeLeft: 100, room: 155), [0])
    }

    /// 겹친 자리에서는 앞에 보이는 거품을 고른다.
    func testOverlapPicksTheBubbleInFront() {
        let rects = SatelliteLayout.rects(widths: [26, 26], gaps: [SatelliteLayout.gap, -SatelliteLayout.agentOverlap], shapeLeft: 100, notchRect: CGRect(x: 0, y: 0, width: 200, height: 32))
        let shared = CGPoint(x: rects[0].minX + 3, y: rects[0].midY)
        XCTAssertTrue(rects[1].contains(shared))
        XCTAssertEqual(SatelliteLayout.index(at: shared, in: rects), 0)
        XCTAssertEqual(SatelliteLayout.index(at: shared, in: rects, inFront: [false, true]), 1)
        XCTAssertEqual(SatelliteLayout.index(at: shared, in: rects, inFront: [true, true]), 0)
        XCTAssertNil(SatelliteLayout.index(at: .zero, in: rects, inFront: [true, true]))
    }
}
