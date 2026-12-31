import XCTest
@testable import AchirdCore

final class AutoExpandGateTests: XCTestCase {
    private let claude = ClaudeDeepLink.bundleId

    func testExpandsAtOnceInAnotherApp() {
        var gate = AutoExpandGate()
        XCTAssertTrue(gate.arrived(front: "com.apple.Safari"))
        XCTAssertTrue(gate.arrived(front: nil))
        XCTAssertFalse(gate.activated("com.apple.finder"), "이미 펼친 것을 다시 펼치지 않는다")
    }

    func testWaitsWhileClaudeIsInFrontAndExpandsOnceAfterLeaving() {
        var gate = AutoExpandGate()
        XCTAssertFalse(gate.arrived(front: claude))
        XCTAssertFalse(gate.activated(claude))
        XCTAssertFalse(gate.activated("com.apple.loginwindow"))
        XCTAssertTrue(gate.activated("com.apple.Safari"))
        XCTAssertFalse(gate.activated("com.apple.finder"))
    }

    func testAnsweredInClaudeNeverExpands() {
        var gate = AutoExpandGate()
        _ = gate.arrived(front: claude)
        gate.cleared()
        XCTAssertFalse(gate.activated("com.apple.Safari"))
    }
}
