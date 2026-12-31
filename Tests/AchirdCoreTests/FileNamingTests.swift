import XCTest
@testable import AchirdCore

final class FileNamingTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("FileNamingTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func touch(_ name: String) {
        FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
    }

    func testCollisionAddsSuffix() {
        XCTAssertEqual(FileNaming.uniqueURL(in: dir, base: "a", ext: "txt").lastPathComponent, "a.txt")
        touch("a.txt")
        XCTAssertEqual(FileNaming.uniqueURL(in: dir, base: "a", ext: "txt").lastPathComponent, "a-2.txt")
        touch("a-2.txt")
        XCTAssertEqual(FileNaming.uniqueURL(in: dir, base: "a", ext: "txt").lastPathComponent, "a-3.txt")
        // 확장자가 없으면 점을 붙이지 않는다.
        touch("noext")
        XCTAssertEqual(FileNaming.uniqueURL(in: dir, base: "noext", ext: "").lastPathComponent, "noext-2")
    }

    func testKoreanNFDNormalized() {
        let nfd = "한글 파일".decomposedStringWithCanonicalMapping
        let nfc = "한글 파일.jpg".precomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(nfd.unicodeScalars), Array("한글 파일".precomposedStringWithCanonicalMapping.unicodeScalars))
        let url = FileNaming.uniqueURL(in: dir, base: nfd, ext: "jpg")
        // Swift 의 == 는 정규화 차이를 무시하므로 스칼라로 비교한다.
        XCTAssertEqual(Array(url.lastPathComponent.unicodeScalars), Array(nfc.unicodeScalars))
        XCTAssertNoThrow(try Data().write(to: url))
        let listed = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(listed?.map { Array($0.unicodeScalars) }, [Array(nfc.unicodeScalars)])
    }

    func testSuffixApplied() {
        let first = FileNaming.uniqueURL(in: dir, base: "사진", ext: "jpg", suffix: "-optimized")
        XCTAssertEqual(first.lastPathComponent, "사진-optimized.jpg")
        touch(first.lastPathComponent)
        XCTAssertEqual(FileNaming.uniqueURL(in: dir, base: "사진", ext: "jpg", suffix: "-optimized").lastPathComponent,
                       "사진-optimized-2.jpg")
    }
}
