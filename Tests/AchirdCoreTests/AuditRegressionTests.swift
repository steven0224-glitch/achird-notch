import CryptoKit
import Foundation
import Synchronization
import XCTest
@testable import AchirdCore

// MARK: - AudioCenter

private final class GateHAL: AudioHAL, @unchecked Sendable {
    private let state = Mutex<(
        snap: AudioSnapshot,
        snapshotGates: [DispatchSemaphore],
        snapshotStarted: [DispatchSemaphore],
        leftoverGate: DispatchSemaphore?,
        leftoverStarted: DispatchSemaphore?,
        handler: (@Sendable (AudioHALChange) -> Void)?
    )>((AudioSnapshot(processes: [], devices: [], defaultOutputUID: nil, parents: [:], ownPID: 1), [], [], nil, nil, nil))

    init(_ snap: AudioSnapshot) { state.withLock { $0.snap = snap } }

    var snap: AudioSnapshot {
        get { state.withLock { $0.snap } }
        set { state.withLock { $0.snap = newValue } }
    }
    var hasChangeHandler: Bool { state.withLock { $0.handler != nil } }

    func enqueueSnapshotGate(started: DispatchSemaphore, release: DispatchSemaphore) {
        state.withLock {
            $0.snapshotStarted.append(started)
            $0.snapshotGates.append(release)
        }
    }

    func setLeftoverGate(started: DispatchSemaphore, release: DispatchSemaphore) {
        state.withLock {
            $0.leftoverStarted = started
            $0.leftoverGate = release
        }
    }

    func snapshot() async throws -> AudioSnapshot {
        let pair: (DispatchSemaphore?, DispatchSemaphore?, AudioSnapshot) = state.withLock { s in
            let st = s.snapshotStarted.isEmpty ? nil : s.snapshotStarted.removeFirst()
            let rel = s.snapshotGates.isEmpty ? nil : s.snapshotGates.removeFirst()
            return (st, rel, s.snap)
        }
        if let st = pair.0, let rel = pair.1 {
            return await withCheckedContinuation { c in
                DispatchQueue.global().async {
                    st.signal()
                    rel.wait()
                    c.resume(returning: pair.2)
                }
            }
        }
        return pair.2
    }

    func setDefaultOutput(uid: String) async throws {}

    func removeLeftoverAggregates() async -> Int {
        let pair: (DispatchSemaphore?, DispatchSemaphore?) = state.withLock { s in
            defer { s.leftoverStarted = nil; s.leftoverGate = nil }
            return (s.leftoverStarted, s.leftoverGate)
        }
        if let st = pair.0, let rel = pair.1 {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async {
                    st.signal()
                    rel.wait()
                    c.resume()
                }
            }
        }
        return 0
    }

    func setChangeHandler(_ h: (@Sendable (AudioHALChange) -> Void)?) {
        state.withLock { $0.handler = h }
    }
}

private final class StubSession: TapSessionHandle, @unchecked Sendable {
    let stats = AudioRenderStats()
    let formatSummary = "f32 2ch"
    let sampleRate = 48_000.0
    let deviceLatencyFrames = 256
    let needsRebuild = false
    func retarget(processObjects: [UInt32]) async throws {}
    func retune(render: RenderParams, eqGains: [Double]?) {}
    func destroy() async {}
}

private final class CountingTapFactory: TapFactory, @unchecked Sendable {
    private let count = Mutex(0)
    var created: Int { count.withLock { $0 } }
    func makeSession(_ spec: TapSpec, device: OutputDevice) async throws -> any TapSessionHandle {
        count.withLock { $0 += 1 }
        return StubSession()
    }
}

private struct GrantedProbe: SystemAudioProbing {
    func run(ownPID: Int32) async -> SystemAudioProbeResult { .granted }
}

// MARK: - Pear / MusicCoordinator

