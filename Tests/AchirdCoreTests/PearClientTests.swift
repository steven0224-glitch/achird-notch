import Foundation
import Synchronization
import XCTest
@testable import AchirdCore

/// 요청을 받아 (상태 코드, 본문)을 돌려주거나 오류를 던지는 스텁. 테스트는 한 번에 하나씩 돈다.
private final class StubProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest, Data?) throws -> (Int, Data)
    static let handler = Mutex<Handler?>(nil)
    static let requests = Mutex<[(URLRequest, Data?)]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(Self.readAll)
        Self.requests.withLock { $0.append((request, body)) }
        guard let handler = Self.handler.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (status, data) = try handler(request, body)
            // 3xx 는 본문을 Location 으로 쓴다.
            if (300..<400).contains(status), let location = URL(string: String(decoding: data, as: UTF8.self)) {
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Location": location.absoluteString])!
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: location), redirectResponse: response)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func readAll(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

private final class MemoryTokenStore: TokenStore {
    private let value: Mutex<String?>
    init(_ initial: String? = nil) { value = Mutex(initial) }
    func read() -> String? { value.withLock { $0 } }
    func write(_ s: String?) { value.withLock { $0 = s } }
}

/// 읽기는 늘 비어 있고 쓰기는 늘 실패하는 저장소(Keychain 실패 흉내).
private final class FailingTokenStore: TokenStore {
    func read() -> String? { nil }
    func write(_ s: String?) throws { throw KeychainStore.Failure(status: -25308) }
}

private func fixture(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

final class PearClientTests: XCTestCase {
    private var tokens = MemoryTokenStore()
    private var client: PearClient!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        tokens = MemoryTokenStore("tok")
        client = PearClient(tokens: tokens, session: URLSession(configuration: config))
        StubProtocol.requests.withLock { $0 = [] }
    }

    override func tearDown() {
        StubProtocol.handler.withLock { $0 = nil }
        super.tearDown()
    }

    private func stub(_ handler: @escaping StubProtocol.Handler) {
        StubProtocol.handler.withLock { $0 = handler }
    }

    private var lastRequest: (URLRequest, Data?)? { StubProtocol.requests.withLock { $0.last } }

    func testAuthorizeStoresToken() async throws {
        tokens.write(nil)
        stub { _, _ in (200, Data(#"{"accessToken":"new-token"}"#.utf8)) }
        try await client.authorize()
        XCTAssertEqual(tokens.read(), "new-token")
        let request = try XCTUnwrap(lastRequest?.0)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:26538/auth/achirdNotch")
    }

    func testSongDecodes() async throws {
        let body = try fixture("pear-song")
        stub { _, _ in (200, body) }
        let song = try await client.song()
        let s = try XCTUnwrap(song)
        XCTAssertEqual(s.source, .pear)
        XCTAssertEqual(s.title, "가짜 노래 제목")
        XCTAssertEqual(s.artist, "가짜 아티스트")
        XCTAssertEqual(s.album, "가짜 앨범")
        XCTAssertTrue(s.isPlaying)
        XCTAssertEqual(s.elapsed, 42.5)
        XCTAssertEqual(s.duration, 215)
        XCTAssertEqual(s.youtubeVideoID, "fakeVideo01")
        XCTAssertEqual(s.artworkURL?.host(), "lh3.googleusercontent.com")
        XCTAssertNil(s.artworkData)
        XCTAssertEqual(lastRequest?.0.url?.path(), "/api/v1/song")
    }

    func testSong204IsNil() async throws {
        stub { _, _ in (204, Data()) }
        let song = try await client.song()
        XCTAssertNil(song)
    }

    func testErrorMapping() async throws {
        stub { _, _ in throw URLError(.cannotConnectToHost) }
        await assertThrows(.unavailable) { _ = try await self.client.song() }
        stub { _, _ in throw URLError(.timedOut) }
        await assertThrows(.unavailable) { try await self.client.send(.next) }

        stub { _, _ in (401, Data()) }
        await assertThrows(.unauthorized) { _ = try await self.client.song() }
        XCTAssertNil(tokens.read(), "401 이면 저장된 토큰을 지운다")

        // 토큰이 없으면 요청을 보내지 않고 바로 unauthorized.
        let before = StubProtocol.requests.withLock { $0.count }
        await assertThrows(.unauthorized) { _ = try await self.client.song() }
        XCTAssertEqual(StubProtocol.requests.withLock { $0.count }, before)

        stub { _, _ in (403, Data()) }
        await assertThrows(.forbidden) { try await self.client.authorize() }

        // 승인 창에 답이 없어 인증 요청이 시간 초과되면 unavailable 이 아니라 approvalTimedOut.
        stub { _, _ in throw URLError(.timedOut) }
        await assertThrows(.approvalTimedOut) { try await self.client.authorize() }
        stub { _, _ in throw URLError(.cannotConnectToHost) }
        await assertThrows(.unavailable) { try await self.client.authorize() }

        // 401 뒤에는 메모리 토큰이 비어 있으므로 다시 인증해서 받는다(저장소를 몰래 바꿔도 다시 읽지 않는다).
        stub { _, _ in (200, Data(#"{"accessToken":"tok2"}"#.utf8)) }
        try await client.authorize()
        stub { _, _ in (500, Data()) }
        await assertThrows(.badResponse(500)) { _ = try await self.client.song() }
    }

    func testSeekBody() async throws {
        stub { _, _ in (204, Data()) }
        try await client.send(.seek(seconds: 42))
        let (request, body) = try XCTUnwrap(lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path(), "/api/v1/seek-to")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let json = try JSONSerialization.jsonObject(with: try XCTUnwrap(body)) as? [String: Double]
        XCTAssertEqual(json, ["seconds": 42])

        let paths: [(PearCommand, String)] = [(.play, "play"), (.pause, "pause"), (.togglePlay, "toggle-play"),
                                              (.next, "next"), (.previous, "previous")]
        for (command, path) in paths {
            try await client.send(command)
            XCTAssertEqual(lastRequest?.0.url?.path(), "/api/v1/\(path)")
            XCTAssertEqual(lastRequest?.0.httpMethod, "POST")
        }
    }

    func testBearerHeader() async throws {
        stub { _, _ in (204, Data()) }
        _ = try await client.song()
        XCTAssertEqual(lastRequest?.0.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        try await client.send(.togglePlay)
        XCTAssertEqual(lastRequest?.0.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }

    // MARK: MusicCoordinator

    func testRedirectRefused() async throws {
        stub { request, _ in
            request.url?.host() == "evil.example" ? (200, Data()) : (302, Data("http://evil.example/steal".utf8))
        }
        await assertThrows(.badResponse(302)) { _ = try await self.client.song() }
        let hosts = StubProtocol.requests.withLock { $0.compactMap { $0.0.url?.host() } }
        XCTAssertFalse(hosts.contains("evil.example"), "리디렉션을 따라가 토큰을 다른 호스트로 보내면 안 된다")
    }

    private var authCallCount: Int {
        StubProtocol.requests.withLock { $0.filter { $0.0.url?.path().hasPrefix("/auth") == true }.count }
    }

    @MainActor
    private func makeCoordinator(client: PearClient? = nil, eventLog: EventLog? = nil,
                                 now: @escaping () -> Date = { Date() },
                                 artworkFetch: @escaping @Sendable (URL) async throws -> Data = { _ in Data() }
    ) throws -> MusicCoordinator {
        let defaults = try makeTestDefaults("music")
        let dir = FileManager.default.temporaryDirectory.appending(path: "achird-art-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return MusicCoordinator(client: client ?? self.client, settings: SettingsStore(defaults: defaults),
                                artwork: ArtworkCache(directory: dir, fetch: artworkFetch), eventLog: eventLog, now: now)
    }

    @MainActor
    func testLoopPollsUnavailablePearOnlyEveryFiveSeconds() async throws {
        stub { _, _ in throw URLError(.cannotConnectToHost) }
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let coordinator = try makeCoordinator(now: { clock })
        for _ in 0..<10 {
            await coordinator.pollFromLoop()
            clock += 1
        }
        XCTAssertEqual(StubProtocol.requests.withLock { $0.count }, 2)
    }

    /// 화면을 잠그는 순간 오가던 요청이 끊겨도 Pear 가 꺼진 것으로 읽지 않는다.
    @MainActor
    func testPausingMidRequestKeepsLastState() async throws {
        let body = try JSONSerialization.data(withJSONObject: ["title": "곡", "artist": "가수", "songDuration": 100, "isPaused": false,
                                                               "videoId": "fakeVideo01", "elapsedSeconds": 1] as [String: Any])
        stub { _, _ in (200, body) }
        let coordinator = try makeCoordinator()
        await coordinator.pollOnce(waitForAuthorization: false)
        let connected = coordinator.pearState

        stub { _, _ in Thread.sleep(forTimeInterval: 0.2); return (200, body) }
        let before = StubProtocol.requests.withLock { $0.count }
        coordinator.start()
        defer { coordinator.stop() }
        for _ in 0 ..< 100 where StubProtocol.requests.withLock({ $0.count }) == before { try await Task.sleep(for: .milliseconds(5)) }
        coordinator.setPaused(true)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(coordinator.pearState, connected)
    }

    @MainActor
    func testFailedArtworkIsFetchedAgainAfterThirtySeconds() async throws {
        stub { _, _ in
            let body: [String: Any] = ["title": "표지", "artist": "테스트", "songDuration": 100, "isPaused": true,
                                       "videoId": "fakeVideo01", "elapsedSeconds": 1, "imageSrc": "https://i.ytimg.com/a.jpg"]
            return (200, try JSONSerialization.data(withJSONObject: body))
        }
        let fetches = Mutex(0)
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let coordinator = try makeCoordinator(now: { clock }) { _ in
            let n = fetches.withLock { $0 += 1; return $0 }
            if n == 1 { throw URLError(.timedOut) }
            return Data([1])
        }
        await coordinator.pollOnce()
        try await Task.sleep(for: .milliseconds(100))
        clock += 29
        await coordinator.pollOnce()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(fetches.withLock { $0 }, 1)
        clock += 1
        await coordinator.pollOnce()
        let deadline = Date().addingTimeInterval(3)
        while coordinator.current?.artworkData == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(coordinator.current?.artworkData, Data([1]))
    }

    @MainActor
    func testQuantizedPearTimeDoesNotRewindLyricsAndExplicitSeekResetsClock() async throws {
        let elapsed = Mutex(4)
        let polls = Mutex(0)
        stub { request, _ in
            guard request.url?.path().hasSuffix("/song") == true else { return (204, Data()) }
            polls.withLock { $0 += 1 }
            let seconds = elapsed.withLock { $0 }
            let json: [String: Any] = ["title": "시계", "artist": "테스트", "songDuration": 100,
                                       "videoId": "fakeVideo01", "isPaused": false, "elapsedSeconds": seconds]
            return (200, try JSONSerialization.data(withJSONObject: json))
        }
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let coordinator = try makeCoordinator(now: { clock })
        await coordinator.pollOnce()
        for value in [5, 6] {
            clock += 1.2
            let beforePoll = coordinator.playbackPosition
            elapsed.withLock { $0 = value }
            await coordinator.pollOnce()
            XCTAssertEqual(coordinator.playbackPosition, beforePoll, accuracy: 0.0001)
            XCTAssertEqual(coordinator.current?.elapsed, Double(value))
        }
        clock += 1
        elapsed.withLock { $0 = 32 }
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.playbackPosition, 32)
        clock += 1
        elapsed.withLock { $0 = 3 }
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.playbackPosition, 3)
        clock += 0.4
        coordinator.send(.seek(seconds: 3))
        XCTAssertEqual(coordinator.seekGeneration, 1)
        XCTAssertEqual(coordinator.playbackPosition, 3)
        let deadline = Date().addingTimeInterval(3)
        while polls.withLock({ $0 }) < 6, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(polls.withLock { $0 }, 6)
    }

    @MainActor
    func testPlayerHoldsDisplayedFractionWhenPearPausesAndResumes() async throws {
        let state = Mutex((paused: false, seconds: 82))
        stub { _, _ in
            let sample = state.withLock { $0 }
            let body: [String: Any] = ["title": "일시정지", "artist": "테스트", "songDuration": 180,
                                       "videoId": "fakeVideo01", "isPaused": sample.paused, "elapsedSeconds": sample.seconds]
            return (200, try JSONSerialization.data(withJSONObject: body))
        }
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let coordinator = try makeCoordinator(now: { clock })
        await coordinator.pollOnce()
        clock += 0.8
        state.withLock { $0.paused = true }
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.playbackPosition, 82.8, accuracy: 0.0001)
        clock += 300
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.playbackPosition, 82.8, accuracy: 0.0001)
        state.withLock { $0.paused = false }
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.playbackPosition, 82.8, accuracy: 0.0001)
        clock += 0.25
        XCTAssertEqual(coordinator.playbackPosition, 83.05, accuracy: 0.0001)
        state.withLock { $0 = (true, 180) } // 외부에서 실제로 곡 끝으로 이동
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.playbackPosition, 180)
        state.withLock { $0.seconds = 37 } // 정지 중 탐색
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.playbackPosition, 37)
    }

    @MainActor
    func testImpossiblePearPauseKeepsOnlyTheKnownPositionOfThatRecording() async throws {
        let state = Mutex((id: "fakeVideo01", paused: true, seconds: 2_333.0))
        stub { _, _ in
            let sample = state.withLock { $0 }
            let body: [String: Any] = ["title": "같은 제목", "artist": "같은 가수", "album": "같은 앨범",
                                       "songDuration": 139, "videoId": sample.id,
                                       "isPaused": sample.paused, "elapsedSeconds": sample.seconds]
            return (200, try JSONSerialization.data(withJSONObject: body))
        }
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let coordinator = try makeCoordinator(now: { clock })
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.current?.title, "같은 제목")
        XCTAssertEqual(coordinator.current?.duration, 139)
        XCTAssertEqual(coordinator.current?.isPlaying, false)
        XCTAssertFalse(coordinator.hasPlaybackPosition)

        state.withLock { $0.paused = false; $0.seconds = 83.25 }
        await coordinator.pollOnce()
        XCTAssertTrue(coordinator.hasPlaybackPosition)
        XCTAssertEqual(coordinator.playbackPosition, 83.25)
        state.withLock { $0.paused = true; $0.seconds = 2_333 }
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.current?.isPlaying, false)
        XCTAssertTrue(coordinator.hasPlaybackPosition)
        XCTAssertEqual(coordinator.playbackPosition, 83.25)
        clock += 1
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.playbackPosition, 83.25)

        state.withLock { $0.id = "fakeVideo02" } // 같은 앨범의 동명 녹음
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.current?.youtubeVideoID, "fakeVideo02")
        XCTAssertFalse(coordinator.hasPlaybackPosition)
        state.withLock { $0.seconds = 17.5 } // 정지 중 유효한 외부 탐색
        await coordinator.pollOnce()
        XCTAssertTrue(coordinator.hasPlaybackPosition)
        XCTAssertEqual(coordinator.playbackPosition, 17.5)
        state.withLock { $0.seconds = 139 }
        await coordinator.pollOnce()
        XCTAssertTrue(coordinator.hasPlaybackPosition)
        XCTAssertEqual(coordinator.playbackPosition, 139)
    }

    @MainActor
    func testCoordinatorDoesNotReauthorizeAfterForbidden() async throws {
        tokens.write(nil)
        stub { request, _ in (request.url?.path().hasPrefix("/auth") == true ? 403 : 200, Data()) }
        let coordinator = try makeCoordinator()
        await coordinator.pollOnce()
        await coordinator.pollOnce()
        let authCalls = StubProtocol.requests.withLock { $0.filter { $0.0.url?.path().hasPrefix("/auth") == true }.count }
        XCTAssertEqual(authCalls, 1, "거절 뒤에는 승인 창을 다시 띄우지 않는다")
        XCTAssertEqual(coordinator.pearState, "Pear 에서 거절됨")
        XCTAssertNil(coordinator.current)
    }

    @MainActor
    func testPollLoopDoesNotWaitForTheApprovalPrompt() async throws {
        // 승인 창은 최대 120초 기다린다. 그동안 1초 루프(시스템 Now Playing 켜고 끄기 포함)가 멈추면 안 된다.
        tokens.write(nil)
        stub { request, _ in
            if request.url?.path().hasPrefix("/auth") == true {
                Thread.sleep(forTimeInterval: 1.5)
                return (403, Data())
            }
            return (401, Data())
        }
        let coordinator = try makeCoordinator()
        let started = Date()
        await coordinator.pollOnce(waitForAuthorization: false)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0, "루프의 한 번 폴링은 승인을 기다리지 않는다")
        XCTAssertEqual(coordinator.pearState, "Pear 에서 승인 대기 중")
        await coordinator.pollOnce(waitForAuthorization: false)
        let end = Date().addingTimeInterval(5)
        while coordinator.pearState != "Pear 에서 거절됨", Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(coordinator.pearState, "Pear 에서 거절됨")
        XCTAssertEqual(authCallCount, 1, "승인을 기다리는 동안 다시 폴링해도 승인 요청은 하나다")
    }

    @MainActor
    func testCoordinatorDoesNotReauthorizeAfterApprovalTimeout() async throws {
        tokens.write(nil)
        stub { request, _ in
            if request.url?.path().hasPrefix("/auth") == true { throw URLError(.timedOut) }
            return (200, Data())
        }
        // 재시도 간격(30초)을 넘겨도 다시 묻지 않아야 한다.
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let coordinator = try makeCoordinator(now: { clock })
        for _ in 0..<3 {
            await coordinator.pollOnce()
            clock += 600
        }
        XCTAssertEqual(authCallCount, 1, "승인 창에 답이 없으면 이번 실행에서는 다시 묻지 않는다")
        XCTAssertEqual(coordinator.pearState, "Pear 승인 응답 없음 — 설정에서 다시 요청")
    }

    @MainActor
    func testKeychainWriteFailureKeepsMemoryTokenAndNeverLogsIt() async throws {
        let secret = "secret-token-xyz"
        let body = try fixture("pear-song")
        stub { request, _ in
            request.url?.path().hasPrefix("/auth") == true
                ? (200, Data(#"{"accessToken":"\#(secret)"}"#.utf8)) : (200, body)
        }
        let logDir = FileManager.default.temporaryDirectory.appending(path: "achird-log-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: logDir) }
        let log = EventLog(directory: logDir)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let failing = PearClient(tokens: FailingTokenStore(), session: URLSession(configuration: config),
                                 log: { log.log("music", $0, $1) })
        let coordinator = try makeCoordinator(client: failing, eventLog: log)
        await coordinator.pollOnce() // 토큰 없음 → 인증
        await coordinator.pollOnce() // 메모리 토큰으로 곡
        await coordinator.pollOnce()
        XCTAssertEqual(authCallCount, 1, "저장 실패해도 메모리 토큰을 써서 다시 묻지 않는다")
        XCTAssertEqual(lastRequest?.0.value(forHTTPHeaderField: "Authorization"), "Bearer \(secret)")
        XCTAssertEqual(coordinator.current?.title, "가짜 노래 제목")
        let lines = log.recentLines
        XCTAssertTrue(lines.contains { $0.contains(#""ev":"tokenStore""#) && $0.contains(#""status":"-25308""#) })
        XCTAssertFalse(lines.contains { $0.contains(secret) }, "토큰 값은 로그에 남기지 않는다")
    }

    @MainActor
    func testCoordinatorPublishesSongAndLogsKindsOnly() async throws {
        let body = try fixture("pear-song")
        stub { _, _ in (200, body) }
        let logDir = FileManager.default.temporaryDirectory.appending(path: "achird-log-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: logDir) }
        let log = EventLog(directory: logDir)
        let coordinator = try makeCoordinator(eventLog: log)
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.current?.title, "가짜 노래 제목")
        XCTAssertEqual(coordinator.pearState, "연결됨")
        XCTAssertNotNil(coordinator.lastSourceSwitch)
        XCTAssertNotNil(coordinator.reflectLatencyMs)
        let lines = log.recentLines
        XCTAssertTrue(lines.contains { $0.contains(#""ev":"source""#) && $0.contains(#""to":"pear""#) })
        XCTAssertTrue(lines.contains { $0.contains(#""ev":"song""#) })
        XCTAssertFalse(lines.contains { $0.contains("가짜") }, "제목·아티스트는 로그에 남기지 않는다")
    }

    private func assertThrows(_ expected: PearError, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? PearError, expected, file: file, line: line)
        }
    }
}
