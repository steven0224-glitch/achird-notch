import Foundation
import Synchronization
import XCTest
@testable import AchirdCore

// 픽스처(`Fixtures/adapter-stream.jsonl`)는 `stream --no-diff --micros` 의 실제 출력 줄이다. 값만 가짜(가짜 플레이어 앱이 만든 곡).
// 줄 번호(0부터): 0 비어 있음 · 1 A 재생 · 2 A 앨범아트 아직 없음 · 3 A 앨범아트 있음 · 4 A 90초로 이동
//   5 A 일시정지 · 6 B 재생(앨범아트 아직 없음) · 7 B 앨범아트 있음.
private func fixtureLines() throws -> [String] {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "adapter-stream", withExtension: "jsonl", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
}

private let line1Timestamp = Date(timeIntervalSince1970: 1_793_869_415.612531)
private let line5Timestamp = Date(timeIntervalSince1970: 1_793_869_424.006105)

private func decoded(_ line: String, now: Date = Date()) throws -> NowPlaying {
    try XCTUnwrap(XCTUnwrap(NowPlayingAdapterClient.decodeLine(line, now: now)))
}

final class NowPlayingAdapterTests: XCTestCase {
    func testDecodePlayingLine() throws {
        let lines = try fixtureLines()
        let song = try decoded(lines[1], now: line1Timestamp.addingTimeInterval(2))
        XCTAssertEqual(song.source, .nowPlaying)
        XCTAssertEqual(song.title, "Fixture Song A")
        XCTAssertEqual(song.artist, "Fixture Artist")
        XCTAssertEqual(song.album, "Fixture Album")
        XCTAssertEqual(song.appBundleID, "local.achird.fixtureplayer")
        XCTAssertTrue(song.isPlaying)
        XCTAssertEqual(song.duration ?? 0, 215.5, accuracy: 0.001)
        XCTAssertNil(song.artworkData)
        XCTAssertNil(song.artworkURL)
        // 받은 경과(0초)는 타임스탬프 시점 값이다. 재생 중이므로 흐른 2초가 더해진다.
        XCTAssertEqual(song.elapsed, 2, accuracy: 0.001)
        // 시계가 타임스탬프보다 앞서면 음수로 줄지 않는다.
        XCTAssertEqual(try decoded(lines[1], now: line1Timestamp.addingTimeInterval(-5)).elapsed, 0, accuracy: 0.001)
    }

    func testPausedLineDoesNotAdvanceElapsed() throws {
        let song = try decoded(try fixtureLines()[5], now: line5Timestamp.addingTimeInterval(10))
        XCTAssertFalse(song.isPlaying)
        XCTAssertEqual(song.elapsed, 93, accuracy: 0.001)
        XCTAssertEqual(song.playbackPosition(after: 8), 93, accuracy: 0.001)
    }

    func testPlaybackClockKeepsSourceRateBetweenUpdatesAndDuringStalls() throws {
        let line = #"{"type":"data","payload":{"title":"Fixture","playing":true,"playbackRate":1.5,"durationMicros":12000000,"elapsedTimeMicros":6000000,"timestampEpochMicros":10000000}}"#
        let song = try decoded(line, now: Date(timeIntervalSince1970: 12))
        XCTAssertEqual(song.elapsed, 9)
        XCTAssertEqual(song.playbackPosition(after: 1), 10.5)
        XCTAssertEqual(song.playbackPosition(after: 3), 12)
        XCTAssertEqual(song.playbackPosition(after: 3, stalled: true), 9)
        XCTAssertEqual(song.playbackPosition(after: -1), 9)
    }

    func testElapsedNeverExceedsDuration() throws {
        let song = try decoded(try fixtureLines()[1], now: line1Timestamp.addingTimeInterval(1000))
        XCTAssertEqual(song.elapsed, 215.5, accuracy: 0.001)
    }