private final class AuditStubProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest, Data?) throws -> (Int, Data)
    static let handler = Mutex<Handler?>(nil)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody
        guard let handler = Self.handler.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (status, data) = try handler(request, body)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class CountingTokenStore: TokenStore {
    private let state = Mutex<(token: String?, writes: Int)>((nil, 0))
    init(_ initial: String? = nil) { state.withLock { $0.token = initial } }
    var writeCount: Int { state.withLock { $0.writes } }
    func read() -> String? { state.withLock { $0.token } }
    func write(_ s: String?) {
        state.withLock {
            $0.token = s
            $0.writes += 1
        }
    }
}

// MARK: - Clipboard

@MainActor
private final class BrokenTIFFPasteboard: PasteboardAccessing {
    private(set) var changeCount = 0
    private var nextRead = PasteboardRead(content: nil, imageBytes: nil)

    func pushText(_ s: String) {
        nextRead = PasteboardRead(content: .text(s), imageBytes: nil)
        changeCount += 1
    }

    func pushBrokenTIFF() {
        let garbage = Data("not-a-tiff".utf8)
        nextRead = PasteboardRead(content: nil, imageBytes: garbage.count, deferredTIFF: garbage)
        changeCount += 1
    }

    var types: Set<String> { [] }
    var sourceBundleID: String? { nil }
    func readContent() -> PasteboardRead { nextRead }
    func write(_ content: ClipboardContent, selfMarker: String) -> Int { changeCount += 1; return changeCount }
    func clear() -> Int { changeCount += 1; return changeCount }
}

private final class AlwaysFailingKeys: SymmetricKeyProvider {
    struct Denied: Error {}
    func key() throws -> SymmetricKey { throw Denied() }
}

// MARK: - Tests

final class AuditRegressionTests: XCTestCase {
    override func tearDown() {
        AuditStubProtocol.handler.withLock { $0 = nil }
        super.tearDown()
    }

    private func audioSnapshot(running: Bool) -> AudioSnapshot {
        let dev = AudioDeviceRecord(id: 1, uid: "A", name: "스피커", transport: .builtIn,
                                    outputChannels: 2, isHidden: false, nominalSampleRate: 48_000)
        let proc = AudioProcessRecord(objectID: 10, pid: 100, bundleID: "com.x",
                                      isRunningOutput: running, deviceUIDs: ["A"])
        return AudioSnapshot(processes: [proc], devices: [dev], defaultOutputUID: "A", parents: [:], ownPID: 1)
    }

    private func btDevice(_ uid: String, _ name: String) -> AudioDeviceRecord {
        AudioDeviceRecord(id: 1, uid: uid, name: name, transport: .bluetooth,
                          outputChannels: 2, isHidden: false, nominalSampleRate: 48_000)
    }

    @MainActor
    private func makeAudioCenter(_ name: String, hal: GateHAL, factory: CountingTapFactory,
                                 clock: Date = Date(timeIntervalSince1970: 1_000)) throws -> AudioCenter {
        let defaults = try makeTestDefaults("audit-audio-\(name)")
        let settings = SettingsStore(defaults: defaults)
        settings.settings.audioEnabled = true
        settings.settings.setAppVolume(0.5, for: "com.x")
        let perm = SystemAudioPermissionStore(defaults: defaults)
        perm.record(.granted, at: clock)
        return AudioCenter(hal: hal, taps: factory, probe: GrantedProbe(), settings: settings, permission: perm,
                           runningApps: { [RunningAppRecord(pid: 100, bundleID: "com.x", name: "X", isRegular: true)] },
                           now: { clock }, log: { _, _ in })
    }

