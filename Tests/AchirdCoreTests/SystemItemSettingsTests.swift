import XCTest
@testable import AchirdCore

final class SystemItemSettingsTests: XCTestCase {
    func testAllItemsVisibleByDefault() {
        XCTAssertTrue(AppSettings().hiddenSystemItems.isEmpty)
        XCTAssertEqual(SystemItem.allCases, [.cpu, .temperature, .gpu, .memory, .network, .disk])
    }

    func testOldSettingsWithoutTheKeyStayAllVisible() {
        let old = Data(#"{"hoverDelay":0.4}"#.utf8)
        let s = AppSettings.decodeMerged(old)
        XCTAssertTrue(s.hiddenSystemItems.isEmpty)
        XCTAssertEqual(s.hoverDelay, 0.4)
    }

    func testRoundTripAndUnknownValuesAreDropped() throws {
        var s = AppSettings()
        s.hiddenSystemItems = [.gpu, .disk]
        let back = AppSettings.decodeMerged(try JSONEncoder().encode(s))
        XCTAssertEqual(back.hiddenSystemItems, [.gpu, .disk])

        let junk = Data(#"{"hiddenSystemItems":["gpu","fan","disk"]}"#.utf8)
        XCTAssertEqual(AppSettings.decodeMerged(junk).hiddenSystemItems, [.gpu, .disk])
    }
}
