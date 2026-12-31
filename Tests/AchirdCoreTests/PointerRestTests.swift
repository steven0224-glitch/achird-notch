@testable import AchirdCore
import XCTest

final class PointerRestTests: XCTestCase {
    private let notch = CGRect(x: 600, y: 950, width: 300, height: 32)

    func testNearPointerNeverRests() {
        XCTAssertNil(PointerRest.duration(from: CGPoint(x: 700, y: 960), to: notch), "노치 위")
        XCTAssertNil(PointerRest.duration(from: CGPoint(x: 700, y: 950 - 239), to: notch))
        XCTAssertNil(PointerRest.duration(from: CGPoint(x: 600 - 239, y: 960), to: notch), "옆으로 가까움")
    }

    /// 쉬는 시간은 거리에 비례해서, 빠르게 튕겨도 노치에 닿기 전에 끝난다.
    func testFarPointerRestsInProportion() throws {
        XCTAssertEqual(try XCTUnwrap(PointerRest.duration(from: CGPoint(x: 700, y: 350), to: notch)), 0.1, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(PointerRest.duration(from: CGPoint(x: 300, y: 550), to: notch)), 500 / 6_000, accuracy: 0.0001)
        XCTAssertEqual(PointerRest.duration(from: CGPoint(x: -3_000, y: -2_000), to: notch), 0.2, "다른 화면이어도 0.2초를 넘지 않는다")
    }
}