    // 1. AudioCenter.refresh: 늦게 돌아온 이전 스냅숏이 최신 상태를 덮어쓰지 않는다.
    @MainActor
    func testAudioCenterIgnoresOutOfOrderOlderSnapshot() async throws {
        let hal = GateHAL(audioSnapshot(running: true))
        let factory = CountingTapFactory()
        let center = try makeAudioCenter("stale-snap", hal: hal, factory: factory)

        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        hal.enqueueSnapshotGate(started: started, release: release)

        let stale = Task { await center.refresh() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { started.wait(); c.resume() }
        }
        // 최신 스냅숏(소리 멈춤)이 먼저 적용된다.
        hal.snap = audioSnapshot(running: false)
        await center.refresh()
        XCTAssertTrue(center.sessions.isEmpty)

        // 이제 오래된 스냅숏(소리 재생 중)을 풀어 주어도 무시돼야 한다.
        release.signal()
        await stale.value
        XCTAssertTrue(center.sessions.isEmpty)
        XCTAssertEqual(factory.created, 0)
    }

    // 2. AudioCenter.start 도중 stop 이 호출되면 재개 후에도 리스너·세션을 만들지 않는다.
    @MainActor
    func testAudioCenterStopDuringStartCancelsActivation() async throws {
        let hal = GateHAL(audioSnapshot(running: true))
        let factory = CountingTapFactory()
        let center = try makeAudioCenter("stop-during-start", hal: hal, factory: factory)

        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        hal.setLeftoverGate(started: started, release: release)

        let starting = Task { await center.start() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { started.wait(); c.resume() }
        }
        await center.stop()
        release.signal()
        await starting.value

        XCTAssertFalse(hal.hasChangeHandler)
        XCTAssertEqual(factory.created, 0)
        XCTAssertTrue(center.sessions.isEmpty)
    }

    // 3. EarphoneMonitor: quietFor 중인 장치가 동시에 연결된 다른 새 이어폰 알림을 가리지 않는다.
    @MainActor
    func testEarphoneQuietDeviceDoesNotHideOtherNewDevice() async {
        let list = Mutex<[AudioDeviceRecord]?>([btDevice("a", "옛 이어폰")])
        let clock = Mutex(Date(timeIntervalSince1970: 0))
        let monitor = EarphoneMonitor(devices: { list.withLock { $0 } }, battery: { _ in nil },
                                      sleep: { _ in try await Task.sleep(for: .seconds(60)) },
                                      now: { clock.withLock { $0 } })
        await monitor.refresh()
        list.withLock { $0 = [] }
        await monitor.refresh() // a 가 끊겨 lastSeen[a] = 0 기록
        clock.withLock { $0 += 10 } // quietFor(60초) 안
        list.withLock { $0 = [btDevice("a", "옛 이어폰"), btDevice("b", "새 이어폰")] }
        await monitor.refresh()
        XCTAssertEqual(monitor.connection?.uid, "b")
    }

    // 4. EarphoneMonitor: 늦게 돌아온 이전 refresh 가 최신 연결 알림을 지우지 않는다.
    @MainActor
    func testEarphoneStaleRefreshDoesNotHideNewConnection() async {
        let call = Mutex(0)
        let firstStarted = DispatchSemaphore(value: 0)
        let firstRelease = DispatchSemaphore(value: 0)
        let monitor = EarphoneMonitor(
            devices: {
                let n = call.withLock { $0 += 1; return $0 }
                if n == 1 { return [] }
                if n == 2 {
                    return await withCheckedContinuation { c in
                        DispatchQueue.global().async {
                            firstStarted.signal()
                            firstRelease.wait()
                            c.resume(returning: [])
                        }
                    }
                }
                return [AudioDeviceRecord(id: 2, uid: "b", name: "새 이어폰", transport: .bluetooth,
                                          outputChannels: 2, isHidden: false, nominalSampleRate: 48_000)]
            },
            battery: { _ in nil },
            sleep: { _ in try await Task.sleep(for: .seconds(60)) },
            now: { Date(timeIntervalSince1970: 100) }
        )
        await monitor.refresh() // 초기 빈 목록
        let stale = Task { await monitor.refresh() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { firstStarted.wait(); c.resume() }
        }
        await monitor.refresh() // 새 이어폰 연결 적용
        XCTAssertEqual(monitor.connection?.uid, "b")
        firstRelease.signal()
        await stale.value
        XCTAssertEqual(monitor.connection?.uid, "b")
    }

