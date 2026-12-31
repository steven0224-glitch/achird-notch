import IOKit.ps
import XCTest
@testable import AchirdCore

private func info(_ percent: Int, plugged: Bool = false, charging: Bool = false) -> BatteryInfo {
    BatteryInfo(percent: percent, isCharging: charging, isPluggedIn: plugged, adapterWatts: nil,
                minutesRemaining: nil, cycleCount: nil, maxCapacityPercent: nil, temperatureCelsius: nil)
}

final class BatteryEventTests: XCTestCase {
    func testPlugIn() {
        XCTAssertEqual(batteryEvents(previous: info(50), current: info(50, plugged: true, charging: true)), [.pluggedIn])
    }

    func testUnplug() {
        XCTAssertEqual(batteryEvents(previous: info(50, plugged: true), current: info(50)), [.unplugged])
    }

    func testLow20OnceWhenCrossing() {
        XCTAssertEqual(batteryEvents(previous: info(25), current: info(20)), [.low20])
        XCTAssertEqual(batteryEvents(previous: info(21), current: info(20)), [.low20])
        XCTAssertEqual(batteryEvents(previous: info(20), current: info(19)), [])
    }

    func testNoLowWarningWhilePlugged() {
        XCTAssertEqual(batteryEvents(previous: info(25, plugged: true), current: info(20, plugged: true)), [])
        XCTAssertEqual(batteryEvents(previous: info(12, plugged: true), current: info(9, plugged: true)), [])
    }

    func testLow10() {
        XCTAssertEqual(batteryEvents(previous: info(11), current: info(10)), [.low10])
        XCTAssertEqual(batteryEvents(previous: info(10), current: info(9)), [])
    }

    func testFirstSampleNoEvents() {
        XCTAssertEqual(batteryEvents(previous: nil, current: info(5)), [])
        XCTAssertEqual(batteryEvents(previous: nil, current: info(80, plugged: true)), [])
    }

    func testFallingPastBothThresholdsReportsBothInOrder() {
        XCTAssertEqual(batteryEvents(previous: info(25), current: info(9)), [.low20, .low10])
    }

    func testUnplugAndCrossTogether() {
        XCTAssertEqual(batteryEvents(previous: info(21, plugged: true), current: info(20)), [.unplugged, .low20])
    }

    func testEventMapsToActivityKind() {
        XCTAssertEqual(BatteryEvent.pluggedIn.activityKind, .power)
        XCTAssertEqual(BatteryEvent.unplugged.activityKind, .power)
        XCTAssertEqual(BatteryEvent.low20.activityKind, .batteryLow)
        XCTAssertEqual(BatteryEvent.low10.activityKind, .batteryLow)
    }
}

final class BatteryParseTests: XCTestCase {
    private func power(current: Int = 80, max: Int = 100, charging: Bool = false, ac: Bool = true,
                       toFull: Int? = nil, toEmpty: Int? = nil) -> [String: Any] {
        var d: [String: Any] = [
            kIOPSCurrentCapacityKey: current, kIOPSMaxCapacityKey: max, kIOPSIsChargingKey: charging,
            kIOPSPowerSourceStateKey: ac ? kIOPSACPowerValue : kIOPSBatteryPowerValue,
        ]
        if let toFull { d[kIOPSTimeToFullChargeKey] = toFull }
        if let toEmpty { d[kIOPSTimeToEmptyKey] = toEmpty }
        return d
    }

    func testBasicFieldsAndAdapter() throws {
        let b = try XCTUnwrap(makeBatteryInfo(power: power(charging: true, toFull: 65),
                                              adapter: [kIOPSPowerAdapterWattsKey: 100], registry: nil))
        XCTAssertEqual(b.percent, 80)
        XCTAssertTrue(b.isCharging)
        XCTAssertTrue(b.isPluggedIn)
        XCTAssertEqual(b.adapterWatts, 100)
        XCTAssertEqual(b.minutesRemaining, 65)
        XCTAssertNil(b.cycleCount)
        XCTAssertNil(b.maxCapacityPercent)
        XCTAssertNil(b.temperatureCelsius)
    }

    func testPercentScalesByMaxCapacity() throws {
        let b = try XCTUnwrap(makeBatteryInfo(power: power(current: 2000, max: 4000), adapter: nil, registry: nil))
        XCTAssertEqual(b.percent, 50)
    }

    func testMissingCapacityIsNil() {
        XCTAssertNil(makeBatteryInfo(power: [kIOPSIsChargingKey: false], adapter: nil, registry: nil))
        XCTAssertNil(makeBatteryInfo(power: power(max: 0), adapter: nil, registry: nil))
    }

