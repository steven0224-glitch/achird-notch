import Foundation
import XCTest
@testable import AchirdCore

private final class MemoryTokens: TokenStore, @unchecked Sendable {
    var token: String?
    init(_ token: String?) { self.token = token }
    func read() -> String? { token }
    func write(_ s: String?) throws { token = s }
}

final class PearSummaryTests: XCTestCase {
    func testStatesMapToThreeUserFacingLabels() {
        typealias S = MusicCoordinator.PearState
        XCTAssertEqual(S.connected.summary, .connected)
        for s in [S.authorizing, .forbidden, .approvalTimedOut] { XCTAssertEqual(s.summary, .needsApproval, "\(s)") }
        for s in [S.idle, .off, .unavailable] { XCTAssertEqual(s.summary, .off, "\(s)") }
        XCTAssertEqual(S.error(500).summary, .error(500))
    }

    func testSummaryLabels() {
        XCTAssertEqual(PearSummary.connected.label, "연결됨")
        XCTAssertEqual(PearSummary.needsApproval.label, "승인 필요")
        XCTAssertEqual(PearSummary.off.label, "꺼짐")
        XCTAssertEqual(PearSummary.error(502).label, "응답 오류 (502)")
    }

    /// 127.0.0.1:1 은 연결이 바로 거부된다. 진짜 Pear(26538)도 Keychain 도 건드리지 않는다.
    @MainActor
    private func coordinator(token: String?) throws -> MusicCoordinator {
        let defaults = try makeTestDefaults("pearsummary")
        let dir = FileManager.default.temporaryDirectory.appending(path: "achird-art-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let client = PearClient(baseURL: URL(string: "http://127.0.0.1:1")!, tokens: MemoryTokens(token))
        return MusicCoordinator(client: client, settings: SettingsStore(defaults: defaults),
                                artwork: ArtworkCache(directory: dir) { _ in Data() })
    }

    @MainActor
    func testUnreachablePearWithTokenIsOffAndKnowsTheTokenExists() async throws {
        let c = try coordinator(token: "stored")
        XCTAssertFalse(c.pearHasToken, "첫 폴링 전에는 아직 모른다")
        await c.pollOnce()
        XCTAssertEqual(c.pearSummary, .off)
        XCTAssertTrue(c.pearHasToken)
    }

    @MainActor
    func testUnreachablePearWithoutTokenReportsNoToken() async throws {
        let c = try coordinator(token: nil)
        await c.pollOnce()
        XCTAssertEqual(c.pearSummary, .off)
        XCTAssertFalse(c.pearHasToken)
    }
}
