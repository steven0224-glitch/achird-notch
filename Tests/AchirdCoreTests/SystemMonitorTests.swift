import XCTest
@testable import AchirdCore

/// 호출할 때마다 카운터가 늘어나는 가짜 센서.
private final class FakeSource: SensorSource, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var _dieTemp: Double
    init(dieTemp: Double = 50) { _dieTemp = dieTemp }

    var tempCalls: Int { lock.withLock { calls } }
    func setDieTemp(_ v: Double) { lock.withLock { _dieTemp = v } }
    private var failIO = false
    func setFailIO(_ v: Bool) { lock.withLock { failIO = v } }

    func cpuTicks() -> [CPUTicks] {
        let n = UInt64(lock.withLock { calls })
        return [CPUTicks(user: 100 * n, system: 0, idle: 100 * n, nice: 0)]
    }
    func temperatures() -> [TemperatureReading] {
        lock.withLock {
            calls += 1
            return [TemperatureReading(name: "PMU tdie1", celsius: _dieTemp),
                    TemperatureReading(name: "gas gauge battery", celsius: 31)]
        }
    }
    func gpuUtilization() -> Int? { 7 }
    func memory() -> (used: UInt64, total: UInt64, pressure: Int) { (8, 16, 1) }
    func networkBytes() -> (inBytes: UInt64, outBytes: UInt64)? {
        let n = UInt64(lock.withLock { calls })
        return lock.withLock { failIO } ? nil : (1000 * n, 500 * n)
    }
    func diskBytes() -> (read: UInt64, write: UInt64)? {
        let n = UInt64(lock.withLock { calls })
        return lock.withLock { failIO } ? nil : (4000 * n, 2000 * n)
    }
}

final class SystemSamplerTests: XCTestCase {
    func testFirstSampleHasNoRatesSecondDoes() async throws {
        let clock = ClockBox()
        let sampler = SystemSampler(source: FakeSource(), uptime: { clock.now })
        let first = await sampler.sample()
        XCTAssertNil(first.cpuUsage)
        XCTAssertNil(first.netInBytesPerSec)
        XCTAssertEqual(first.gpuUtilization, 7)
        XCTAssertEqual(first.memoryTotalBytes, 16)
        XCTAssertEqual(try XCTUnwrap(first.dieTemp).maximum, 50, accuracy: 0.001)
        XCTAssertEqual(first.rawTemperatures.count, 2)

        clock.now += 2
        let second = await sampler.sample()
        XCTAssertEqual(try XCTUnwrap(second.cpuUsage), 0.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(second.netInBytesPerSec), 500, accuracy: 0.001) // 1000B / 2s
        XCTAssertEqual(try XCTUnwrap(second.netOutBytesPerSec), 250, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(second.diskReadBytesPerSec), 2000, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(second.diskWriteBytesPerSec), 1000, accuracy: 0.001)
    }

    /// 읽기 실패(nil) 샘플을 기준으로 삼으면 다음 정상 샘플이 누적 전체를 한 번에 본 급증이 된다. 앞뒤 어느 쪽이 실패여도 속도는 nil 이다.
    func testFailedIOSampleNeverProducesSpike() async {
        let clock = ClockBox()
        let source = FakeSource()
        let sampler = SystemSampler(source: source, uptime: { clock.now })
        _ = await sampler.sample()
        source.setFailIO(true)
        clock.now += 2
        let failed = await sampler.sample()
        XCTAssertNil(failed.netInBytesPerSec)
        XCTAssertNil(failed.diskReadBytesPerSec)

        source.setFailIO(false)
        clock.now += 2
        let recovered = await sampler.sample() // 직전이 실패였으므로 기준이 없다
        XCTAssertNil(recovered.netInBytesPerSec)
        XCTAssertNil(recovered.netOutBytesPerSec)
        XCTAssertNil(recovered.diskReadBytesPerSec)
        XCTAssertNil(recovered.diskWriteBytesPerSec)

        clock.now += 2
        let next = await sampler.sample()
        XCTAssertNotNil(next.netInBytesPerSec)
        XCTAssertNotNil(next.diskReadBytesPerSec)
    }

