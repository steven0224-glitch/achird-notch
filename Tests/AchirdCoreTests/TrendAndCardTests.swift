import XCTest
@testable import AchirdCore

/// 카드 그래프(배터리 12시간·사용률 1분)와 승인·질문 카드 높이.
final class BatteryTrendTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func hours(_ h: Double) -> Date { t0 + h * 3600 }

    func testRecordsOnlyChanges() {
        var trend = BatteryTrend()
        XCTAssertTrue(trend.record(percent: 80, charging: false, now: hours(0)))
        XCTAssertFalse(trend.record(percent: 80, charging: false, now: hours(1)))
        XCTAssertTrue(trend.record(percent: 80, charging: true, now: hours(1)), "충전 여부만 바뀌어도 남긴다")
        XCTAssertEqual(trend.samples.count, 2)
    }

    func testKeepsOneSampleBeyondWindowAndCutsLineAtLeftEdge() {
        var trend = BatteryTrend()
        for (h, p) in [(0.0, 100), (2, 90), (4, 80), (18, 40)] { _ = trend.record(percent: p, charging: false, now: hours(h)) }
        XCTAssertEqual(trend.samples.map(\.percent), [80, 40], "창(12시간)보다 오래된 기록은 하나만")
        XCTAssertEqual(trend.span(now: hours(18)), BatteryTrend.window)
        let points = trend.points(percent: 40, charging: false, now: hours(18))
        XCTAssertEqual(points.first!.x, 0, accuracy: 1e-9)
        XCTAssertEqual(points.first!.y, 0.8 - 0.4 * 2 / 14, accuracy: 1e-9, "6시(왼쪽 끝)를 지나는 값")
        XCTAssertEqual(points.last!.x, 1, accuracy: 1e-9)
    }

    func testClockGoingBackDropsFutureSamples() {
        var trend = BatteryTrend()
        _ = trend.record(percent: 90, charging: false, now: hours(5))
        XCTAssertTrue(trend.record(percent: 85, charging: false, now: hours(1)))
        XCTAssertEqual(trend.samples.map(\.percent), [85])
    }

    func testChargingPieceStartsAtItsSampleAndShortHistoryIsNotStretched() {
        var trend = BatteryTrend()
        _ = trend.record(percent: 50, charging: true, now: hours(0))
        XCTAssertEqual(trend.span(now: hours(0) + 60), BatteryTrend.shortestSpan)
        let points = trend.points(percent: 52, charging: true, now: hours(0) + 60)
        XCTAssertEqual(points.map(\.charging), [true, true])
        XCTAssertEqual(points.first!.x, 0.9, accuracy: 1e-9, "1분 기록은 10분 폭의 끝에만 그린다")
    }

    /// 앱을 껐다 켜도 이어진다.
    @MainActor func testMonitorRestoresSavedTrend() throws {
        struct Source: BatterySource {
            let percent: Int
            func read() -> BatteryInfo? { BatteryInfo(percent: percent, isCharging: false, isPluggedIn: false, adapterWatts: nil, minutesRemaining: nil, cycleCount: nil, maxCapacityPercent: nil, temperatureCelsius: nil) }
            func fallbackTemperature() -> Double? { nil }
        }
        let suite = "TrendAndCardTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let early = hours(0), late = hours(1)
        BatteryMonitor(source: Source(percent: 80), now: { early }, defaults: defaults).refresh()
        let next = BatteryMonitor(source: Source(percent: 75), now: { late }, defaults: defaults)
        next.refresh()
        XCTAssertEqual(next.trend.samples.map(\.percent), [80, 75])
    }
}

private final class UsageSource: SensorSource, @unchecked Sendable {
    private let lock = NSLock()
    private var n: UInt64 = 0
    private var temps = 0
    private var gpuRead = Date.distantPast
    var temperatureCalls: Int { lock.withLock { temps } }
    var usageCalls: UInt64 { lock.withLock { n } }

