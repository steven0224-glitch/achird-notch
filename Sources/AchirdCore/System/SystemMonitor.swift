import Foundation
import Observation

public struct SystemSnapshot: Sendable {
    public var cpuUsage: Double?
    public var dieTemp: (average: Double, maximum: Double)?
    public var gpuUtilization: Int?
    public var memoryUsedBytes: UInt64
    public var memoryTotalBytes: UInt64
    /// 1 정상, 2 경고, 4 위험.
    public var memoryPressure: Int
    public var netInBytesPerSec: Double?
    public var netOutBytesPerSec: Double?
    public var diskReadBytesPerSec: Double?
    public var diskWriteBytesPerSec: Double?
    public var rawTemperatures: [TemperatureReading]
    /// 센서를 한 번 읽는 데 걸린 시간(초).
    public var sampleDuration: TimeInterval

    public init(cpuUsage: Double? = nil, dieTemp: (average: Double, maximum: Double)? = nil,
                gpuUtilization: Int? = nil, memoryUsedBytes: UInt64 = 0, memoryTotalBytes: UInt64 = 0,
                memoryPressure: Int = 1, netInBytesPerSec: Double? = nil, netOutBytesPerSec: Double? = nil,
                diskReadBytesPerSec: Double? = nil, diskWriteBytesPerSec: Double? = nil,
                rawTemperatures: [TemperatureReading] = [], sampleDuration: TimeInterval = 0) {
        self.cpuUsage = cpuUsage
        self.dieTemp = dieTemp
        self.gpuUtilization = gpuUtilization
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryPressure = memoryPressure
        self.netInBytesPerSec = netInBytesPerSec
        self.netOutBytesPerSec = netOutBytesPerSec
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.rawTemperatures = rawTemperatures
        self.sampleDuration = sampleDuration
    }
}

/// 센서를 읽고 직전 읽기와 비교해 속도를 계산한다. 메인 스레드 밖에서 돈다.
actor SystemSampler {
    private struct Raw {
        let time: TimeInterval
        let cpu: [CPUTicks]
        let net: (inBytes: UInt64, outBytes: UInt64)?
        let disk: (read: UInt64, write: UInt64)?
    }

    private let source: SensorSource
    private let uptime: @Sendable () -> TimeInterval
    private var previous: Raw?
    private var previousUsage: (time: TimeInterval, cpu: [CPUTicks])?

    init(source: SensorSource, uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.source = source
        self.uptime = uptime
    }

    /// 기준 읽기를 버린다. 다음 읽기는 속도 없이 기준만 만든다.
    func reset() { previous = nil }

    func temperatures() -> [TemperatureReading] { source.temperatures() }

    /// 그래프용 가벼운 읽기: 느린 온도 센서는 건드리지 않는다.
    func usage() -> UsageTrend.Sample {
        let t = uptime(), cpu = source.cpuTicks(), mem = source.memory()
        defer { previousUsage = (t, cpu) }
        return UsageTrend.Sample(at: t, cpu: previousUsage.flatMap { t > $0.time && t - $0.time <= 30 ? cpuUsage(previous: $0.cpu, current: cpu) : nil },
                                 gpu: source.gpuUtilization().map { Double($0) / 100 },
                                 memory: mem.total > 0 ? Double(mem.used) / Double(mem.total) : nil)
    }

    func sample() -> SystemSnapshot {
        let start = uptime()
        let cpu = source.cpuTicks()
        let temps = source.temperatures()
        let gpu = source.gpuUtilization()
        let mem = source.memory()
        let net = source.networkBytes()
        let disk = source.diskBytes()
        let raw = Raw(time: start, cpu: cpu, net: net, disk: disk)
        defer { previous = raw }

        var snap = SystemSnapshot(dieTemp: summarizeDieTemperatures(temps), gpuUtilization: gpu,
                                  memoryUsedBytes: mem.used, memoryTotalBytes: mem.total, memoryPressure: mem.pressure,
                                  rawTemperatures: temps)
        if let p = previous {
            let dt = start - p.time
            // 30초가 넘는 간격은 "지금" 값이 아니므로 속도를 내지 않는다(byteRate 와 같은 기준).
            if dt > 0, dt <= 30 { snap.cpuUsage = cpuUsage(previous: p.cpu, current: cpu) }
            // 앞뒤 어느 쪽이든 읽기에 실패했으면 속도를 내지 않는다(0 을 기준으로 삼아 급증하는 것을 막는다).
            if let a = p.net, let b = net {
                snap.netInBytesPerSec = byteRate(previous: a.inBytes, current: b.inBytes, interval: dt)
                snap.netOutBytesPerSec = byteRate(previous: a.outBytes, current: b.outBytes, interval: dt)
            }
            if let a = p.disk, let b = disk {
                snap.diskReadBytesPerSec = byteRate(previous: a.read, current: b.read, interval: dt)
                snap.diskWriteBytesPerSec = byteRate(previous: a.write, current: b.write, interval: dt)
            }
        }
        snap.sampleDuration = uptime() - start
        return snap
    }
}