    func testDecodeEmptyMeansNoPlayback() throws {
        let result = try XCTUnwrap(NowPlayingAdapterClient.decodeLine(try fixtureLines()[0]), "해석은 되어야 한다")
        XCTAssertNil(result, "재생 없음")
        // 제목이 없는 payload 도 보여 줄 게 없으니 재생 없음이다.
        let untitled = #"{"type":"data","diff":false,"payload":{"playing":true,"bundleIdentifier":"x.y"}}"#
        XCTAssertNil(try XCTUnwrap(NowPlayingAdapterClient.decodeLine(untitled)))
    }

    func testDecodeGarbageIsNone() {
        let garbage = [
            "", "   ", "not json", "[]", "null", "{}", #"{"type":"data"}"#, #"{"type":"data","payload":5}"#,
            #"{"type":"other","payload":{}}"#,
            // diff 줄은 해석하지 않는다(--no-diff 로 실행하므로 오지 않는다).
            #"{"type":"data","diff":true,"payload":{"playing":false}}"#,
        ]
        for line in garbage {
            XCTAssertTrue(NowPlayingAdapterClient.decodeLine(line) == nil, "해석 불가여야 한다: \(line)")
        }
    }

    func testArtworkBase64Decoded() throws {
        let song = try decoded(try fixtureLines()[3], now: line1Timestamp)
        let data = try XCTUnwrap(song.artworkData)
        XCTAssertGreaterThan(data.count, 100)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8], "JPEG 시작 바이트")
    }

    func testParentBundleIdentifierPreferred() throws {
        let line = """
        {"type":"data","diff":false,"payload":{"title":"t","artist":"a","playing":true,\
        "bundleIdentifier":"com.apple.WebKit.WebContent","parentApplicationBundleIdentifier":"com.apple.Safari"}}
        """
        XCTAssertEqual(try decoded(line).appBundleID, "com.apple.Safari")
    }

    func testCommandArguments() {
        typealias C = NowPlayingAdapterClient
        XCTAssertEqual(C.arguments(for: .play), ["send", "0"])
        XCTAssertEqual(C.arguments(for: .pause), ["send", "1"])
        XCTAssertEqual(C.arguments(for: .togglePlay), ["send", "2"])
        XCTAssertEqual(C.arguments(for: .next), ["send", "4"])
        XCTAssertEqual(C.arguments(for: .previous), ["send", "5"])
        XCTAssertEqual(C.arguments(for: .seek(seconds: 12.5)), ["seek", "12500000"])
        XCTAssertEqual(C.arguments(for: .seek(seconds: -3)), ["seek", "0"])
    }
}

// MARK: 프로세스 시험 — /usr/bin/perl 이 우리가 만든 가짜 스크립트를 실행한다(진짜 어댑터·MediaRemote 를 건드리지 않는다).

private final class FakeAdapter {
    /// `silent`: 살아 있지만 아무것도 내보내지 않는다. `split`: 한 줄을 두 번에 나눠 쓴다(사이에 0.2초 쉼).
    /// `ignoresTerm`: SIGTERM 을 무시하고 말없이 산다(실행 루프가 돌기 전에 온 SIGTERM 을 놓친 어댑터).
    enum Mode { case lines([String]), alwaysFail, failOnce(thenLines: [String]), silent, ignoresTerm, split(first: Data, second: Data) }

    let dir: URL
    var script: URL { dir.appending(path: "adapter.pl") }
    var framework: URL { dir.appending(path: "Fake.framework") }

    init(_ mode: Mode, testCase: XCTestCase) throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "achird-adapter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testCase.addTeardownBlock { [dir] in try? FileManager.default.removeItem(at: dir) }

