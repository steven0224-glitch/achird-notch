import XCTest
@testable import AchirdCore

final class TemperatureRowTests: XCTestCase {
    private func row(_ name: String, _ c: Double) -> TemperatureRowStatus {
        temperatureRowStatus(TemperatureReading(name: name, celsius: c))
    }

    func testInvalidValuesAreFlaggedWhateverTheName() {
        XCTAssertEqual(row("PMU tdie1", -9201.1), .invalid)
        XCTAssertEqual(row("NAND CH0 temp", 0), .invalid)
        XCTAssertEqual(row("PMU tdie2", 130), .invalid)
        XCTAssertEqual(row("PMU tdie2", 4.9), .invalid)
    }

    func testDieSensorsInRangeAreUsed() {
        XCTAssertEqual(row("PMU tdie1", 5), .used)
        XCTAssertEqual(row("PMU tdie9", 129.9), .used)
    }

    func testOtherValidSensorsAreShownButNotAggregated() {
        XCTAssertEqual(row("gas gauge battery", 31.2), .notAggregated)
    }

    func testStatusAgreesWithTheSummary() {
        let readings = [("PMU tdie1", 50.0), ("PMU tdie2", -9201.1), ("PMU tdie3", 70.0), ("gas gauge battery", 30.0)]
            .map { TemperatureReading(name: $0.0, celsius: $0.1) }
        let used = readings.filter { temperatureRowStatus($0) == .used }.map(\.celsius)
        let summary = summarizeDieTemperatures(readings)
        XCTAssertEqual(summary?.maximum, used.max())
        XCTAssertEqual(summary?.average, used.reduce(0, +) / Double(used.count))
    }
}
