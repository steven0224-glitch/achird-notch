import XCTest
@testable import AchirdCore

final class CompactTextTests: XCTestCase {
    func testCount() {
        let expected = [0: "0", 999: "999", 1_000: "1k", 410_999: "410k", 1_000_000: "1M", 1_250_000: "1.3M", 99_960_000: "100M",
                        112_345_000: "112M", 999_499_999: "999M", 999_500_000: "1B", 1_284_000_000: "1.3B", 21_284_000_000: "21.3B"]
        for (n, text) in expected { XCTAssertEqual(CompactText.count(n), text) }
    }

    func testRate() {
        let mb = 1_048_576.0
        let expected: [(Double, String)] = [(512, "512 B/s"), (2_048, "2 KB/s"), (mb * 48.2, "48.2 MB/s"), (mb * 485.4, "485 MB/s"),
                                            (mb * 999.6, "1.0 GB/s"), (mb * 7_270, "7.1 GB/s")]
        for (bytes, text) in expected { XCTAssertEqual(CompactText.rate(bytes), text) }
    }

    func testMemoryDropsDecimalsWhenWide() {
        XCTAssertEqual(CompactText.memory(used: 19 << 30, total: 24 << 30), "19.0 / 24 GB")
        XCTAssertEqual(CompactText.memory(used: 511 << 30, total: 512 << 30), "511 / 512 GB")
    }

    func testSingleLine() {
        XCTAssertEqual(CompactText.singleLine(" 첫 줄\n\n둘째\t줄 "), "첫 줄 둘째 줄")
        XCTAssertEqual(CompactText.singleLine("  \n"), "")
    }
}
