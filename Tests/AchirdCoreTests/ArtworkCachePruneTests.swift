import XCTest
@testable import AchirdCore

final class ArtworkCachePruneTests: XCTestCase {
    /// 앱을 몇 달 켜 두어도 앨범아트가 끝없이 쌓이지 않는다.
    func testOldestArtworkIsRemovedPastLimit() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "achird-artwork-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<ArtworkCache.maxFiles {
            let file = dir.appending(path: "old-\(i)")
            try Data([0]).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i))], ofItemAtPath: file.path)
        }
        let cache = ArtworkCache(directory: dir) { _ in Data([1]) }
        let url = try XCTUnwrap(URL(string: "https://i.ytimg.com/vi/new/hq.jpg"))
        _ = await cache.image(for: url)

        let left = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(left.count, ArtworkCache.maxFiles / 2)
        XCTAssertTrue(left.contains(ArtworkCache.fileName(for: url)))
        XCTAssertTrue(left.contains("old-\(ArtworkCache.maxFiles - 1)"))
        XCTAssertFalse(left.contains("old-0"))
    }
}
