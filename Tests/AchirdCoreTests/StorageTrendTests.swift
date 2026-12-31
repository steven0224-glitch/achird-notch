@testable import AchirdCore
import XCTest

final class StorageTrendTests: XCTestCase {
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }
    private func day(_ n: Int, hour: Int = 9) -> Date { Date(timeIntervalSince1970: Double(n * 86_400 + hour * 3_600)) }

    func testChangeComparesWithOldestSampleInsideSevenDays() {
        var t = StorageTrend()
        XCTAssertTrue(t.record(used: 100, now: day(0), calendar: calendar))
        XCTAssertNil(t.change(used: 150, now: day(0, hour: 20), calendar: calendar), "첫날에는 견줄 기록이 없다")
        XCTAssertFalse(t.record(used: 130, now: day(0, hour: 20), calendar: calendar), "하루 첫 값만 남긴다")
        XCTAssertTrue(t.record(used: 200, now: day(3), calendar: calendar))
        XCTAssertEqual(t.change(used: 260, now: day(7), calendar: calendar), .init(days: 7, bytes: 160))
        XCTAssertEqual(t.change(used: 170, now: day(8), calendar: calendar), .init(days: 5, bytes: -30))
        XCTAssertNil(t.change(used: 1, now: day(30), calendar: calendar))
    }

    func testRecordDropsOldAndFutureSamples() {
        var t = StorageTrend()
        for d in 0...20 { _ = t.record(used: Int64(d), now: day(d), calendar: calendar) }
        XCTAssertEqual(t.samples.map(\.used), [13, 14, 15, 16, 17, 18, 19, 20])
        _ = t.record(used: 7, now: day(12), calendar: calendar)
        XCTAssertEqual(t.samples.map(\.used), [7], "시계를 되돌리면 앞날의 기록은 버린다")
    }

    func testLevelUsesFreeBytesNotRatio() {
        func level(_ free: Int64, of total: Int64) -> VolumeCapacity.Level { VolumeCapacity(total: total, availableImportant: free).level }
        XCTAssertEqual(level(82_000_000_000, of: 494_000_000_000), .plenty)
        XCTAssertEqual(level(24_000_000_000, of: 2_000_000_000_000), .low)
        XCTAssertEqual(level(9_000_000_000, of: 494_000_000_000), .critical)
    }
}
