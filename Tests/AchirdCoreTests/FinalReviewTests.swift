import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import AchirdCore

private struct NoToken: TokenStore {
    func read() -> String? { nil }
    func write(_ s: String?) throws {}
}

/// 옛 방식 약속: 항목 하나가 파일 여러 개를 약속하고, 이름은 수신을 시작한 뒤에야 나온다(`NSFilePromiseReceiver.h`).
private final class LegacyReceiver: FilePromiseReceiving, @unchecked Sendable {
    let fileTypes = [UTType.plainText.identifier]
    private(set) var fileNames: [String] = []
    private(set) var destination: URL?
    private let promised: [String]
    init(_ promised: [String]) { self.promised = promised }

    func receivePromisedFiles(atDestination destinationDir: URL, options: [AnyHashable: Any], operationQueue: OperationQueue,
                              reader: @escaping (URL, (any Error)?) -> Void) {
        destination = destinationDir
        fileNames = promised
        nonisolated(unsafe) let reader = reader
        for name in promised {
            operationQueue.addOperation {
                let url = destinationDir.appendingPathComponent(name)
                do { try Data(name.utf8).write(to: url); reader(url, nil) } catch { reader(url, error) }
            }
        }
    }
}

@MainActor
private final class SlowLocator: LocationProviding {
    var onAuthorizationGranted: (@MainActor () -> Void)?
    var waiting: CheckedContinuation<Coordinate?, Never>?
    func currentCoordinate() async -> Coordinate? { await withCheckedContinuation { waiting = $0 } }
}

/// 2026-12-26 마지막 검토에서 나온 결함.
@MainActor
final class FinalReviewTests: XCTestCase {
    private func temporaryFolder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "final-review-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testEveryFileOfALegacyPromiseLandsOnTheShelf() async {
        let root = temporaryFolder()
        let store = ShelfStore(directory: root, keepCopies: { false })
        let receivers = [LegacyReceiver(["가.txt", "나.txt", "다.txt"]), LegacyReceiver(["라.txt"])]
        let outcome = await withCheckedContinuation { done in
            ShelfDrop.receivePromises(receivers, into: store) { done.resume(returning: $0) }
        }
        XCTAssertEqual(outcome, ShelfDrop.PromiseOutcome(added: 4, failed: 0, cancelled: 0))
        XCTAssertEqual(Set(store.items.compactMap(\.copyURL?.lastPathComponent)), ["가.txt", "나.txt", "다.txt", "라.txt"])
        XCTAssertEqual(receivers[0].destination, receivers[1].destination, "한 드래그의 약속은 모두 같은 폴더로 받아야 한다")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: ".promises").path)) ?? []
        XCTAssertTrue(left.isEmpty)
    }

    func testWeatherLoopComesBackSoonWhenAnotherRefreshIsStillRunning() async throws {
        let settings = SettingsStore(defaults: try makeTestDefaults("weather-overlap"))
        settings.settings.weatherLocationMode = .current
        let locator = SlowLocator()
        let service = WeatherService(settings: settings, locator: locator, fetch: { _ in throw URLError(.notConnectedToInternet) })
        let running = Task { await service.refresh() }
        while locator.waiting == nil { await Task.yield() }

        // 화면을 잠갔다 풀면 새 루프가 돈다. 옛 갱신은 결과를 버리므로 한 주기(30분)를 기다리면 안 된다.
        let wait = await service.tick()
        XCTAssertLessThanOrEqual(wait, 10)
        locator.waiting?.resume(returning: nil)
        await running.value
    }

    func testPearPollingDoesNotCutTheGapBetweenSongsOfItsSystemMirror() async throws {
        let settings = SettingsStore(defaults: try makeTestDefaults("music-mirror-gap"))
        settings.settings.musicSourceOrder = [.nowPlaying] // Pear 는 시스템 Now Playing 으로만 듣는다.
        let coordinator = MusicCoordinator(client: PearClient(tokens: NoToken()), settings: settings, artwork: ArtworkCache(directory: temporaryFolder()))
        coordinator.systemRunning = true
        coordinator.receive(system: NowPlaying(source: .nowPlaying, title: "노래", artist: "가수", isPlaying: true, elapsed: 12,
                                               duration: 200, appBundleID: PearClient.bundleID))
        coordinator.receive(system: nil)
        await coordinator.pollFromLoop()
        XCTAssertEqual(coordinator.current?.title, "노래")
        XCTAssertNotNil(coordinator.systemGap)
        coordinator.stop()
    }
}
