import XCTest
import CoreGraphics
@testable import AchirdCore

final class NotchGeometryTests: XCTestCase {
    func testNotchBetweenAuxAreas() {
        let r = NotchGeometry.notchRect(
            screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeAreaTop: 32,
            leftAux: CGRect(x: 0, y: 1085, width: 771, height: 32),
            rightAux: CGRect(x: 957, y: 1085, width: 771, height: 32))
        XCTAssertEqual(r.rect, CGRect(x: 771, y: 1085, width: 186, height: 32))
        XCTAssertTrue(r.hasNotch)
    }

    func testNoNotchFallsBackToCenteredPill() {
        let r = NotchGeometry.notchRect(
            screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440), safeAreaTop: 0,
            leftAux: nil, rightAux: nil)
        XCTAssertEqual(r.rect, CGRect(x: 1187.5, y: 1408, width: 185, height: 32))
        XCTAssertFalse(r.hasNotch)
    }

    func testMenuBarAXVerticalSpanSeparatesStackedMonitors() {
        let primaryMaxY: CGFloat = 982
        let builtIn = NotchGeometry.menuBarAXVerticalSpan(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), primaryMaxY: primaryMaxY, notchHeight: 32)
        let above = NotchGeometry.menuBarAXVerticalSpan(
            screenFrame: CGRect(x: 0, y: 982, width: 2560, height: 1440), primaryMaxY: primaryMaxY, notchHeight: 32)
        let below = NotchGeometry.menuBarAXVerticalSpan(
            screenFrame: CGRect(x: 0, y: -1440, width: 2560, height: 1440), primaryMaxY: primaryMaxY, notchHeight: 32)
        XCTAssertTrue(builtIn.contains(0))
        XCTAssertFalse(builtIn.contains(-1440))
        XCTAssertFalse(builtIn.contains(982))
        XCTAssertTrue(above.contains(-1440))
        XCTAssertTrue(below.contains(982))
    }
}
