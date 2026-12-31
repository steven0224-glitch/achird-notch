@testable import AchirdCore
import XCTest

final class ToolInputSandboxTests: XCTestCase {
    func testUnsandboxedCommandSaysSoInTheTitle() {
        func title(_ flag: JSONValue?) -> String {
            var fields: [String: JSONValue] = ["command": .string("ls"), "description": .string("목록")]
            fields["dangerouslyDisableSandbox"] = flag
            return ToolInputSummary.make(toolName: "Bash", input: .object(fields)).title
        }
        XCTAssertEqual(title(.bool(true)), "Bash · 샌드박스 없이 실행")
        XCTAssertEqual(title(.bool(false)), "Bash")
        XCTAssertEqual(title(nil), "Bash")
    }
}
