import XCTest
@testable import AchirdCore

/// 선반 썸네일 요청 판정(Task 30). 자리표시 파일에 요청해 내려받기를 일으키지 않는다.
final class ShelfThumbnailTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfThumb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    func testThumbnailSkipsDatalessPlaceholders() throws {
        // `SF_DATALESS`(0x40000000) 가 선 파일은 내용이 클라우드에만 있다. 요청하면 파일 제공자가 내려받는다.
        XCTAssertTrue(ShelfThumbnail.allows(statFlags: 0))
        XCTAssertFalse(ShelfThumbnail.allows(statFlags: 0x4000_0000))
        XCTAssertFalse(ShelfThumbnail.allows(statFlags: 0x4000_0000 | 0x8000)) // 다른 깃발과 함께여도.
        XCTAssertTrue(ShelfThumbnail.allows(statFlags: 0x8000)) // UF_HIDDEN 등 다른 깃발만이면 된다.
        // 없는 파일은 요청하지 않는다.
        XCTAssertNil(ShelfThumbnail.cacheKey(fileAt: root.appendingPathComponent("none.png")))
    }

    /// 글 파일은 아이콘으로 두고, 글로 적힌 그림(SVG)과 모르는 종류는 미리보기를 쓴다.
    func testTextFilesKeepTheirIcon() {
        for name in ["메모.txt", "표.csv", "README.md", "a.swift", "b.json"] {
            XCTAssertFalse(ShelfThumbnail.isLegible(URL(fileURLWithPath: "/tmp/\(name)")), name)
        }
        for name in ["표지.png", "발표.pdf", "로고.svg", "영상.mov", "이름만", "x.없는종류"] {
            XCTAssertTrue(ShelfThumbnail.isLegible(URL(fileURLWithPath: "/tmp/\(name)")), name)
        }
    }

    func testThumbnailCacheKeyFollowsPathAndModification() throws {
        let a = try file("a.png")
        let key = try XCTUnwrap(ShelfThumbnail.cacheKey(fileAt: a))
        XCTAssertEqual(ShelfThumbnail.cacheKey(fileAt: a), key, "같은 파일은 같은 키")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: a.path)
        XCTAssertNotEqual(ShelfThumbnail.cacheKey(fileAt: a), key, "고쳐진 파일은 새로 만든다")
        let b = try file("b.png")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: b.path)
        XCTAssertNotEqual(ShelfThumbnail.cacheKey(fileAt: a), ShelfThumbnail.cacheKey(fileAt: b), "다른 경로는 다른 키")
    }
}
