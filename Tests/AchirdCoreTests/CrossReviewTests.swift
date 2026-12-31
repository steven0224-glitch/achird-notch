import AppKit
import CoreLocation
import Foundation
import XCTest
@testable import AchirdCore

private final class NilBothReceiver: NSFilePromiseReceiver {
    static func install() {
        let body: @convention(block) (AnyObject, NSURL, NSDictionary, OperationQueue,
                                      @escaping @convention(block) (NSURL?, NSError?) -> Void) -> Void = { _, _, _, queue, reader in
            nonisolated(unsafe) let reader = reader
            queue.addOperation { reader(nil, nil) }
        }
        class_addMethod(NilBothReceiver.self,
                        #selector(NSFilePromiseReceiver.receivePromisedFiles(atDestination:options:operationQueue:reader:)),
                        imp_implementationWithBlock(body), "v@:@@@@?")
    }
}

private struct MemoryTokenStore: TokenStore {
    let token: String?
    func read() -> String? { token }
    func write(_ s: String?) throws {}
}

private final class StubPearProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (code, data) = Self.handler?(request) ?? (503, Data())
        if code == 0 {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class CrossReviewTests: XCTestCase {
    // MARK: LocationResolver.fallback

    func testLocationFallbackRejectsNegativeAccuracyAndPicksNewestValidCandidate() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func place(lat: Double, age: TimeInterval, accuracy: CLLocationAccuracy = 10) -> CLLocation {
            CLLocation(coordinate: .init(latitude: lat, longitude: 127), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: 1,
                       timestamp: now.addingTimeInterval(-age))
        }

        // horizontalAccuracy < 0 은 무효 좌표다.
        XCTAssertNil(LocationResolver.fallback(place(lat: 37, age: 60, accuracy: -1), now: now))

        // 앞선 캐시가 12시간을 넘겨 만료돼도 시스템의 유효한 최근 위치를 돌려줘야 한다.
        let expired = place(lat: 35, age: 13 * 3600)
        let recent = place(lat: 37, age: 1800)
        XCTAssertEqual(LocationResolver.fallback(candidates: [expired, recent], now: now)?.lat, 37)

        // 둘 다 유효하면 더 최근 위치를 고르고, 최신 후보가 무효 정확도면 다음 유효 후보로 내려간다.
        let olderValid = place(lat: 36, age: 3600)
        let invalidNewest = place(lat: 38, age: 10, accuracy: -1)
        XCTAssertEqual(LocationResolver.fallback(candidates: [olderValid, recent], now: now)?.lat, 37)
        XCTAssertEqual(LocationResolver.fallback(candidates: [invalidNewest, olderValid], now: now)?.lat, 36)
    }

    // MARK: MusicCoordinator.receive(system:)

    func testMusicCoordinatorIgnoresLateSystemNilWhenStopped() throws {
        let defaults = try makeTestDefaults("MusicCoordinatorStoppedNil")
        let settings = SettingsStore(defaults: defaults)
        let client = PearClient(tokens: MemoryTokenStore(token: nil))
        let cache = ArtworkCache(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let coordinator = MusicCoordinator(client: client, settings: settings, artwork: cache)

        let song = NowPlaying(source: .nowPlaying, title: "곡", artist: "가수", isPlaying: true, elapsed: 10, duration: 120)
        coordinator.systemRunning = true
        coordinator.receive(system: song)
        XCTAssertEqual(coordinator.current?.title, "곡")

        // 꺼진 뒤 메인 큐에 남아 있던 nil 이 뒤늦게 도착해도 유예 Task 를 새로 만들지 않는다.
        coordinator.stop()
        coordinator.receive(system: nil)
        XCTAssertNil(coordinator.systemGap)
    }

    func testPearShutdownCancelsPendingPearMirrorSystemGap() async throws {
        let defaults = try makeTestDefaults("MusicCoordinatorPearShutdown")
        let settings = SettingsStore(defaults: defaults)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubPearProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let pearJSON = Data(#"{"title":"노래","artist":"가수","isPaused":false,"elapsedSeconds":12,"songDuration":200,"videoId":"vid1"}"#.utf8)
        StubPearProtocol.handler = { _ in (200, pearJSON) }

        let client = PearClient(tokens: MemoryTokenStore(token: "tok"), session: session)
        let cache = ArtworkCache(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let coordinator = MusicCoordinator(client: client, settings: settings, artwork: cache)
        await coordinator.pollOnce(waitForAuthorization: false)
        XCTAssertEqual(coordinator.current?.source, .pear)

        // 시스템 미러도 같은 Pear 앱으로 들어와 있다가 앱 종료로 nil 유예에 들어간 상황.
        let mirror = NowPlaying(source: .nowPlaying, title: "노래", artist: "가수", isPlaying: true, elapsed: 12,
                                duration: 200, appBundleID: PearClient.bundleID)
        coordinator.systemRunning = true
        coordinator.receive(system: mirror)
        coordinator.receive(system: nil)
        XCTAssertNotNil(coordinator.systemGap)

        // 유예 중에 Pear 폴링이 종료(.unavailable)를 확인하면 죽은 시스템 미러로 잠깐 넘어가지 않고 바로 비워진다.
        StubPearProtocol.handler = { _ in (0, Data()) }
        await coordinator.pollOnce(waitForAuthorization: false)
        XCTAssertNil(coordinator.current)
        XCTAssertNil(coordinator.systemGap)
    }

    // MARK: 파일 약속 콜백이 URL 도 오류도 없이 올 때

    func testPromiseWithNilURLAndNilErrorCountsAsFailedWithoutCrash() async {
        let dir = FileManager.default.temporaryDirectory.appending(path: "achird-promise-nil-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        NilBothReceiver.install()
        let store = ShelfStore(directory: dir, keepCopies: { false })
        let outcome = await withCheckedContinuation { done in
            ShelfDrop.receivePromises([NilBothReceiver()], into: store) { done.resume(returning: $0) }
        }
        XCTAssertEqual(outcome, ShelfDrop.PromiseOutcome(added: 0, failed: 1, cancelled: 0))
    }

    // MARK: GeminiHookInstaller 통합 동작 보존

    func testGeminiHookInstallerEditingPreservesOtherKeys() throws {
        let original = Data(#"{"other":{"enabled":true}}"#.utf8)
        let installed = try GeminiHookInstaller.plannedInstall(original).get()
        XCTAssertTrue(installed.hasSuffix("\n"))
        let status = GeminiHookInstaller.analyze(Data(installed.utf8))
        XCTAssertTrue(status.isInstalled)
        XCTAssertEqual(status.otherHookNames, ["other"])

        let uninstalled = try GeminiHookInstaller.plannedUninstall(Data(installed.utf8)).get()
        let after = GeminiHookInstaller.analyze(Data(uninstalled.utf8))
        XCTAssertFalse(after.isInstalled)
        XCTAssertEqual(after.otherHookNames, ["other"])
    }
}