    func cpuTicks() -> [CPUTicks] {
        lock.withLock { n += 1; return [CPUTicks(user: 30 * n, system: 0, idle: 70 * n, nice: 0)] }
    }
    func temperatures() -> [TemperatureReading] { lock.withLock { temps += 1; return [] } }
    /// 진짜 값처럼 잇따라 읽으면 0.
    func gpuUtilization() -> Int? { lock.withLock { defer { gpuRead = .now }; return Date.now.timeIntervalSince(gpuRead) < 0.05 ? 0 : 40 } }
    func memory() -> (used: UInt64, total: UInt64, pressure: Int) { (6, 8, 1) }
    func networkBytes() -> (inBytes: UInt64, outBytes: UInt64)? { nil }
    func diskBytes() -> (read: UInt64, write: UInt64)? { nil }
}

final class UsageTrendTests: XCTestCase {
    func testLineEndsAtOneAndKeepsOneOldSample() {
        var trend = UsageTrend()
        for i in 0...20 { trend.add(.init(at: Double(i) * 5, cpu: i == 0 ? nil : 0.3, gpu: 1.4, memory: 0.5)) }
        let line = trend.line(\.cpu)
        XCTAssertEqual(line.last!.x, 1, accuracy: 1e-9)
        XCTAssertEqual(line.first!.x, 0, accuracy: 1e-9)
        XCTAssertEqual(trend.samples.count, 13)
        XCTAssertEqual(trend.line(\.gpu).last!.y, 1, "넘친 값은 눈금 안으로")
        XCTAssertTrue(UsageTrend().line(\.cpu).isEmpty)
    }

    func testUsageReadingSkipsTemperatureAndLongGaps() async {
        let source = UsageSource(), clock = Clock()
        let sampler = SystemSampler(source: source, uptime: { clock.now })
        let first = await sampler.usage()
        XCTAssertNil(first.cpu)
        clock.now += 5
        try? await Task.sleep(for: .seconds(0.06))
        let second = await sampler.usage()
        XCTAssertEqual(second.cpu!, 0.3, accuracy: 0.001)
        XCTAssertEqual(second.gpu, 0.4)
        XCTAssertEqual(second.memory, 0.75)
        clock.now += 300 // 잠자기 뒤
        let third = await sampler.usage()
        XCTAssertNil(third.cpu)
        XCTAssertEqual(source.temperatureCalls, 0, "느린 온도 센서는 건드리지 않는다")
    }

    @MainActor func testCollectsWhileFoldedAndStopsWithScreen() async throws {
        let source = UsageSource()
        let monitor = SystemMonitor(source: source, interval: { 0.25 }, trendInterval: 0.25)
        monitor.configureTrend(enabled: true)
        try await Task.sleep(for: .seconds(0.9))
        XCTAssertGreaterThanOrEqual(source.usageCalls, 2)
        XCTAssertEqual(source.temperatureCalls, 0)
        XCTAssertTrue(monitor.trend.samples.isEmpty, "접힌 동안에는 화면 값을 바꾸지 않는다")

        monitor.setActive(true)
        try await Task.sleep(for: .seconds(0.4))
        XCTAssertGreaterThanOrEqual(monitor.trend.samples.count, 2, "펼치면 접힌 동안 모은 값부터 보인다")
        let foldedCount = monitor.trend.samples.count
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertGreaterThan(monitor.trend.samples.count, foldedCount)
        XCTAssertEqual(monitor.trend.samples.suffix(2).map(\.gpu), [0.4, 0.4], "숫자를 읽은 직후 또 읽어 0 이 되지 않는다")
        monitor.setActive(false)

        monitor.setScreenActive(false)
        try await Task.sleep(for: .seconds(0.1))
        let stopped = source.usageCalls
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertEqual(source.usageCalls, stopped)
        monitor.configureTrend(enabled: false)
    }