    // 5. ClipboardMonitor: 저장 실패 상태에서 손상된 TIFF 복사가 와도 persistenceError 가 지워지지 않는다.
    @MainActor
    func testBrokenTIFFDoesNotClearPersistenceError() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "audit-clip-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let defaults = try makeTestDefaults("audit-clip")
        let settings = SettingsStore(defaults: defaults)
        let store = ClipboardStore(directory: dir.appending(path: "store"), keys: AlwaysFailingKeys(), maxItems: 50)
        let log = EventLog(directory: dir.appending(path: "logs"))
        let pb = BrokenTIFFPasteboard()
        let monitor = ClipboardMonitor(settings: settings, store: store, eventLog: log, pasteboard: pb)

        pb.pushText("메모리 전용")
        monitor.poll()
        await monitor.settled()
        XCTAssertNotNil(monitor.persistenceError)

        pb.pushBrokenTIFF()
        monitor.poll()
        await monitor.settled()
        XCTAssertNotNil(monitor.persistenceError, "디스크에 쓰지 않은 TIFF 변환 실패가 기존 저장 오류를 지우면 안 된다")
    }

    // 6. PearClient.authorize: 동시 호출 시 두 번째 대기자도 리턴 직후 토큰이 저장돼 있고 키체인 쓰기는 한 번만 일어난다.
    func testConcurrentAuthorizeCompletesTokenSaveForAllWaiters() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuditStubProtocol.self]
        let tokens = CountingTokenStore(nil)
        let client = PearClient(tokens: tokens, session: URLSession(configuration: config))
        let gate = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        AuditStubProtocol.handler.withLock {
            $0 = { _, _ in
                started.signal()
                gate.wait()
                return (200, Data(#"{"accessToken":"tok-shared"}"#.utf8))
            }
        }

        let first = Task { try await client.authorize() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { started.wait(); c.resume() }
        }
        let second = Task { try await client.authorize() }
        try await Task.sleep(for: .milliseconds(30))
        gate.signal()

        try await second.value
        let secondSawToken = await client.hasToken
        try await first.value
        XCTAssertTrue(secondSawToken)
        XCTAssertEqual(tokens.read(), "tok-shared")
        XCTAssertEqual(tokens.writeCount, 1)
    }

    // 7. MusicCoordinator: 탐색 전에 출발한 느린 poll 응답이 방금 옮긴 위치를 되돌리지 않는다.
    @MainActor
    func testMusicCoordinatorIgnoresStalePollAfterSeek() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuditStubProtocol.self]
        let tokens = CountingTokenStore("tok")
        let client = PearClient(tokens: tokens, session: URLSession(configuration: config))
        let defaults = try makeTestDefaults("audit-music-seek")
        let settings = SettingsStore(defaults: defaults)
        let artDir = FileManager.default.temporaryDirectory.appending(path: "audit-art-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: artDir) }
        let coordinator = MusicCoordinator(client: client, settings: settings,
                                           artwork: ArtworkCache(directory: artDir, fetch: { _ in Data() }),
                                           now: { Date(timeIntervalSince1970: 1_000) })

        let pollIndex = Mutex(0)
        let slowStarted = DispatchSemaphore(value: 0)
        let slowRelease = DispatchSemaphore(value: 0)
        AuditStubProtocol.handler.withLock {
            $0 = { req, _ in
                if req.url?.path().hasSuffix("/seek-to") == true { return (204, Data()) }
                let n = pollIndex.withLock { $0 += 1; return $0 }
                if n == 2 {
                    slowStarted.signal()
                    slowRelease.wait()
                    let old: [String: Any] = ["title": "곡", "artist": "가수", "songDuration": 200,
                                              "videoId": "fakeVideo01", "isPaused": true, "elapsedSeconds": 10]
                    return (200, try JSONSerialization.data(withJSONObject: old))
                }
                let seconds = n == 1 ? 10 : 80
                let json: [String: Any] = ["title": "곡", "artist": "가수", "songDuration": 200,
                                           "videoId": "fakeVideo01", "isPaused": true, "elapsedSeconds": seconds]
                return (200, try JSONSerialization.data(withJSONObject: json))
            }
        }

        await coordinator.pollOnce()
        XCTAssertEqual(coordinator.current?.elapsed, 10)

        let slowPoll = Task { await coordinator.pollOnce() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { slowStarted.wait(); c.resume() }
        }
        coordinator.send(.seek(seconds: 80))
        XCTAssertEqual(coordinator.current?.elapsed, 80)

        slowRelease.signal()
        await slowPoll.value
        XCTAssertEqual(coordinator.current?.elapsed, 80, "느린 이전 폴링이 방금 탐색한 위치를 되돌리면 안 된다")
        coordinator.stop()
    }

    // 8. MusicCoordinator: 승인 대기 중 Pear 를 끄면 승인이 끝나도 .off 상태를 덮어쓰지 않는다.
    @MainActor
    func testMusicCoordinatorDisablingPearCancelsInFlightAuthorization() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuditStubProtocol.self]
        let tokens = CountingTokenStore(nil)
        let client = PearClient(tokens: tokens, session: URLSession(configuration: config))
        let defaults = try makeTestDefaults("audit-music-off")
        let settings = SettingsStore(defaults: defaults)
        let artDir = FileManager.default.temporaryDirectory.appending(path: "audit-art-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: artDir) }
        let coordinator = MusicCoordinator(client: client, settings: settings,
                                           artwork: ArtworkCache(directory: artDir, fetch: { _ in Data() }),
                                           now: { Date(timeIntervalSince1970: 1_000) })

        let authStarted = DispatchSemaphore(value: 0)
        let authRelease = DispatchSemaphore(value: 0)
        AuditStubProtocol.handler.withLock {
            $0 = { req, _ in
                if req.url?.path().hasPrefix("/auth") == true {
                    authStarted.signal()
                    authRelease.wait()
                    return (403, Data())
                }
                return (401, Data())
            }
        }

        await coordinator.pollOnce(waitForAuthorization: false)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { authStarted.wait(); c.resume() }
        }
        XCTAssertEqual(coordinator.pearState, "Pear 에서 승인 대기 중")

        settings.settings.musicSourceOrder = [.nowPlaying]
        await coordinator.pollOnce(waitForAuthorization: false)
        XCTAssertEqual(coordinator.pearState, "사용 안 함")

        authRelease.signal()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(coordinator.pearState, "사용 안 함")
        coordinator.stop()
    }

    // 9. DMGInstaller.install: 기존 앱을 휴지통으로 보냈는데 경로가 nil 이고 rename 이 실패하면 oldAppInTrash 를 던진다.
    func testDMGInstallReportsOldAppInTrashWhenTrashURLIsNil() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "audit-dmg-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let srcApp = root.appending(path: "src/Demo.app", directoryHint: .isDirectory)
        let dest = root.appending(path: "dest", directoryHint: .isDirectory)
        let existing = dest.appending(path: "Demo.app", directoryHint: .isDirectory)
        try fm.createDirectory(at: srcApp.appending(path: "Contents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: existing.appending(path: "Contents"), withIntermediateDirectories: true)

        XCTAssertThrowsError(try DMGInstaller.install(
            app: srcApp, into: dest, replaceExisting: true, sourceCodesignOK: false,
            copy: { _, staged in
                // staged 를 만들지 않아 renamex 가 ENOENT 로 실패하게 한다.
                _ = staged
            },
            trash: { url in
                try fm.removeItem(at: url)
                return nil
            }
        )) { error in
            XCTAssertEqual(error as? DMGError, .oldAppInTrash)
        }
    }
}
