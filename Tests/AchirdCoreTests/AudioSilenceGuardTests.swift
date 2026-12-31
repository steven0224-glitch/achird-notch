import XCTest
@testable import AchirdCore

final class AudioSilenceGuardTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    /// `owner` 를 0 초와 `SilenceGuard.window` 초에 정확히 0 으로 관찰해 발동시킨다.
    @discardableResult
    private func trip(_ guardState: inout SilenceGuard, _ owner: String, from start: TimeInterval) -> Bool {
        _ = guardState.observe(ownerID: owner, isRunningOutput: true, inputPeak: 0, now: at(start))
        return guardState.observe(ownerID: owner, isRunningOutput: true, inputPeak: 0,
                                  now: at(start + SilenceGuard.window))
    }

    // MARK: - SilenceGuard

    func testTripsAfterTwoSecondsOfExactZero() {
        var g = SilenceGuard()
        XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(0)))
        XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(1.9)))
        XCTAssertTrue(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(2.0)))
        XCTAssertEqual(g.trippedOwners, ["a"])
    }

    func testAnyNonZeroResets() {
        var g = SilenceGuard()
        _ = g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(0))
        XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 1e-9, now: at(1.5)))
        XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(2.5)))
        XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(4.4)))
        XCTAssertTrue(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(4.5)))
    }

    func testNotRunningOutputNeverTrips() {
        var g = SilenceGuard()
        for second in 0...10 {
            XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: false, inputPeak: 0, now: at(TimeInterval(second))))
        }
        // 소리 멈춤은 시각도 지운다.
        _ = g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(11))
        _ = g.observe(ownerID: "a", isRunningOutput: false, inputPeak: 0, now: at(12))
        XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(13.5)))
        XCTAssertTrue(g.trippedOwners.isEmpty)
    }

    func testTwoDifferentAppsSuggestPermissionDenied() {
        var g = SilenceGuard()
        XCTAssertTrue(trip(&g, "a", from: 0))
        XCTAssertTrue(trip(&g, "a", from: 10))
        XCTAssertFalse(g.permissionLooksDenied)
        XCTAssertTrue(trip(&g, "b", from: 20))
        XCTAssertTrue(g.permissionLooksDenied)
        XCTAssertEqual(g.trippedOwners, ["a", "b"])
    }

    func testNonZeroPeakAnywhereClearsTrips() {
        var g = SilenceGuard()
        XCTAssertTrue(trip(&g, "a", from: 0))
        XCTAssertFalse(g.observe(ownerID: "b", isRunningOutput: true, inputPeak: 0.1, now: at(5)))
        XCTAssertTrue(g.trippedOwners.isEmpty)
        XCTAssertTrue(trip(&g, "c", from: 10))
        XCTAssertFalse(g.permissionLooksDenied)
    }

    func testClearTripsEmptiesTheSet() {
        var g = SilenceGuard()
        trip(&g, "a", from: 0)
        trip(&g, "b", from: 0)
        XCTAssertTrue(g.permissionLooksDenied)
        g.clearTrips()
        XCTAssertTrue(g.trippedOwners.isEmpty)
        XCTAssertFalse(g.permissionLooksDenied)
    }

    func testForgetDropsTheZeroStart() {
        var g = SilenceGuard()
        _ = g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(0))
        g.forget("a")
        XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(2)))
        XCTAssertTrue(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(4)))
    }

    /// 발동 직후 같은 앱의 0 은 새 창의 시작이다. `forget` 은 시작 시각만 지우고 발동 기록은 둔다(권한 판정용).
    func testTripRestartsWindowAndForgetKeepsTrips() {
        var g = SilenceGuard()
        XCTAssertTrue(trip(&g, "a", from: 0))
        XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(2.1)))
        XCTAssertFalse(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(4.0)))
        XCTAssertTrue(g.observe(ownerID: "a", isRunningOutput: true, inputPeak: 0, now: at(4.1)))
        g.forget("a")
        XCTAssertEqual(g.trippedOwners, ["a"])
        XCTAssertTrue(trip(&g, "b", from: 10))
        XCTAssertTrue(g.permissionLooksDenied)
    }

    // MARK: - AudioHolds

    func testSilenceHoldRetriesOnceOnRestart() {
        var h = AudioHolds()
        h.hold("a", .silence)
        XCTAssertEqual(h.held, ["a": .silence])
        h.outputRestarted("a")
        XCTAssertTrue(h.ids.isEmpty)
        h.hold("a", .silence)
        h.outputRestarted("a")
        XCTAssertEqual(h.held, ["a": .silence])
        XCTAssertEqual(h.ids, ["a"])
    }

    func testGrantedPermissionReleasesSilenceHoldsOnly() {
        var h = AudioHolds()
        h.hold("a", .silence)
        h.outputRestarted("a")
        h.hold("a", .silence)
        h.hold("b", .stalled)
        h.permissionGranted()
        XCTAssertEqual(h.held, ["b": .stalled])
        h.hold("a", .silence)
        h.outputRestarted("a")
        XCTAssertEqual(h.ids, ["b"], "권한을 받은 뒤에는 재시작으로 푸는 기회도 다시 생긴다")
    }

    func testStalledHoldIsNotReleasedByRestart() {
        var h = AudioHolds()
        h.hold("a", .stalled)
        h.outputRestarted("a")
        XCTAssertEqual(h.held, ["a": .stalled])
        h.outputRestarted("b")
        XCTAssertEqual(h.ids, ["a"])
    }

    func testSecondCreateFailureHolds() {
        var h = AudioHolds()
        XCTAssertFalse(h.createFailed("a"))
        XCTAssertTrue(h.ids.isEmpty)
        XCTAssertTrue(h.createFailed("a"))
        XCTAssertEqual(h.held, ["a": .createFailed])
        h.outputRestarted("a")
        XCTAssertEqual(h.held, ["a": .createFailed])
    }

    func testCreateSuccessClearsFailureCount() {
        var h = AudioHolds()
        XCTAssertFalse(h.createFailed("a"))
        h.createSucceeded("a")
        XCTAssertFalse(h.createFailed("a"))
        XCTAssertTrue(h.ids.isEmpty)
        XCTAssertTrue(h.createFailed("a"))
    }
}
