import XCTest
import CoreGraphics
@testable import AchirdCore

final class NotchLayoutTests: XCTestCase {
    private let notch = CGSize(width: 185, height: 32)

    func testWingIsContentPlusInnerAndOuterPadding() {
        XCTAssertEqual(NotchLayout.wingWidth(content: 20), 20 + NotchLayout.wingInnerPadding + NotchLayout.wingOuterPadding)
        XCTAssertEqual(NotchLayout.wingWidth(content: 20), 36)
    }

    func testEmptySideHasNoWing() {
        for v: CGFloat in [0, -3, .nan, .infinity, -.infinity] {
            XCTAssertEqual(NotchLayout.wingWidth(content: v), 0, "\(v)")
        }
    }

    func testWingContentIsCapped() {
        let cap = NotchLayout.wingMaxContentWidth
        XCTAssertEqual(NotchLayout.wingWidth(content: 1000), cap + NotchLayout.wingInnerPadding + NotchLayout.wingOuterPadding)
        XCTAssertEqual(NotchLayout.wingWidth(content: cap + 1), NotchLayout.wingWidth(content: cap))
    }

    func testWingWidthsAreIndependentPerSide() {
        let w = NotchWingWidths(leftContent: 20, rightContent: 0)
        XCTAssertEqual(w, NotchWingWidths(left: 36, right: 0))
        XCTAssertEqual(NotchWingWidths(leftContent: 15, rightContent: 61), NotchWingWidths(left: 31, right: 77))
    }

    /// 접힌 몸통 높이: 노치 높이, 곡 변경 띠가 있으면 띠 높이를 더한다.
    func testCollapsedHeightAddsPeekStrip() {
        XCTAssertEqual(NotchLayout.collapsedHeight(notch: notch, activity: .music), 32)
        XCTAssertEqual(NotchLayout.collapsedHeight(notch: notch, activity: .power), 32)
        XCTAssertEqual(NotchLayout.collapsedHeight(notch: notch, activity: .musicPeek), 32 + NotchLayout.peekStripHeight)
        XCTAssertEqual(NotchLayout.collapsedHeight(notch: notch, activity: .musicPeek), 54)
        XCTAssertEqual(NotchLayout.collapsedHeight(notch: CGSize(width: 185, height: CGFloat.nan), activity: .musicPeek),
                       NotchLayout.peekStripHeight)
    }

    /// 1쪽(음악 300×152 + 배터리 180×141): 너비 = 합 + 간격 + 좌우 여백, 높이 = 노치 + 간격 + 가장 높은 카드 + 탭 줄.
    func testPageSizeFitsWidgets() {
        let s = NotchLayout.pageSize(widgets: [CGSize(width: 300, height: 152), CGSize(width: 180, height: 141)],
                                     notch: notch, showsDots: true, maxWidth: 640)
        XCTAssertEqual(s.width, 300 + 8 + 180 + 2 * NotchLayout.pagePadding)
        XCTAssertEqual(s.width, 504)
        XCTAssertEqual(s.height, 32 + NotchLayout.contentTopGap + 152 + NotchLayout.dotsGap + NotchLayout.dotsHeight
                       + NotchLayout.dotsBottomPadding)
        XCTAssertEqual(s.height, 218)
    }

    func testDotsTakeSpaceOnlyWhenShown() {
        let widgets = [CGSize(width: 300, height: 152)]
        let with = NotchLayout.pageSize(widgets: widgets, notch: notch, showsDots: true, maxWidth: 640)
        let without = NotchLayout.pageSize(widgets: widgets, notch: notch, showsDots: false, maxWidth: 640)
        XCTAssertEqual(without.height, 32 + 6 + 152 + NotchLayout.pagePadding)
        XCTAssertGreaterThan(with.height, without.height)
        XCTAssertEqual(with.width, without.width)
    }

    func testPageWidthIsAtLeastNotchPlusEars() {
        let min = notch.width + 2 * NotchShapeGeometry.largeEarRadius
        XCTAssertEqual(NotchLayout.minExpandedWidth(notch: notch), min)
        let small = NotchLayout.pageSize(widgets: [CGSize(width: 100, height: 50)], notch: notch, showsDots: false,
                                         maxWidth: 640)
        XCTAssertEqual(small.width, notch.width + 2 * NotchLayout.headerMinimumSide)
        let capped = NotchLayout.pageSize(widgets: [], notch: notch, showsDots: true, maxWidth: notch.width + 88)
        XCTAssertEqual(capped.width, notch.width + 88)
        // 상한이 하한보다 작은 화면에서도 하한을 지킨다.
        let tiny = NotchLayout.pageSize(widgets: [CGSize(width: 300, height: 50)], notch: notch, showsDots: false,
                                        maxWidth: 100)
        XCTAssertEqual(tiny.width, min)
    }

    func testPageWidthIsCapped() {
        let s = NotchLayout.pageSize(widgets: Array(repeating: CGSize(width: 300, height: 100), count: 3), notch: notch,
                                     showsDots: false, maxWidth: 640)
        XCTAssertEqual(s.width, 640)
        XCTAssertEqual(NotchLayout.maxExpandedWidth(screenWidth: 1512), 640)
        XCTAssertEqual(NotchLayout.maxExpandedWidth(screenWidth: 600), 540, accuracy: 0.001)
    }

    func testPageSizeIsSafeForEmptyAndBadSizes() {
        let empty = NotchLayout.pageSize(widgets: [], notch: notch, showsDots: false, maxWidth: 640)
        let headerWidth = notch.width + 2 * NotchLayout.headerMinimumSide
        XCTAssertEqual(empty, CGSize(width: headerWidth, height: 32 + 6 + 8))
        let bad = NotchLayout.pageSize(widgets: [CGSize(width: CGFloat.nan, height: -5), CGSize(width: 100, height: CGFloat.infinity)],
                                       notch: notch, showsDots: false, maxWidth: 640)
        XCTAssertTrue(bad.width.isFinite && bad.height.isFinite, "\(bad)")
        // 이상한 값은 0 으로: 100 + 간격 + 여백, 높이는 카드 0.
        XCTAssertEqual(bad, CGSize(width: max(100 + 8 + 16, headerWidth), height: 46))
        let zeroNotch = NotchLayout.pageSize(widgets: [], notch: .zero, showsDots: true, maxWidth: 0)
        XCTAssertTrue(zeroNotch.width >= 0 && zeroNotch.height >= 0)
    }

    /// 드롭 존: 점선 안 글자 + 안쪽 여백 + 페이지 여백. 글자가 작으면 노치 + 귀 너비.
    func testDropZoneFitsItsLabel() {
        let s = NotchLayout.dropZoneSize(content: CGSize(width: 94, height: 37), notch: notch, maxWidth: 640)
        XCTAssertEqual(s.width, NotchLayout.minExpandedWidth(notch: notch))
        XCTAssertEqual(s.height, 32 + 6 + 37 + 2 * NotchLayout.dropLabelInset.height + NotchLayout.pagePadding)
        let wide = NotchLayout.dropZoneSize(content: CGSize(width: 300, height: 37), notch: notch, maxWidth: 640)
        XCTAssertEqual(wide.width, 300 + 2 * (NotchLayout.dropLabelInset.width + NotchLayout.pagePadding))
        let bad = NotchLayout.dropZoneSize(content: CGSize(width: CGFloat.nan, height: -1), notch: notch, maxWidth: 640)
        XCTAssertTrue(bad.width.isFinite && bad.height.isFinite && bad.height > 0)
    }
}