/// 시스템 상태 측정기. 활성(펼친 화면에서 보이는 중)일 때만 `interval()` 주기로 전체를 재고,
/// 온도 경고가 켜져 있으면 비활성이어도 온도만 `alertInterval`(기본 10초) 주기로 잰다.
@MainActor @Observable
public final class SystemMonitor {
    public private(set) var snapshot: SystemSnapshot?
    /// 경고가 켜져 있고 최대 다이 온도가 기준 이상인가.
    public private(set) var tempAlertActive = false
    /// 가장 최근에 잰 최대 다이 온도. 온도 전용 모드에서도 갱신되므로 경고 날개가 읽는다(`snapshot` 은 전체 측정 때만 갱신).
    public private(set) var alertTemperature: Double?
    /// 최근 1분 사용률. 활성일 때만 새 값으로 바뀐다(접힌 동안 모은 값으로 화면을 다시 그리지 않게).
    public private(set) var trend = UsageTrend()

    private enum Mode { case off, full, temperaturesOnly }

    @ObservationIgnored private let sampler: SystemSampler
    @ObservationIgnored private let interval: @MainActor () -> TimeInterval
    @ObservationIgnored private let alertInterval: TimeInterval
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var mode = Mode.off
    @ObservationIgnored private var active = false
    @ObservationIgnored private var screenActive = true
    @ObservationIgnored private var alertEnabled = false
    @ObservationIgnored private var alertCelsius = 90.0
    @ObservationIgnored private var lastMaxDie: Double?
    @ObservationIgnored private var trendEnabled = false
    @ObservationIgnored private var collected = UsageTrend()
    @ObservationIgnored private var trendTask: Task<Void, Never>?
    @ObservationIgnored private let trendInterval: TimeInterval

    public init(source: SensorSource, interval: @escaping @MainActor () -> TimeInterval, alertInterval: TimeInterval = 10, trendInterval: TimeInterval = 5) {
        sampler = SystemSampler(source: source)
        self.interval = interval
        self.alertInterval = alertInterval
        self.trendInterval = trendInterval
    }

    public func setActive(_ on: Bool) {
        active = on
        reconcile()
    }

    /// 화면이 꺼지거나 잠긴 동안 측정을 멈춘다. 고정해 펼친 카드와 온도 경고 모두.
    public func setScreenActive(_ on: Bool) {
        guard screenActive != on else { return }
        screenActive = on
        reconcile()
    }

    public func configureTempAlert(enabled: Bool, celsius: Double) {
        alertEnabled = enabled
        alertCelsius = celsius
        applyMaxDie(lastMaxDie)
        reconcile()
    }

    /// 켜 두면 접혀 있는 동안에도 사용률만 `trendInterval` 마다 모아, 펼치자마자 1분 그래프가 차 있다.
    public func configureTrend(enabled: Bool) {
        guard trendEnabled != enabled else { return }
        trendEnabled = enabled
        reconcileTrend()
    }

