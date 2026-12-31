@testable import AchirdCore
import Foundation
import Observation
import XCTest

final class Round7AuditTests: XCTestCase {
    private func gmtCalendar() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c
    }

    private func day(_ n: Int, hour: Int = 9) -> Date {
        Date(timeIntervalSince1970: Double(n * 86_400 + hour * 3_600))
    }

    // MARK: A — StorageTrend

    func testStorageTrendDropsFutureSamplesWhenClockMovesBackToExistingDay() {
        let cal = gmtCalendar()
        var trend = StorageTrend()
        for d in 1...4 {
            XCTAssertTrue(trend.record(used: Int64(d * 100), now: day(d), calendar: cal))
        }
        // 시계가 이미 기록된 날(day 2)로 되돌아가면 앞날 기록(3, 4)을 정리하고 true 를 돌려줘야 한다.
        XCTAssertTrue(trend.record(used: 999, now: day(2, hour: 18), calendar: cal))
        XCTAssertEqual(trend.samples.map(\.used), [100, 200])
        XCTAssertFalse(trend.record(used: 888, now: day(2, hour: 20), calendar: cal))
    }

    func testStorageTrendHandlesTimezoneChangeWithoutDuplicateDay() {
        var kst = Calendar(identifier: .gregorian)
        kst.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        let utc = gmtCalendar()
        var trend = StorageTrend()
        // KST 1970-01-02 01:00 = UTC 1970-01-01 16:00 → KST 자정은 UTC 1970-01-01 15:00.
        let t1 = Date(timeIntervalSince1970: 16 * 3600)
        XCTAssertTrue(trend.record(used: 500, now: t1, calendar: kst))
        // 같은 UTC 날에 UTC 시간대로 바뀌어도 같은 날 기록이 중복 추가되지 않아야 한다.
        let t2 = Date(timeIntervalSince1970: 20 * 3600)
        XCTAssertFalse(trend.record(used: 600, now: t2, calendar: utc))
        XCTAssertEqual(trend.samples.count, 1)
    }

    // MARK: A — ClaudeCenter.onLimitNear

    @MainActor
    func testClaudeLimitNoticeFiresAgainInNewWindowWithoutSeeingBelowThreshold() {
        let clock = LockedBox(Date(timeIntervalSince1970: 1_000_000))
        let center = ClaudeCenter(now: { clock.value }, log: { _, _ in }, fileSource: { ([], []) }, transcriptTail: { _ in nil })
        var seen: [String] = []
        center.onLimitNear = { seen.append("\($0.label) \(Int($0.percent))") }

        let reset1 = clock.value.addingTimeInterval(3600)
        center.receiveMod(.measure(sessionId: "s", context: nil, limits: [
            RateLimit(kind: "five_hour", percentUsed: 91, resetsAt: reset1),
        ]))
        // 같은 창에서 resetsAt 이 30초 정도 흔들려도 중복 알림하지 않는다.
        center.receiveMod(.measure(sessionId: "s", context: nil, limits: [
            RateLimit(kind: "five_hour", percentUsed: 94, resetsAt: reset1.addingTimeInterval(30)),
        ]))
        XCTAssertEqual(seen, ["5시간 91"])

        // 90% 미만 측정을 못 받고 다음 창(resetsAt 이 크게 바뀜)에서 92%가 들어오면 다시 알린다.
        clock.value = reset1.addingTimeInterval(1800)
        let reset2 = clock.value.addingTimeInterval(4 * 3600)
        center.receiveMod(.measure(sessionId: "s", context: nil, limits: [
            RateLimit(kind: "five_hour", percentUsed: 92, resetsAt: reset2),
        ]))
        XCTAssertEqual(seen, ["5시간 91", "5시간 92"])
    }

    // MARK: B — GeminiCenter 유휴 관찰자 미발행 · needsFastTick

    @MainActor
    func testGeminiCenterTickDoesNotEmitObservationWhenUnchanged() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let center = GeminiCenter(now: { now })
        center.tick()
        let fired = LockedBox(false)
        withObservationTracking {
            _ = center.rows
            _ = center.bubble
        } onChange: {
            fired.value = true
        }
        center.tick()
        XCTAssertFalse(fired.value, "상태 변화 없는 tick 은 관찰자를 깨우지 않아야 한다")
        XCTAssertFalse(center.needsFastTick)
    }

    // MARK: B — AudioCenter.needsTick

    @MainActor
    func testAudioCenterNeedsTickOnlyWhenEnabledOrLive() async throws {
        let defaults = try makeTestDefaults("AudioCenterNeedsTick")
        let settings = SettingsStore(defaults: defaults)
        XCTAssertFalse(settings.settings.audioEnabled)
        let center = AudioCenter(
            hal: IdleHAL(), taps: IdleTapFactory(), probe: IdleProbe(),
            settings: settings, permission: SystemAudioPermissionStore(defaults: defaults),
            runningApps: { [] }, now: { Date(timeIntervalSince1970: 1_000_000) }, log: { _, _ in }
        )
        await center.start()
        XCTAssertFalse(center.needsTick, "오디오 기능이 꺼져 있고 tap 이 없으면 1초 틱이 필요 없다")

        settings.settings.audioEnabled = true
        XCTAssertTrue(center.needsTick)

        await center.willSleep()
        XCTAssertFalse(center.needsTick)
        await center.didWake()
        XCTAssertTrue(center.needsTick)
        await center.stop()
        XCTAssertFalse(center.needsTick)
    }

    // MARK: C — KoreanLyricsCatalog 쿼리 '+' 인코딩

    func testKoreanLyricsCatalogPercentEncodesPlusInSearchQuery() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: NowPlaying(source: .pear, title: "1+1", artist: "가수", album: "연습",
                                                               isPlaying: true, elapsed: 10, duration: 200)))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlusCaptureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        PlusCaptureProtocol.lastQuery = nil
        _ = try? await KoreanLyricsCatalog.original(for: track, session: session)
        let query = try XCTUnwrap(PlusCaptureProtocol.lastQuery)
        XCTAssertTrue(query.contains("%2B"), "검색 쿼리의 + 기호는 %2B 로 인코딩되어야 한다: \(query)")
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

private final class PlusCaptureProtocol: URLProtocol {
    nonisolated(unsafe) static var lastQuery: String?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.lastQuery = request.url?.query
        let data = Data(#"{"code":200,"result":{"songs":[]}}"#.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class IdleHAL: AudioHAL {
    func setChangeHandler(_ handler: (@Sendable (AudioHALChange) -> Void)?) {}
    func snapshot() async throws -> AudioSnapshot {
        AudioSnapshot(processes: [], devices: [], defaultOutputUID: nil, parents: [:], ownPID: 1)
    }
    func setDefaultOutput(uid: String) async throws {}
    func removeLeftoverAggregates() async -> Int { 0 }
}

private final class IdleTapFactory: TapFactory {
    func makeSession(_ spec: TapSpec, device: OutputDevice) async throws -> any TapSessionHandle { fatalError("unused") }
}

private struct IdleProbe: SystemAudioProbing {
    func run(ownPID: Int32) async -> SystemAudioProbeResult { .granted }
}
