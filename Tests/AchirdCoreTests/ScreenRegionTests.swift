import XCTest
@testable import AchirdCore

final class ScreenRegionTests: XCTestCase {
    private let screen = CGSize(width: 1440, height: 900)

    func testSelectionNormalizesAnyDragDirection() {
        let a = CGPoint(x: 300, y: 500), b = CGPoint(x: 100, y: 200)
        XCTAssertEqual(ScreenRegion.selection(from: a, to: b), CGRect(x: 100, y: 200, width: 200, height: 300))
        XCTAssertEqual(ScreenRegion.selection(from: b, to: a), CGRect(x: 100, y: 200, width: 200, height: 300))
    }

    func testViewRectBecomesTopLeftDisplayRect() {
        // 뷰 좌표는 원점이 왼쪽 아래, 캡처 좌표는 왼쪽 위다.
        XCTAssertEqual(ScreenRegion.captureRect(forSelection: CGRect(x: 0, y: 0, width: 100, height: 50), screenSize: screen),
                       CGRect(x: 0, y: 850, width: 100, height: 50))
        XCTAssertEqual(ScreenRegion.captureRect(forSelection: CGRect(x: 200, y: 600, width: 300, height: 100), screenSize: screen),
                       CGRect(x: 200, y: 200, width: 300, height: 100))
    }

    func testSelectionIsClampedToScreen() {
        let rect = ScreenRegion.captureRect(forSelection: CGRect(x: -50, y: -20, width: 200, height: 100), screenSize: screen)
        XCTAssertEqual(rect, CGRect(x: 0, y: 820, width: 150, height: 80))
        let right = ScreenRegion.captureRect(forSelection: CGRect(x: 1400, y: 880, width: 100, height: 100), screenSize: screen)
        XCTAssertEqual(right, CGRect(x: 1400, y: 0, width: 40, height: 20))
    }

    func testTinyOrOutsideSelectionIsRejected() {
        XCTAssertNil(ScreenRegion.captureRect(forSelection: CGRect(x: 10, y: 10, width: 3, height: 40), screenSize: screen))
        XCTAssertNil(ScreenRegion.captureRect(forSelection: CGRect(x: 2000, y: 10, width: 100, height: 100), screenSize: screen))
        XCTAssertNil(ScreenRegion.captureRect(forSelection: .null, screenSize: screen))
    }

    func testPixelSizeScalesAndRoundsUp() {
        XCTAssertEqual(ScreenRegion.pixelSize(of: CGRect(x: 0, y: 0, width: 100.2, height: 50), scale: 2).width, 201)
        XCTAssertEqual(ScreenRegion.pixelSize(of: CGRect(x: 0, y: 0, width: 100, height: 50), scale: 2).height, 100)
    }
}
