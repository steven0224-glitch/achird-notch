import XCTest
@testable import AchirdCore

final class CardWordingTests: XCTestCase {
    /// 거의 맑음도 맑음과 같은 그림이라야 시간별 줄에서 두 가지 달이 섞이지 않는다.
    func testClearNightsShareOneSymbol() {
        XCTAssertEqual(symbolName(forWMOCode: 1, isDay: false), symbolName(forWMOCode: 0, isDay: false))
    }

    func testGeminiToolNamesReadLikeClaude() {
        XCTAssertEqual(GeminiApp.workLabel("run_command"), "명령 실행")
        XCTAssertEqual(GeminiApp.workLabel("edit_file"), "파일 고치기")
        XCTAssertEqual(GeminiApp.workLabel("some_new_tool"), "some_new_tool", "모르는 도구는 이름 그대로")
    }
}