    private func reconcileTrend() {
        let wanted = trendEnabled && screenActive
        guard wanted != (trendTask != nil) else { return }
        trendTask?.cancel()
        trendTask = wanted ? Task { [weak self] in await self?.runTrend() } : nil
    }

    private func runTrend() async {
        while !Task.isCancelled {
            // GPU 사용률은 읽을 때마다 처음부터 다시 세어, 잇따라 읽으면 0 이 나온다. 활성일 때는 전체 측정이 읽은 값을 쓴다(`runFull`).
            if mode != .full {
                let sample = await sampler.usage()
                if !Task.isCancelled { addUsage(sample) }
            }
            try? await Task.sleep(for: .seconds(trendInterval), tolerance: .seconds(trendInterval / 5))
        }
    }

    private func addUsage(_ sample: UsageTrend.Sample) {
        // 앞 값과 너무 붙은 값은 CPU 사용률이 튄다.
        if collected.samples.last.map({ sample.at - $0.at >= 0.2 }) ?? true { collected.add(sample) }
        if mode == .full { trend = collected }
    }

    /// 지금 한 번 전체를 잰다(루프와 같은 기준 읽기를 쓰므로 두 번째 호출부터 속도가 나온다).
    public func sampleOnce() async -> SystemSnapshot {
        let snap = await sampler.sample()
        snapshot = snap
        applyMaxDie(snap.dieTemp?.maximum)
        return snap
    }

    private func reconcile() {
        reconcileTrend()
        let wanted: Mode = !screenActive ? .off : active ? .full : alertEnabled ? .temperaturesOnly : .off
        guard wanted != mode else { return }
        mode = wanted
        task?.cancel()
        task = nil
        switch wanted {
        case .off: break
        case .full: task = Task { [weak self] in await self?.runFull() }
        case .temperaturesOnly: task = Task { [weak self] in await self?.runTemperatures() }
        }
    }

    private func runFull() async {
        await sampler.reset() // 오래된 기준으로 평균을 내지 않는다.
        while !Task.isCancelled {
            let snap = await sampler.sample()
            guard !Task.isCancelled else { return }
            var shown = snap
            // 첫 읽기는 기준만 만든다. 다음 읽기까지 "—" 대신 접힌 동안 모은 방금 전 값을 보인다.
            if snap.cpuUsage == nil, let last = collected.samples.last, ProcessInfo.processInfo.systemUptime - last.at < 2 * trendInterval {
                shown.cpuUsage = last.cpu
            }
            snapshot = shown
            applyMaxDie(snap.dieTemp?.maximum)
            if trendEnabled {
                addUsage(.init(at: ProcessInfo.processInfo.systemUptime, cpu: snap.cpuUsage, gpu: snap.gpuUtilization.map { Double($0) / 100 },
                               memory: snap.memoryTotalBytes > 0 ? Double(snap.memoryUsedBytes) / Double(snap.memoryTotalBytes) : nil))
            }
            // 기준만 만든 첫 읽기 뒤에는 짧게 기다려 속도를 빨리 보인다.
            let wait = snap.cpuUsage == nil ? 0.5 : max(0.25, interval())
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    private func runTemperatures() async {
        while !Task.isCancelled {
            let temps = await sampler.temperatures()
            guard !Task.isCancelled else { return }
            applyMaxDie(summarizeDieTemperatures(temps)?.maximum)
            try? await Task.sleep(for: .seconds(alertInterval), tolerance: .seconds(alertInterval / 5))
        }
    }

    private func applyMaxDie(_ maximum: Double?) {
        lastMaxDie = maximum
        if alertTemperature != maximum { alertTemperature = maximum }
        // 켜진 뒤에는 3도 내려가야 끈다. 기준 근처에서 켜졌다 꺼졌다 하지 않게.
        let limit = tempAlertActive ? alertCelsius - 3 : alertCelsius
        let triggered = alertEnabled && (maximum.map { $0 >= limit } ?? false)
        if triggered != tempAlertActive { tempAlertActive = triggered }
    }
}
