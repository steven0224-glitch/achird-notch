import XCTest
@testable import AchirdCore

final class SensorMathTests: XCTestCase {
    func testDieSummaryFiltersInvalid() throws {
        let readings = [
            TemperatureReading(name: "PMU tdie1", celsius: 44.0),
            TemperatureReading(name: "PMU tdie2", celsius: 46.0),
            TemperatureReading(name: "PMU tdie3", celsius: -9201.1),
            TemperatureReading(name: "gas gauge battery", celsius: 31),
        ]
        let s = try XCTUnwrap(summarizeDieTemperatures(readings))
        XCTAssertEqual(s.average, 45, accuracy: 0.001)
        XCTAssertEqual(s.maximum, 46, accuracy: 0.001)
    }

    func testDieSummaryNilWhenNone() {
        XCTAssertNil(summarizeDieTemperatures([]))
        XCTAssertNil(summarizeDieTemperatures([TemperatureReading(name: "gas gauge battery", celsius: 31),
                                               TemperatureReading(name: "PMU tdie1", celsius: 130)]))
    }

    func testCPUUsage() throws {
        let prev = [CPUTicks(user: 100, system: 50, idle: 850, nice: 0)]
        let cur = [CPUTicks(user: 200, system: 100, idle: 900, nice: 0)]
        XCTAssertEqual(try XCTUnwrap(cpuUsage(previous: prev, current: cur)), 0.75, accuracy: 0.0001)
    }

    func testCPUUsageCoreMismatchNil() {
        let one = [CPUTicks(user: 1, system: 1, idle: 1, nice: 0)]
        XCTAssertNil(cpuUsage(previous: one, current: one + one))
        XCTAssertNil(cpuUsage(previous: [], current: []))
    }

    func testRateNormal() throws {
        XCTAssertEqual(try XCTUnwrap(byteRate(previous: 1000, current: 3000, interval: 2)), 1000, accuracy: 0.001)
    }

    func testRateCounterResetNil() {
        XCTAssertNil(byteRate(previous: 3000, current: 1000, interval: 2))
    }

    func testRateDropsLongGap() {
        XCTAssertNil(byteRate(previous: 0, current: 100, interval: 31))
        XCTAssertNil(byteRate(previous: 0, current: 100, interval: 0))
    }
}