    @MainActor func testOpeningShowsLastFoldedCPUInsteadOfDash() async throws {
        func firstCPU(trend: Bool) async throws -> Double? {
            let monitor = SystemMonitor(source: UsageSource(), interval: { 5 }, trendInterval: 0.25)
            monitor.configureTrend(enabled: trend)
            try await Task.sleep(for: .seconds(0.6))
            monitor.setActive(true)
            try await Task.sleep(for: .seconds(0.2)) // 두 번째 읽기(0.5초 뒤) 전
            defer { monitor.setActive(false); monitor.configureTrend(enabled: false) }
            return try XCTUnwrap(monitor.snapshot).cpuUsage
        }
        let folded = try await firstCPU(trend: true), fresh = try await firstCPU(trend: false)
        XCTAssertNotNil(folded, "접힌 동안 모은 값이 있으면 펼치자마자 보인다")
        XCTAssertNil(fresh, "모은 값이 없으면 지어내지 않는다")
    }

    private final class Clock: @unchecked Sendable { var now: TimeInterval = 1_000 }
}

final class TrendScrubTests: XCTestCase {
    func testValueBetweenPoints() throws {
        let line = [(x: 0.2, y: 0.0), (x: 0.6, y: 1.0), (x: 1.0, y: 0.5)]
        XCTAssertEqual(try XCTUnwrap(trendValue(at: 0.4, in: line)), 0.5, accuracy: 0.001)
        XCTAssertEqual(trendValue(at: 1, in: line), 0.5)
        XCTAssertNil(trendValue(at: 0.1, in: line), "기록이 시작되기 전")
        XCTAssertNil(trendValue(at: 0.5, in: []))
    }

    func testBatteryChangeOverAnHour() {
        var trend = BatteryTrend()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(trend.record(percent: 90, charging: false, now: start))
        XCTAssertTrue(trend.record(percent: 80, charging: false, now: start + 7200))
        XCTAssertEqual(trend.change(over: 3600, percent: 80, now: start + 7200), -5)
        XCTAssertNil(trend.change(over: 3600, percent: 88, now: start + 600), "기록이 한 시간이 안 된다")
    }
}

final class CardHeightTests: XCTestCase {
    private typealias H = WidgetHeights

    func testCardsNeverExceedPageLimit() {
        for lines in 1...4 {
            for footer in [H.cardLinksHeight, H.claudeButtonsHeight] {
                let header = H.cardHeader(titleLines: lines)
                XCTAssertLessThanOrEqual(H.card(header: header, body: 9_000, footer: footer), H.claudeReadingHeight)
                // 넘치는 명령 칸과 변경 전·후 칸(이름 15 포함)은 잘리지 않고 다 들어간다.
                let limit = H.cardBodyLimit(header: header, footer: footer)
                XCTAssertGreaterThanOrEqual(limit, H.cardCode(lines: 90))
                XCTAssertGreaterThanOrEqual(limit, 15 + H.cardCode(lines: 90))
            }
        }
        XCTAssertGreaterThanOrEqual(H.cardBodyLimit(header: H.cardHeader(titleLines: 1), footer: H.cardLinksHeight), H.cardOptions(4, tall: true),
                                    "한 줄 질문이면 설명 있는 선택지 넷이 모두 보인다")
    }

    func testCodeBoxGrowsToFourLinesThenAddsMoreRow() {
        XCTAssertEqual(H.cardCode(lines: 0), H.cardCode(lines: 1))
        XCTAssertEqual(H.cardCode(lines: 4) - H.cardCode(lines: 3), 13)
        XCTAssertEqual(H.cardCode(lines: 5), H.cardCode(lines: 4) + H.cardMoreHeight)
        XCTAssertEqual(H.cardCode(lines: 500), H.cardCode(lines: 5))
    }

    func testSystemChartHeight() {
        XCTAssertEqual(H.system(visibleRows: 3), H.system(visibleRows: 3, graphs: false))
        XCTAssertEqual(H.system(visibleRows: 3, graphs: true) - H.system(visibleRows: 3), H.systemGraphHeight + H.systemGraphSpacing)
        XCTAssertEqual(H.system(visibleRows: 0, graphs: true), 20 + H.systemGraphHeight, "줄을 모두 숨기면 간격도 없다")
    }
}
