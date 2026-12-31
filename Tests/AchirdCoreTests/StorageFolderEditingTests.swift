import XCTest
@testable import AchirdCore

final class StorageFolderEditingTests: XCTestCase {
    private let home = URL(filePath: "/tmp/achird-fake-home", directoryHint: .isDirectory)

    func testAbbreviateUsesTildeInsideHome() {
        XCTAssertEqual(StorageFolders.abbreviate(home.appending(path: "Downloads"), home: home), "~/Downloads")
        XCTAssertEqual(StorageFolders.abbreviate(home, home: home), "~")
        XCTAssertEqual(StorageFolders.abbreviate(URL(filePath: "/Volumes/Data/Inbox"), home: home), "/Volumes/Data/Inbox")
    }

    func testAbbreviateDoesNotConfuseSiblingWithSamePrefix() {
        XCTAssertEqual(StorageFolders.abbreviate(URL(filePath: "/tmp/achird-fake-home2/x"), home: home), "/tmp/achird-fake-home2/x")
    }

    func testAddingAppendsNewFolder() {
        let added = StorageFolders.adding(home.appending(path: "Movies"), to: ["~/Downloads"], home: home)
        XCTAssertEqual(added, ["~/Downloads", "~/Movies"])
    }

    func testAddingRejectsFolderAlreadyListedInAnySpelling() {
        let existing = ["~/Downloads", "/Volumes/Data/Inbox/"]
        XCTAssertNil(StorageFolders.adding(home.appending(path: "Downloads"), to: existing, home: home))
        XCTAssertNil(StorageFolders.adding(URL(filePath: "/tmp/achird-fake-home/Downloads/../Downloads"), to: existing, home: home))
        XCTAssertNil(StorageFolders.adding(URL(filePath: "/Volumes/Data/Inbox"), to: existing, home: home))
    }

    func testAddedValueRoundTripsThroughResolve() throws {
        let url = home.appending(path: "Library/Caches")
        let stored = try XCTUnwrap(StorageFolders.adding(url, to: [], home: home))
        XCTAssertEqual(StorageFolders.resolve(stored, home: home).map(\.path), [url.standardizedFileURL.path])
    }

    func testAddingNeverTouchesTheFileSystem() {
        // 존재하지 않는 경로여도 문자열만 다룬다(스캔·삭제는 하지 않는다).
        XCTAssertEqual(StorageFolders.adding(URL(filePath: "/nonexistent/achird"), to: [], home: home), ["/nonexistent/achird"])
    }
}