    /// 충전 중이면 완충까지, 방전 중이면 방전까지의 시간. 0 이하(계산 중 -1, 해당 없음 0)는 nil.
    func testMinutesRemainingPicksKeyByState() throws {
        let discharging = try XCTUnwrap(makeBatteryInfo(power: power(ac: false, toFull: 0, toEmpty: 190), adapter: nil, registry: nil))
        XCTAssertEqual(discharging.minutesRemaining, 190)
        let calculating = try XCTUnwrap(makeBatteryInfo(power: power(ac: false, toEmpty: -1), adapter: nil, registry: nil))
        XCTAssertNil(calculating.minutesRemaining)
        let holding = try XCTUnwrap(makeBatteryInfo(power: power(toFull: 0, toEmpty: 0), adapter: nil, registry: nil))
        XCTAssertNil(holding.minutesRemaining)
    }

    func testAdapterWattsOnlyWhenPlugged() throws {
        let b = try XCTUnwrap(makeBatteryInfo(power: power(ac: false), adapter: [kIOPSPowerAdapterWattsKey: 96], registry: nil))
        XCTAssertNil(b.adapterWatts)
    }

    /// macOS 27.2 실측: CycleCount 는 최상위, AppleRawMaxCapacity·DesignCapacity 는 `BatteryData` 안에 있다.
    func testRegistryNestedBatteryData() throws {
        let registry: [String: Any] = [
            "CycleCount": 203,
            "BatteryData": ["AppleRawMaxCapacity": 5145, "DesignCapacity": 6249],
        ]
        let b = try XCTUnwrap(makeBatteryInfo(power: power(), adapter: nil, registry: registry))
        XCTAssertEqual(b.cycleCount, 203)
        XCTAssertEqual(b.maxCapacityPercent, 82)
    }

    func testRegistryTopLevelAndTemperature() throws {
        let registry: [String: Any] = [
            "CycleCount": 10, "AppleRawMaxCapacity": 4000, "DesignCapacity": 5000, "Temperature": 3058,
        ]
        let b = try XCTUnwrap(makeBatteryInfo(power: power(), adapter: nil, registry: registry))
        XCTAssertEqual(b.maxCapacityPercent, 80)
        XCTAssertEqual(try XCTUnwrap(b.temperatureCelsius), 30.58, accuracy: 0.001)
    }

    func testWattsFromRegistry() throws {
        let registry: [String: Any] = ["Voltage": 12_000, "Amperage": -1_500, "PowerTelemetryData": ["SystemLoad": 17_505]]
        let b = try XCTUnwrap(makeBatteryInfo(power: power(), adapter: nil, registry: registry))
        XCTAssertEqual(try XCTUnwrap(b.systemWatts), 17.505, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(b.batteryWatts), -18, accuracy: 0.001)
        let idle = try XCTUnwrap(makeBatteryInfo(power: power(), adapter: nil, registry: ["PowerTelemetryData": ["SystemLoad": 0]]))
        XCTAssertNil(idle.systemWatts)
    }

    func testImplausibleTemperatureAndZeroDesignAreNil() throws {
        let registry: [String: Any] = ["Temperature": 0, "AppleRawMaxCapacity": 100, "DesignCapacity": 0]
        let b = try XCTUnwrap(makeBatteryInfo(power: power(), adapter: nil, registry: registry))
        XCTAssertNil(b.temperatureCelsius)
        XCTAssertNil(b.maxCapacityPercent)
    }

    func testBatteryTemperatureFromGasGaugeSensors() throws {
        let readings = [
            TemperatureReading(name: "gas gauge battery", celsius: 29),
            TemperatureReading(name: "gas gauge battery", celsius: 30),
            TemperatureReading(name: "PMU tdie1", celsius: 55),
            TemperatureReading(name: "gas gauge battery", celsius: -9201.1),
        ]
        XCTAssertEqual(try XCTUnwrap(batteryTemperature(from: readings)), 29.5, accuracy: 0.001)
        XCTAssertNil(batteryTemperature(from: [TemperatureReading(name: "PMU tdie1", celsius: 55)]))
    }

    func testFormatMinutes() {
        XCTAssertEqual(formatBatteryMinutes(45), "45분")
        XCTAssertEqual(formatBatteryMinutes(120), "2시간")
        XCTAssertEqual(formatBatteryMinutes(65), "1시간 5분")
    }
}

private final class FakeBatterySource: BatterySource, @unchecked Sendable {
    private let lock = NSLock()
    private var _info: BatteryInfo?
    private var _fallback: Double?
    private var _fallbackCalls = 0

    init(_ info: BatteryInfo?, fallback: Double? = nil) {
        _info = info
        _fallback = fallback
    }

    func set(_ info: BatteryInfo?) { lock.withLock { _info = info } }
    var fallbackCalls: Int { lock.withLock { _fallbackCalls } }
    func read() -> BatteryInfo? { lock.withLock { _info } }
    func fallbackTemperature() -> Double? {
        lock.withLock {
            _fallbackCalls += 1
            return _fallback
        }
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { t } }
    func advance(_ s: TimeInterval) { lock.withLock { t = t.addingTimeInterval(s) } }
}

@MainActor
final class BatteryMonitorTests: XCTestCase {
    private func makeMonitor(_ source: FakeBatterySource, clock: MutableClock = MutableClock()) -> BatteryMonitor {
        BatteryMonitor(source: source, now: { clock.now })
    }

