import XCTest
@testable import AchirdCore

final class ClipboardLookTests: XCTestCase {
    func testLinks() {
        XCTAssertEqual(ClipboardLook("https://www.example.com/a?b=1"), .link("example.com/a?b=1"))
        XCTAssertEqual(ClipboardLook(" http://example.com\n"), .link("example.com"))
        for text in ["https://", "example.com", "file:///tmp/a", "https://example.com 보세요", "mailto:a@b.c", ""] {
            XCTAssertEqual(ClipboardLook(text), .plain, text)
        }
    }

    func testColors() {
        XCTAssertEqual(ClipboardLook("#f00"), .color(red: 1, green: 0, blue: 0))
        XCTAssertEqual(ClipboardLook("#0033FF"), .color(red: 0, green: 0.2, blue: 1))
        XCTAssertEqual(ClipboardLook("#0033FF80"), .color(red: 0, green: 0.2, blue: 1))
        for text in ["#12", "#12345", "#GGG", "#해시태그", "##fff", "#１２３"] {
            XCTAssertEqual(ClipboardLook(text), .plain, text)
        }
    }

    func testPNGSizeReadsHeaderOnly() throws {
        let head: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 4, 0, 0, 0, 3, 0]
        let size = try XCTUnwrap(ClipboardLook.pngSize(Data(head)))
        XCTAssertEqual([size.width, size.height], [1024, 768])
        XCTAssertNil(ClipboardLook.pngSize(Data(head.dropLast())))
        XCTAssertNil(ClipboardLook.pngSize(Data(repeating: 1, count: 40)))
    }

    func testDiskText() {
        XCTAssertEqual([62_930_000_000, 494_380_000_000, 1_000_000_000_000, 1_240_000_000_000, 512_300_000, -1].map(CompactText.disk),
                       ["62.9 GB", "494 GB", "1 TB", "1.2 TB", "512 MB", "0 MB"])
    }
}