    func testResetDropsBaselineAndLongGapDropsRates() async {
        let clock = ClockBox()
        let sampler = SystemSampler(source: FakeSource(), uptime: { clock.now })
        _ = await sampler.sample()
        clock.now += 2
        await sampler.reset()
        let afterReset = await sampler.sample()
        XCTAssertNil(afterReset.cpuUsage)
        clock.now += 31
        let afterGap = await sampler.sample()
        XCTAssertNil(afterGap.cpuUsage)
        XCTAssertNil(afterGap.netInBytesPerSec)
    }
}

private final class ClockBox: @unchecked Sendable {
    var now: TimeInterval = 1000
}

@MainActor
final class SystemMonitorTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 3, _ cond: @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return cond()
    }

    func testSamplesOnlyWhileActive() async {
        let source = FakeSource()
        let monitor = SystemMonitor(source: source, interval: { 0.05 })
        XCTAssertNil(monitor.snapshot)
        monitor.setActive(true)
        let got = await waitUntil { monitor.snapshot?.cpuUsage != nil }
        XCTAssertTrue(got)
        monitor.setActive(false)
        try? await Task.sleep(for: .milliseconds(150)) // 진행 중이던 한 번이 끝나기를 기다린다
        let frozen = source.tempCalls
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(source.tempCalls, frozen)
    }

    /// 시스템 카드를 고정해 펼친 채 화면을 잠그면 측정도 쉬고, 풀면 이어진다.
    func testPinnedCardStopsSamplingWhileScreenIsOff() async {
        let source = FakeSource()
        let monitor = SystemMonitor(source: source, interval: { 0.05 })
        monitor.setActive(true)
        let started = await waitUntil { source.tempCalls > 0 }
        XCTAssertTrue(started)
        monitor.setScreenActive(false)
        try? await Task.sleep(for: .milliseconds(150))
        let frozen = source.tempCalls
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(source.tempCalls, frozen)
        monitor.setScreenActive(true)
        let resumed = await waitUntil { source.tempCalls > frozen }
        XCTAssertTrue(resumed)
        monitor.setActive(false)
    }

    func testTempAlertStaysOnJustBelowTheLimit() async {
        let source = FakeSource(dieTemp: 95)
        let monitor = SystemMonitor(source: source, interval: { 0.05 }, alertInterval: 0.05)
        monitor.configureTempAlert(enabled: true, celsius: 90)
        let on = await waitUntil { monitor.tempAlertActive }
        XCTAssertTrue(on)
        source.setDieTemp(88)
        let read = await waitUntil { monitor.alertTemperature == 88 }
        XCTAssertTrue(read)
        XCTAssertTrue(monitor.tempAlertActive, "3도 안에서는 끄지 않는다")
        source.setDieTemp(86)
        let off = await waitUntil { !monitor.tempAlertActive }
        XCTAssertTrue(off)
        monitor.configureTempAlert(enabled: false, celsius: 90)
    }

    func testTempAlertSamplesTemperaturesWhileInactive() async {
        let source = FakeSource(dieTemp: 95)
        let monitor = SystemMonitor(source: source, interval: { 0.05 }, alertInterval: 0.05)
        monitor.configureTempAlert(enabled: true, celsius: 90)
        let on = await waitUntil { monitor.tempAlertActive }
        XCTAssertTrue(on)
        XCTAssertNil(monitor.snapshot, "비활성일 때는 전체 측정을 하지 않는다")
        XCTAssertEqual(monitor.alertTemperature ?? 0, 95, accuracy: 0.001)
        source.setDieTemp(60)
        let off = await waitUntil { !monitor.tempAlertActive }
        XCTAssertTrue(off)
        XCTAssertEqual(monitor.alertTemperature ?? 0, 60, accuracy: 0.001, "온도 전용 모드에서도 날개용 온도가 갱신된다")
        monitor.configureTempAlert(enabled: false, celsius: 90)
        try? await Task.sleep(for: .milliseconds(150))
        let frozen = source.tempCalls
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(source.tempCalls, frozen)
    }
}

final class HostSensorSourceTests: XCTestCase {
    func testHostReadingsAreSane() {
        let host = HostSensorSource()
        XCTAssertEqual(host.cpuTicks().count, ProcessInfo.processInfo.processorCount)
        let m = host.memory()
        XCTAssertEqual(m.total, ProcessInfo.processInfo.physicalMemory)
        XCTAssertTrue(m.used > 0 && m.used <= m.total)
        XCTAssertTrue([1, 2, 4].contains(m.pressure))
    }
}
