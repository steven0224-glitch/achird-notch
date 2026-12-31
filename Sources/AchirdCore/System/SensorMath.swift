import Foundation

public struct TemperatureReading: Sendable, Equatable {
    public let name: String
    public let celsius: Double

    public init(name: String, celsius: Double) {
        self.name = name
        self.celsius = celsius
    }
}

/// 유효한 온도 범위(°C). 일부 센서는 -9201.1 같은 무효 값을 돌려준다.
public let validTemperatureRange: Range<Double> = 5.0 ..< 130.0

public enum TemperatureRowStatus: Equatable, Sendable {
    /// 다이 온도 평균·최대에 들어간다.
    case used
    /// 유효하지만 다이 센서가 아니라 집계에서 빠진다.
    case notAggregated
    /// 범위 밖의 무효 값.
    case invalid
}

/// 개발자 탭의 센서 표에서 줄마다 어떻게 보일지. `summarizeDieTemperatures` 와 같은 기준이다.
public func temperatureRowStatus(_ r: TemperatureReading) -> TemperatureRowStatus {
    guard validTemperatureRange.contains(r.celsius) else { return .invalid }
    return r.name.hasPrefix("PMU tdie") ? .used : .notAggregated
}

/// 이름이 `PMU tdie` 로 시작하고 `validTemperatureRange` 안인 값만 평균·최대를 낸다. 범위 밖 무효 값은 버린다.
public func summarizeDieTemperatures(_ r: [TemperatureReading]) -> (average: Double, maximum: Double)? {
    let values = r.filter { temperatureRowStatus($0) == .used }.map(\.celsius)
    guard let maximum = values.max() else { return nil }
    return (values.reduce(0, +) / Double(values.count), maximum)
}

public struct CPUTicks: Sendable, Equatable {
    public var user, system, idle, nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// 코어별 틱의 변화량을 합쳐 (user+system+nice) / 전체 를 0…1 로 돌려준다.
/// 코어 수가 다르거나 비었거나 틱이 줄었거나 변화가 없으면 nil.
public func cpuUsage(previous: [CPUTicks], current: [CPUTicks]) -> Double? {
    guard !previous.isEmpty, previous.count == current.count else { return nil }
    var busy: UInt64 = 0
    var total: UInt64 = 0
    for (p, c) in zip(previous, current) {
        guard c.user >= p.user, c.system >= p.system, c.idle >= p.idle, c.nice >= p.nice else { return nil }
        let b = (c.user - p.user) + (c.system - p.system) + (c.nice - p.nice)
        busy += b
        total += b + (c.idle - p.idle)
    }
    guard total > 0 else { return nil }
    return Double(busy) / Double(total)
}

/// 바이트 카운터 두 값으로 초당 속도를 구한다. 카운터 리셋(`current < previous`)·`interval <= 0`·`interval > 30` 이면 nil.
public func byteRate(previous: UInt64, current: UInt64, interval: TimeInterval) -> Double? {
    guard current >= previous, interval > 0, interval <= 30 else { return nil }
    return Double(current - previous) / interval
}