    /// 날개가 읽는 `info` 는 펼침(setActive) 없이도 refresh 마다 갱신돼야 한다(Task 6 교훈).
    func testInfoUpdatesWithoutActivation() {
        let source = FakeBatterySource(info(80))
        let monitor = makeMonitor(source)
        XCTAssertNil(monitor.info)
        monitor.refresh()
        XCTAssertEqual(monitor.info?.percent, 80)
        source.set(info(79))
        monitor.refresh()
        XCTAssertEqual(monitor.info?.percent, 79)
    }

    func testFirstRefreshProducesNoEventAndFailedReadKeepsLastInfo() {
        let source = FakeBatterySource(info(15))
        let monitor = makeMonitor(source)
        monitor.refresh()
        XCTAssertTrue(monitor.liveEvents.isEmpty)
        source.set(nil)
        monitor.refresh()
        XCTAssertEqual(monitor.info?.percent, 15)
    }

    func testEventKeepsFourSecondsThenExpires() {
        let source = FakeBatterySource(info(50))
        let clock = MutableClock()
        let monitor = makeMonitor(source, clock: clock)
        var logged: [BatteryEvent] = []
        monitor.onEvent = { logged.append($0) }
        monitor.refresh()
        source.set(info(50, plugged: true, charging: true))
        monitor.refresh()
        XCTAssertEqual(logged, [.pluggedIn])
        XCTAssertEqual(monitor.liveEvents.map(\.event), [.pluggedIn])
        let expires = monitor.liveEvents[0].expiresAt
        XCTAssertEqual(expires.timeIntervalSince(clock.now), 4, accuracy: 0.001)
        clock.advance(3.9)
        XCTAssertEqual(monitor.liveEvents.count, 1)
        clock.advance(0.2)
        XCTAssertTrue(monitor.liveEvents.isEmpty)
    }

    func testNewEventReplacesOlderOneOfSameActivityKind() {
        let source = FakeBatterySource(info(50))
        let monitor = makeMonitor(source)
        monitor.refresh()
        source.set(info(50, plugged: true))
        monitor.refresh()
        source.set(info(50))
        monitor.refresh()
        XCTAssertEqual(monitor.liveEvents.map(\.event), [.unplugged])
    }

    func testLowAndPowerEventsCoexist() {
        let source = FakeBatterySource(info(21, plugged: true))
        let monitor = makeMonitor(source)
        monitor.refresh()
        source.set(info(20))
        monitor.refresh()
        XCTAssertEqual(Set(monitor.liveEvents.map(\.event)), [.unplugged, .low20])
    }

    func testUnchangedInfoDoesNotTouchEvents() {
        let source = FakeBatterySource(info(50))
        let monitor = makeMonitor(source)
        monitor.refresh()
        monitor.refresh()
        XCTAssertTrue(monitor.liveEvents.isEmpty)
    }

    func testFallbackTemperatureOnlyWhileActiveAndOnlyWhenRegistryLacksIt() async throws {
        let source = FakeBatterySource(info(50), fallback: 31.5)
        let monitor = makeMonitor(source)
        monitor.refresh()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(source.fallbackCalls, 0, "비활성에서는 느린 센서 읽기를 하지 않는다")

        monitor.setActive(true)
        try await waitUntil { monitor.info?.temperatureCelsius == 31.5 }
        // 새 읽기가 와도 직전 센서 온도를 이어받아 깜빡이지 않는다.
        source.set(info(49))
        monitor.refresh()
        XCTAssertEqual(monitor.info?.percent, 49)
        XCTAssertEqual(monitor.info?.temperatureCelsius, 31.5)

        monitor.setActive(false)
        let calls = source.fallbackCalls
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(source.fallbackCalls, calls)
    }

    func testRegistryTemperatureSkipsFallback() async throws {
        var withTemp = info(50)
        withTemp.temperatureCelsius = 33
        let source = FakeBatterySource(withTemp, fallback: 99)
        let monitor = makeMonitor(source)
        monitor.refresh()
        monitor.setActive(true)
        try await Task.sleep(for: .milliseconds(150))
        monitor.setActive(false)
        XCTAssertEqual(source.fallbackCalls, 0)
        XCTAssertEqual(monitor.info?.temperatureCelsius, 33)
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("조건이 \(timeout)초 안에 참이 되지 않았다"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

final class HostBatterySourceTests: XCTestCase {
    /// 실제 맥북에서만 의미가 있다(배터리 없는 기계는 건너뜀).
    func testReadsRealBatteryWithinRange() throws {
        guard let b = HostBatterySource().read() else { throw XCTSkip("내장 배터리가 없는 기계") }
        XCTAssertTrue((0 ... 100).contains(b.percent))
        if let c = b.cycleCount { XCTAssertGreaterThan(c, 0) }
        if let m = b.maxCapacityPercent { XCTAssertTrue((30 ... 130).contains(m)) }
    }
}
