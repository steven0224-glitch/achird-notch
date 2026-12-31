@testable import AchirdCore
import XCTest

/// 실제 사용자 폴더 대신 임시 폴더로 만든 가짜 디스크만 훑는다.
final class StorageBreakdownTests: XCTestCase {
    private var root: URL!
    private var home: URL { root.appending(path: "Users/me") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "StorageBreakdownTests-\(UUID().uuidString)")
        for path in ["Applications/A.app/a", "opt/homebrew/b/c", "Users/me/.claude/c", "Users/me/.Trash/t", "Users/me/Documents/d",
                     "Users/me/Pictures/p", "Users/me/Library/Developer/s", "Users/me/Library/CloudStorage/x/o",
                     "Users/me/Library/Containers/app/k", "Users/me/Library/Metadata/i",
                     "System/Volumes/Data/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime/r",
                     "System/Volumes/Data/System/Library/AssetsV2/com_apple_MobileAsset_UAF_Siri/v"] {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: 1_000_000).write(to: url)
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func megabytes(fullAccess: Bool) throws -> [StorageKind: Int] {
        let b = try XCTUnwrap(StorageBreakdown.measure(home: home, root: root.path, systemVolumes: [], fullAccess: fullAccess, isCancelled: { false }))
        return b.measured.mapValues { Int((Double($0) / 1e6).rounded()) }
    }

    func testFilesLandInTheirKind() throws {
        XCTAssertEqual(try megabytes(fullAccess: true), [.apps: 1, .developer: 4, .documents: 2, .photos: 1, .appData: 1, .macOS: 1])
    }

    func testWithoutAccessProtectedFoldersAreNotTouched() throws {
        XCTAssertEqual(try megabytes(fullAccess: false), [.apps: 1, .developer: 4, .macOS: 1])
        let paths = StorageBreakdown.targets(home: home.path, root: root.path, fullAccess: false).map(\.1)
        XCTAssertFalse(paths.contains { $0.contains("/Documents") || $0.contains("/Pictures") || $0.contains("/Containers") || $0.contains("/CloudStorage") })
    }

    func testFoldersNameTheAppInsideSharedFoldersAndSkipSmallOnes() throws {
        try Data(repeating: 1, count: 3_000_000).write(to: root.appending(path: "Users/me/Library/Containers/app/big"))
        func paths(_ smallest: Int64) throws -> [StorageKind: [String]] {
            let b = try XCTUnwrap(StorageBreakdown.measure(home: home, root: root.path, systemVolumes: [], fullAccess: true, smallestFolder: smallest, isCancelled: { false }))
            return Dictionary(grouping: b.folders, by: \.kind).mapValues { $0.map { URL(filePath: $0.path).lastPathComponent } }
        }
        XCTAssertEqual(try paths(500_000)[.appData], ["app"], "Containers 가 아니라 그 안의 앱 폴더를 보인다")
        XCTAssertEqual(try paths(500_000)[.apps], ["A.app"])
        XCTAssertNil(try paths(500_000)[.macOS], "macOS 자산은 사용자가 고를 폴더가 아니다")
        XCTAssertEqual(try paths(2_000_000), [.appData: ["app"]])
    }

    func testFoldersKeepOnlyTheLargestPerKind() throws {
        for i in 0..<20 { try Data(repeating: 1, count: 100_000 * (i + 1)).write(to: root.appending(path: "Applications/N\(i)")) }
        let b = try XCTUnwrap(StorageBreakdown.measure(home: home, root: root.path, systemVolumes: [], fullAccess: true, smallestFolder: 0, isCancelled: { false }))
        let apps = b.folders.filter { $0.kind == .apps }
        XCTAssertEqual(apps.count, StorageBreakdown.foldersPerKind)
        XCTAssertEqual(apps.first.map { URL(filePath: $0.path).lastPathComponent }, "N19")
        XCTAssertEqual(try JSONDecoder().decode(StorageBreakdown.self, from: JSONEncoder().encode(b)).folders, b.folders)
    }

    func testCancelReturnsNil() {
        XCTAssertNil(StorageBreakdown.measure(home: home, root: root.path, systemVolumes: [], fullAccess: true, isCancelled: { true }))
    }

    func testSystemTakesTheRestAndPartsNeverExceedUsed() {
        let b = StorageBreakdown(measured: [.apps: 40, .documents: 60], date: .now, fullAccess: true)
        XCTAssertEqual(b.parts(used: 150).map(\.bytes), [40, 60, 50])
        XCTAssertEqual(b.parts(used: 150).map(\.kind), [.apps, .documents, .system])
        XCTAssertEqual(b.parts(used: 50).map(\.bytes), [20, 30], "훑은 뒤 지웠으면 비율대로 줄인다")
        XCTAssertEqual(b.parts(used: 0), [])
    }

    func testCardHeightWithKindsStaysInsidePanel() {
        XCTAssertEqual(WidgetHeights.storage(hasCapacity: true, hasKinds: true), 130)
        XCTAssertLessThanOrEqual(WidgetHeights.storage(hasCapacity: true, hasKinds: true), WidgetHeights.tallest)
        XCTAssertEqual(WidgetHeights.storage(hasCapacity: false, hasKinds: true), 82)
    }

    func testStaleOnlyWhenUsageMovedOrAWeekPassed() {
        let b = StorageBreakdown(measured: [:], date: Date(timeIntervalSince1970: 100_000), used: 300_000_000_000, fullAccess: false)
        func stale(after seconds: Double, used: Int64 = 300_000_000_000, fullAccess: Bool = false) -> Bool {
            b.isStale(now: Date(timeIntervalSince1970: 100_000 + seconds), used: used, fullAccess: fullAccess)
        }
        XCTAssertFalse(stale(after: 10, used: 200_000_000_000), "하루 안에는 많이 바뀌어도 다시 훑지 않는다")
        XCTAssertFalse(stale(after: 86_400, used: 304_000_000_000))
        XCTAssertTrue(stale(after: 86_400, used: 305_000_000_000))
        XCTAssertTrue(stale(after: 86_400, used: 290_000_000_000))
        XCTAssertTrue(stale(after: 7 * 86_400))
        XCTAssertTrue(stale(after: 10, fullAccess: true), "권한이 바뀌면 바로")
        XCTAssertTrue(stale(after: -10), "시계를 되돌린 경우")
        XCTAssertEqual(b.title(.system), "그 밖")
    }

    func testFolderNamesDropTeamAndOfferBundleIDs() {
        XCTAssertEqual(StorageFolderName("UBF8T346G9.OneDriveSyncClientSuite").plain, "OneDriveSyncClientSuite")
        XCTAssertEqual(StorageFolderName("com.anthropic.claudefordesktop.ShipIt").bundleIDs, ["com.anthropic.claudefordesktop.ShipIt", "com.anthropic.claudefordesktop"])
        XCTAssertEqual(StorageFolderName("4FG648TM2A.group.com.aone.keka").bundleIDs, ["com.aone.keka"])
        for name in ["zoom.us", ".claude", "Citro Labs", ""] {
            XCTAssertEqual(StorageFolderName(name).plain, name)
            XCTAssertEqual(StorageFolderName(name).bundleIDs, [])
        }
    }
}