        let body: String
        switch mode {
        case .alwaysFail:
            body = "exit 3;"
        case .lines(let lines):
            try Self.write(lines, to: dir)
            body = Self.printLines
        case .failOnce(let lines):
            try Self.write(lines, to: dir)
            body = "exit 1 if $runs == 1;\n" + Self.printLines
        case .silent:
            body = "sleep 60;"
        case .ignoresTerm:
            body = "$SIG{TERM} = 'IGNORE'; sleep 60;"
        case .split(let first, let second):
            try first.write(to: dir.appending(path: "part1"))
            try second.write(to: dir.appending(path: "part2"))
            body = """
            local $/;
            open(my $a, '<:raw', "$dir/part1") or die; my $p1 = <$a>; close $a;
            open(my $b, '<:raw', "$dir/part2") or die; my $p2 = <$b>; close $b;
            binmode STDOUT;
            print $p1;
            select(undef, undef, undef, 0.2);
            print $p2;
            sleep 60;
            """
        }
        // 첫 인자는 프레임워크 경로. 그 뒤 인자를 기록하고, stream 이 아니면 바로 끝낸다.
        let source = """
        use strict; use warnings;
        $| = 1;
        my $dir = '\(dir.path)';
        my @args = @ARGV[1..$#ARGV];
        open(my $log, '>>', "$dir/invocations.log") or die; print $log join(' ', @args), "\\n"; close $log;
        open(my $pidf, '>', "$dir/pid") or die; print $pidf $$; close $pidf;
        exit 0 unless $args[0] eq 'stream';
        open(my $in, '<', "$dir/invocations.log") or die; my $runs = grep { /^stream/ } <$in>; close $in;
        \(body)
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
    }

    private static let printLines = """
    open(my $l, '<', "$dir/lines.jsonl") or die; print while <$l>; close $l;
    sleep 60;
    """

    private static func write(_ lines: [String], to dir: URL) throws {
        try (lines.joined(separator: "\n") + "\n").write(to: dir.appending(path: "lines.jsonl"), atomically: true, encoding: .utf8)
    }

    var invocations: [String] {
        let text = (try? String(contentsOf: dir.appending(path: "invocations.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    var streamRuns: Int { invocations.filter { $0.hasPrefix("stream") }.count }

    var pid: pid_t? {
        (try? String(contentsOf: dir.appending(path: "pid"), encoding: .utf8)).flatMap { pid_t($0) }
    }

    func client(silenceTimeout: TimeInterval = 10,
                log: (@Sendable (String, [String: String]) -> Void)? = nil) -> NowPlayingAdapterClient {
        NowPlayingAdapterClient(scriptURL: script, frameworkURL: framework, restartDelay: 0.05,
                                silenceTimeout: silenceTimeout, log: log)
    }
}

private func waitUntil(timeout: TimeInterval = 5, isolation: isolated (any Actor)? = #isolation,
                       _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

private func processIsGone(_ pid: pid_t) -> Bool { kill(pid, 0) != 0 && errno == ESRCH }

final class NowPlayingAdapterProcessTests: XCTestCase {
    func testStreamUpdatesCarryArtworkOnlyForSameTrack() async throws {
        let f = try fixtureLines()
        // 비어 있음 → A(앨범아트 있음) → A(앨범아트 아직 없음) → B(앨범아트 아직 없음) → B(앨범아트 있음)
        let fake = try FakeAdapter(.lines([f[0], f[3], f[2], f[6], f[7]]), testCase: self)
        let client = fake.client()
        let updates = Mutex<[NowPlaying?]>([])
        client.start(onUpdate: { song in updates.withLock { $0.append(song) } })
        defer { client.stop() }

        let arrived = await waitUntil { updates.withLock { $0.count } >= 5 }
        XCTAssertTrue(arrived)
        let got = updates.withLock { $0 }
        XCTAssertNil(got[0])
        XCTAssertNotNil(got[1]?.artworkData)
        XCTAssertEqual(got[2]?.artworkData, got[1]?.artworkData, "같은 곡이면 앨범아트가 잠깐 비어도 이전 것을 쓴다")
        XCTAssertEqual(got[3]?.title, "Fixture Song B")
        XCTAssertNil(got[3]?.artworkData, "다른 곡에는 이전 곡 앨범아트를 붙이지 않는다")
        XCTAssertNotNil(got[4]?.artworkData)
        XCTAssertEqual(fake.invocations.first, "stream --no-diff --debounce=100 --micros")
    }

    func testGivesUpAfterThreeConsecutiveFailures() async throws {
        let fake = try FakeAdapter(.alwaysFail, testCase: self)
        let client = fake.client()
        let availability = Mutex<[Bool]>([])
        client.start(onUpdate: { _ in }, onAvailability: { ok in availability.withLock { $0.append(ok) } })
        defer { client.stop() }

        let gaveUp = await waitUntil { availability.withLock { $0 } == [false] }
        XCTAssertTrue(gaveUp)
        XCTAssertEqual(fake.streamRuns, NowPlayingAdapterClient.maxConsecutiveFailures)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(fake.streamRuns, 3, "포기한 뒤에는 다시 시작하지 않는다")
        XCTAssertEqual(availability.withLock { $0 }, [false])
    }

    func testSilentProcessCountsAsFailureAndGivesUp() async throws {
        let fake = try FakeAdapter(.silent, testCase: self)
        let client = fake.client(silenceTimeout: 0.2)
        let availability = Mutex<[Bool]>([])
        client.start(onUpdate: { _ in }, onAvailability: { ok in availability.withLock { $0.append(ok) } })
        defer { client.stop() }

        XCTAssertTrue(availability.withLock { $0 }.isEmpty, "아직은 판단하지 않는다")
        let gaveUp = await waitUntil { availability.withLock { $0 } == [false] }
        XCTAssertTrue(gaveUp, "말 없는 프로세스도 3번 연속이면 사용 불가")
        XCTAssertEqual(fake.streamRuns, NowPlayingAdapterClient.maxConsecutiveFailures)
        // 포기하며 마지막 프로세스도 끝냈다.
        let pid = try XCTUnwrap(fake.pid)
        let gone = await waitUntil { processIsGone(pid) }
        XCTAssertTrue(gone, "시간 초과한 프로세스는 끝낸다")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fake.streamRuns, 3)
    }

    func testSilenceTimeoutDoesNotTouchProcessThatSpoke() async throws {
        let f = try fixtureLines()
        let fake = try FakeAdapter(.lines([f[0]]), testCase: self)
        let client = fake.client(silenceTimeout: 0.2)
        let availability = Mutex<[Bool]>([])
        client.start(onUpdate: { _ in }, onAvailability: { ok in availability.withLock { $0.append(ok) } })
        defer { client.stop() }

        let up = await waitUntil { availability.withLock { $0 } == [true] }
        XCTAssertTrue(up)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(fake.streamRuns, 1, "한 번이라도 줄을 낸 프로세스는 시간 초과로 끝내지 않는다")
        XCTAssertEqual(availability.withLock { $0 }, [true])
    }

    func testLineSplitAcrossTwoWritesIsDecodedOnce() async throws {
        // 줄 하나를 두 번에 나눠 받는다. 한글 제목 중간(UTF-8 3바이트 글자 한가운데)에서 자른다.
        let line = #"{"type":"data","diff":false,"payload":{"title":"가나다 제목","artist":"가짜","playing":true,"bundleIdentifier":"x.y"}}"# + "\n"
        let bytes = Data(line.utf8)
        let cut = try XCTUnwrap(bytes.firstRange(of: Data("나".utf8))).lowerBound + 1
        let fake = try FakeAdapter(.split(first: bytes.prefix(cut), second: bytes.suffix(from: cut)), testCase: self)
        let client = fake.client()
        let updates = Mutex<[NowPlaying?]>([])
        client.start(onUpdate: { song in updates.withLock { $0.append(song) } })
        defer { client.stop() }

        let arrived = await waitUntil { !updates.withLock { $0 }.isEmpty }
        XCTAssertTrue(arrived)
        try await Task.sleep(for: .milliseconds(300))
        let got = updates.withLock { $0 }
        XCTAssertEqual(got.count, 1, "반쪽 줄로는 갱신하지 않고, 다 받은 뒤 한 번만 갱신한다")
        XCTAssertEqual(got.first??.title, "가나다 제목")
    }

    func testRecoversAfterOneFailureAndStopKillsChild() async throws {
        let f = try fixtureLines()
        let fake = try FakeAdapter(.failOnce(thenLines: [f[3]]), testCase: self)
        let client = fake.client()
        let updates = Mutex<[NowPlaying?]>([])
        let availability = Mutex<[Bool]>([])
        client.start(onUpdate: { song in updates.withLock { $0.append(song) } },
                     onAvailability: { ok in availability.withLock { $0.append(ok) } })

        let recovered = await waitUntil { updates.withLock { $0.contains { $0 != nil } } }
        XCTAssertTrue(recovered)
        XCTAssertEqual(fake.streamRuns, 2)
        XCTAssertEqual(availability.withLock { $0 }, [true], "한 번 실패하고 되살아난 것은 사용 불가가 아니다")

        let pid = try XCTUnwrap(fake.pid)
        XCTAssertFalse(processIsGone(pid))
        client.stop()
        let gone = await waitUntil { processIsGone(pid) }
        XCTAssertTrue(gone, "stop() 은 어댑터 프로세스를 끝낸다")
    }

    /// 앱이 죽으면(크래시·SIGKILL) 앱이 쥔 stdin 쓰기 끝이 닫힌다. 그것만으로 어댑터가 끝나야 한다.
    private func launchStreamAsTheClientDoes(_ fake: FakeAdapter) throws -> (Process, Pipe) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/perl")
        process.arguments = NowPlayingAdapterClient.streamArguments(script: fake.script, framework: fake.framework)
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return (process, stdin)
    }

    func testAdapterEndsWhenTheAppSideOfStdinCloses() async throws {
        let fake = try FakeAdapter(.silent, testCase: self)
        let (process, stdin) = try launchStreamAsTheClientDoes(fake)
        addTeardownBlock { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let started = await waitUntil { fake.pid != nil }
        XCTAssertTrue(started)
        XCTAssertEqual(fake.pid, process.processIdentifier, "감시자를 붙여도 어댑터는 띄운 그 프로세스(pid)다")
        XCTAssertEqual(fake.streamRuns, 1)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(process.isRunning, "stdin 이 열려 있는 동안은 계속 돈다")

        try stdin.fileHandleForWriting.close() // 앱 프로세스가 죽은 것과 같다
        let gone = await waitUntil(timeout: 3) { !process.isRunning }
        XCTAssertTrue(gone, "부모(앱)가 사라지면 어댑터도 끝난다")
    }

    func testParentDeathEscalatesToKillWhenAdapterIgnoresTerm() async throws {
        let fake = try FakeAdapter(.ignoresTerm, testCase: self)
        let (process, stdin) = try launchStreamAsTheClientDoes(fake)
        addTeardownBlock { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let started = await waitUntil { fake.pid != nil }
        XCTAssertTrue(started)
        try await Task.sleep(for: .milliseconds(200))

        try stdin.fileHandleForWriting.close()
        let gone = await waitUntil(timeout: 5) { !process.isRunning }
        XCTAssertTrue(gone, "SIGTERM 을 놓쳐도 감시자가 SIGKILL 로 끝낸다")
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(process.terminationStatus, SIGKILL)
    }

    func testSendRunsAdapterWithCommandArguments() async throws {
        let fake = try FakeAdapter(.lines([]), testCase: self)
        let client = fake.client()
        client.send(.togglePlay)
        client.send(.seek(seconds: 90))
        let done = await waitUntil { fake.invocations == ["send 2", "seek 90000000"] }
        XCTAssertTrue(done, "\(fake.invocations)")
    }
}

// MARK: 코디네이터 연결

/// 모든 요청을 연결 거부로 만든다. 코디네이터 시험이 진짜 Pear(127.0.0.1:26538)에 닿지 않게 한다.
private final class DownProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)) }
    override func stopLoading() {}
}

/// `body` 가 nil 이면 204(재생 중인 곡 없음), 아니면 200 + 본문.
private final class SongProtocol: URLProtocol {
    static let body = Mutex<Data?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = Self.body.withLock { $0 }
        let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 204 : 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private struct NoToken: TokenStore {
    func read() -> String? { nil }
    func write(_ s: String?) throws {}
}

private struct FixedToken: TokenStore {
    func read() -> String? { "tok" }
    func write(_ s: String?) throws {}
}

final class NowPlayingCoordinatorTests: XCTestCase {
    @MainActor
    private func makeCoordinator(system: NowPlayingAdapterClient?, order: [MusicSourceKind] = [.pear, .nowPlaying],
                                 pearProtocol: AnyClass = DownProtocol.self, tokens: any TokenStore = NoToken(),
                                 eventLog: EventLog? = nil) throws -> MusicCoordinator {
        let defaults = try makeTestDefaults("system")
        let dir = FileManager.default.temporaryDirectory.appending(path: "achird-art-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [pearProtocol]
        let store = SettingsStore(defaults: defaults)
        store.settings.musicSourceOrder = order
        return MusicCoordinator(client: PearClient(tokens: tokens, session: URLSession(configuration: config)),
                                settings: store, artwork: ArtworkCache(directory: dir) { _ in Data() },
                                eventLog: eventLog, system: system)
    }

    @MainActor
    func testSystemSourceIsShownAndCommandsGoToIt() async throws {
        let f = try fixtureLines()
        let fake = try FakeAdapter(.lines([f[3]]), testCase: self)
        let coordinator = try makeCoordinator(system: fake.client())
        coordinator.start()
        defer { coordinator.stop() }

        XCTAssertFalse(coordinator.systemSourceAvailable, "첫 줄을 받기 전에는 아직 아니다")
        let shown = await waitUntil { coordinator.current != nil }
        XCTAssertTrue(shown)
        XCTAssertEqual(coordinator.current?.source, .nowPlaying)
        XCTAssertEqual(coordinator.current?.title, "Fixture Song A")
        XCTAssertNotNil(coordinator.current?.artworkData)
        XCTAssertTrue(coordinator.systemSourceAvailable)
        XCTAssertEqual(coordinator.systemState, "Now Playing 사용 가능")
        XCTAssertNotNil(coordinator.lastSourceSwitch)

        coordinator.send(.next)
        let sent = await waitUntil { fake.invocations.contains("send 4") }
        XCTAssertTrue(sent)
        // 탐색은 막대가 되돌아가지 않게 먼저 화면에 반영하고 어댑터로 보낸다.
        coordinator.send(.seek(seconds: 50))
        XCTAssertEqual(coordinator.current?.elapsed ?? 0, 50, accuracy: 0.001)
        let sought = await waitUntil { fake.invocations.contains("seek 50000000") }
        XCTAssertTrue(sought)

        let pid = try XCTUnwrap(fake.pid)
        coordinator.stop()
        let gone = await waitUntil { processIsGone(pid) }
        XCTAssertTrue(gone, "코디네이터를 멈추면 어댑터도 끝난다")
    }

    @MainActor
    func testSourceSwitchesBetweenSystemAndPearAndLogsIt() async throws {
        let f = try fixtureLines()
        let fake = try FakeAdapter(.lines([f[3]]), testCase: self)
        let pearURL = try XCTUnwrap(Bundle.module.url(forResource: "pear-song", withExtension: "json", subdirectory: "Fixtures"))
        let pearSong = try Data(contentsOf: pearURL)
        SongProtocol.body.withLock { $0 = nil }
        let logDir = FileManager.default.temporaryDirectory.appending(path: "achird-log-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: logDir) }
        let log = EventLog(directory: logDir)
        let coordinator = try makeCoordinator(system: fake.client(), pearProtocol: SongProtocol.self, tokens: FixedToken(), eventLog: log)
        coordinator.start()
        defer { coordinator.stop() }

        let system = await waitUntil { coordinator.current?.source == .nowPlaying }
        XCTAssertTrue(system, "Pear 가 재생 중이 아니면 시스템 출처가 보인다")
        // Pear 재생이 시작되면(둘 다 재생 중이면 순서가 앞선 Pear) Pear 로 넘어간다.
        SongProtocol.body.withLock { $0 = pearSong }
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.current?.source, .pear)
        // Pear 가 곡을 놓으면 다시 시스템 출처.
        SongProtocol.body.withLock { $0 = nil }
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.current?.source, .nowPlaying)

        let switches = log.recentLines.filter { $0.contains(#""ev":"source""#) }
        XCTAssertEqual(switches.count, 3, "\(switches)")
        XCTAssertTrue(switches[0].contains(#""to":"nowPlaying""#))
        XCTAssertTrue(switches[1].contains(#""to":"pear""#))
        XCTAssertTrue(switches[2].contains(#""to":"nowPlaying""#))
        XCTAssertFalse(log.recentLines.contains { $0.contains("Fixture") || $0.contains("가짜") }, "제목·아티스트는 로그에 남기지 않는다")
    }

    /// 곡이 바뀌는 사이 잠깐 온 "재생 없음"에 멈춘 Pear 의 옛 곡이나 빈 화면이 끼어들지 않는다. 계속 비어 있으면 사라진다.
    @MainActor
    func testBriefGapBetweenSongsKeepsSource() async throws {
        let f = try fixtureLines()
        let logDir = FileManager.default.temporaryDirectory.appending(path: "achird-log-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: logDir) }
        let log = EventLog(directory: logDir)
        let fake = try FakeAdapter(.lines([f[3], f[0], f[7]]), testCase: self)
        let coordinator = try makeCoordinator(system: fake.client(), order: [.nowPlaying], eventLog: log)
        coordinator.start()
        defer { coordinator.stop() }
        let changed = await waitUntil { coordinator.current?.title == "Fixture Song B" }
        XCTAssertTrue(changed)
        XCTAssertEqual(log.recentLines.filter { $0.contains(#""ev":"source""#) }.count, 1)

        let ended = try FakeAdapter(.lines([f[3], f[0]]), testCase: self)
        let other = try makeCoordinator(system: ended.client(), order: [.nowPlaying])
        other.start()
        defer { other.stop() }
        let shown = await waitUntil { other.current != nil }
        XCTAssertTrue(shown)
        let gone = await waitUntil { other.current == nil }
        XCTAssertTrue(gone)
    }

    @MainActor
    func testImpossiblePearPauseUsesMatchingSystemClockAndPreservesRealEnd() async throws {
        let line = #"{"type":"data","payload":{"title":"Clock","artist":"Singer","bundleIdentifier":"com.github.th-ch.youtube-music","playing":false,"playbackRate":0,"durationMicros":139058820,"elapsedTimeMicros":93965727}}"#
        let fake = try FakeAdapter(.lines([line]), testCase: self)
        func pear(title: String, elapsed: Double) throws -> Data {
            let song: [String: Any] = ["title": title, "artist": "Singer", "album": "Album", "isPaused": true,
                                       "songDuration": 139, "elapsedSeconds": elapsed, "videoId": title]
            return try JSONSerialization.data(withJSONObject: song)
        }
        let bad = try pear(title: "Clock", elapsed: 2333)
        SongProtocol.body.withLock { $0 = bad }
        let coordinator = try makeCoordinator(system: fake.client(), pearProtocol: SongProtocol.self, tokens: FixedToken())
        coordinator.start()
        defer {
            coordinator.stop()
            SongProtocol.body.withLock { $0 = nil }
        }
        let ready = await waitUntil { coordinator.systemUpdatedAt != nil && coordinator.current?.source == .pear }
        XCTAssertTrue(ready)
        XCTAssertEqual(coordinator.current?.album, "Album")
        XCTAssertTrue(coordinator.hasPlaybackPosition)
        XCTAssertEqual(coordinator.playbackPosition, 93.965727, accuracy: 0.000001)
        let end = try pear(title: "Clock", elapsed: 139)
        SongProtocol.body.withLock { $0 = end }
        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.playbackPosition, 139)
        let other = try pear(title: "Other", elapsed: 2333)
        SongProtocol.body.withLock { $0 = other }
        await coordinator.pollOnce()
        XCTAssertFalse(coordinator.hasPlaybackPosition)
    }

    @MainActor
    func testUnavailableLabelNamesOSAndAdapterVersion() async throws {
        let fake = try FakeAdapter(.alwaysFail, testCase: self)
        let coordinator = try makeCoordinator(system: fake.client())
        coordinator.start()
        defer { coordinator.stop() }

        let unavailable = await waitUntil { coordinator.systemState.hasPrefix("Now Playing 사용 불가") }
        XCTAssertTrue(unavailable)
        XCTAssertFalse(coordinator.systemSourceAvailable)
        XCTAssertTrue(coordinator.systemState.hasPrefix("Now Playing 사용 불가(macOS "))
        XCTAssertTrue(coordinator.systemState.hasSuffix(", adapter v0.7.7)"))
        XCTAssertNil(coordinator.current)
    }

    @MainActor
    func testAdapterNotStartedWhenOrderExcludesIt() async throws {
        let f = try fixtureLines()
        let fake = try FakeAdapter(.lines([f[3]]), testCase: self)
        let coordinator = try makeCoordinator(system: fake.client(), order: [.pear])
        coordinator.start()
        defer { coordinator.stop() }

        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fake.streamRuns, 0)
        XCTAssertNil(coordinator.current)
        XCTAssertFalse(coordinator.systemSourceAvailable)
        XCTAssertEqual(coordinator.systemState, "Now Playing 사용 안 함")
    }

    /// 카드 높이를 정하는 값(곡 있음·진행 막대)은 경과가 바뀔 때 알리지 않는다. 노치가 펼친 동안 매초 높이를 다시 계산하지 않게.
    @MainActor
    func testElapsedChangeDoesNotNotifyHeightShape() async throws {
        let f = try fixtureLines()
        let fake = try FakeAdapter(.lines([f[3]]), testCase: self)
        let coordinator = try makeCoordinator(system: fake.client())
        XCTAssertFalse(coordinator.hasSong)
        XCTAssertFalse(coordinator.hasDuration)
        coordinator.start()
        defer { coordinator.stop() }
        let shown = await waitUntil { coordinator.current != nil }
        XCTAssertTrue(shown)
        XCTAssertTrue(coordinator.hasSong)
        XCTAssertTrue(coordinator.hasDuration)

        let shapeChanged = Mutex(false)
        let currentChanged = Mutex(false)
        withObservationTracking { _ = coordinator.hasSong; _ = coordinator.hasDuration } onChange: { shapeChanged.withLock { $0 = true } }
        withObservationTracking { _ = coordinator.current } onChange: { currentChanged.withLock { $0 = true } }
        coordinator.send(.seek(seconds: 50))
        XCTAssertEqual(coordinator.current?.elapsed ?? 0, 50, accuracy: 0.001)
        XCTAssertTrue(currentChanged.withLock { $0 }, "경과는 current 로는 알린다")
        XCTAssertFalse(shapeChanged.withLock { $0 }, "높이에 영향 없는 변화")
    }

    @MainActor
    func testWithoutAdapterResourcesStateSaysSo() throws {
        let coordinator = try makeCoordinator(system: nil)
        XCTAssertFalse(coordinator.systemSourceAvailable)
        XCTAssertEqual(coordinator.systemState, "Now Playing 어댑터 없음")
    }
}
