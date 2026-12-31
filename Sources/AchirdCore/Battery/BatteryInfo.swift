import Foundation
import IOKit.ps

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Battery/BatteryManager.swift (AGPL-3.0):
//   레지스트리 키(CycleCount, AppleRawMaxCapacity/DesignCapacity)와 어댑터 Watts 읽는 방법.
// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/managers/BatteryActivityManager.swift (GPL-3.0):
//   IOPS 전원 소스 설명에서 용량·충전·전원 상태를 뽑는 방법.
// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/managers/MacBatteryManager.swift (GPL-3.0):
//   내장 배터리 소스만 고르고 현재/최대 용량으로 퍼센트를 내는 방법.

public struct BatteryInfo: Equatable, Sendable {
    public var percent: Int
    public var isCharging: Bool
    public var isPluggedIn: Bool
    public var adapterWatts: Int?
    /// 충전 중이면 완충까지, 방전 중이면 방전까지의 분. 계산 중이거나 해당 없으면 nil.
    public var minutesRemaining: Int?
    public var cycleCount: Int?
    public var maxCapacityPercent: Int?
    public var temperatureCelsius: Double?
    /// 지금 Mac 이 쓰는 전력(W).
    public var systemWatts: Double?
    /// 배터리를 드나드는 전력(W). 들어가면 +, 나오면 -.
    public var batteryWatts: Double?

    public init(percent: Int, isCharging: Bool, isPluggedIn: Bool, adapterWatts: Int? = nil,
                minutesRemaining: Int? = nil, cycleCount: Int? = nil, maxCapacityPercent: Int? = nil,
                temperatureCelsius: Double? = nil) {
        self.percent = percent
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.adapterWatts = adapterWatts
        self.minutesRemaining = minutesRemaining
        self.cycleCount = cycleCount
        self.maxCapacityPercent = maxCapacityPercent
        self.temperatureCelsius = temperatureCelsius
    }
}

public enum BatteryEvent: Equatable, Sendable {
    case pluggedIn, unplugged, low20, low10

    /// 라이브 액티비티 종류: 전원 연결·분리는 `.power`, 부족 경고는 `.batteryLow`.
    public var activityKind: ActivityKind {
        switch self {
        case .pluggedIn, .unplugged: .power
        case .low20, .low10: .batteryLow
        }
    }

    /// 이벤트 로그에 남기는 이름(종류만, 값 없음).
    public var logName: String {
        switch self {
        case .pluggedIn: "pluggedIn"
        case .unplugged: "unplugged"
        case .low20: "low20"
        case .low10: "low10"
        }
    }
}

/// 직전 값과 비교해 일어난 일을 돌려준다. 첫 읽기(previous nil)는 기준만 잡으므로 이벤트가 없다.
/// 부족 경고는 전원이 연결되지 않았을 때 21 이상 → 20 이하(또는 11 이상 → 10 이하)로 내려가는 순간 한 번이다.
public func batteryEvents(previous: BatteryInfo?, current: BatteryInfo) -> [BatteryEvent] {
    guard let previous else { return [] }
    var events: [BatteryEvent] = []
    if current.isPluggedIn != previous.isPluggedIn { events.append(current.isPluggedIn ? .pluggedIn : .unplugged) }
    if !current.isPluggedIn {
        if previous.percent > 20, current.percent <= 20 { events.append(.low20) }
        if previous.percent > 10, current.percent <= 10 { events.append(.low10) }
    }
    return events
}

/// IOPS 내장 배터리 설명(`power`), 어댑터 상세(`adapter`), `AppleSmartBattery` 레지스트리 속성(`registry`)을 합친다.
/// 용량 정보가 없거나 최대 용량이 0 이면 nil.
///
/// 실측(macOS 27.2, M4 Pro): `CycleCount` 는 최상위, `AppleRawMaxCapacity`·`DesignCapacity` 는 `BatteryData` 안에 있고
/// `Temperature` 키는 어디에도 없다. 이전 macOS 에서는 최상위에 있었으므로 두 곳을 모두 본다.
public func makeBatteryInfo(power: [String: Any], adapter: [String: Any]?, registry: [String: Any]?) -> BatteryInfo? {
    guard let current = power[kIOPSCurrentCapacityKey] as? Int,
          let maximum = power[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { return nil }
    let isPluggedIn = power[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
    let isCharging = power[kIOPSIsChargingKey] as? Bool ?? false

    let minutesKey = isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
    let minutes = (power[minutesKey] as? Int).flatMap { $0 > 0 ? $0 : nil }

    func registryInt(_ key: String) -> Int? {
        (registry?[key] as? Int) ?? ((registry?["BatteryData"] as? [String: Any])?[key] as? Int)
    }
    var maxCapacityPercent: Int?
    if let raw = registryInt("AppleRawMaxCapacity"), let design = registryInt("DesignCapacity"), raw > 0, design > 0 {
        maxCapacityPercent = Int((Double(raw) / Double(design) * 100).rounded())
    }
    // 센티도(°C × 100). 1 °C 미만이나 100 °C 이상은 무효 값으로 본다.
    let temperature = registryInt("Temperature").map { Double($0) / 100 }.flatMap { (1.0 ..< 100.0).contains($0) ? $0 : nil }

    var info = BatteryInfo(
        percent: min(max(current * 100 / maximum, 0), 100),
        isCharging: isCharging,
        isPluggedIn: isPluggedIn,
        adapterWatts: isPluggedIn ? adapter?[kIOPSPowerAdapterWattsKey] as? Int : nil,
        minutesRemaining: minutes,
        cycleCount: registryInt("CycleCount"),
        maxCapacityPercent: maxCapacityPercent,
        temperatureCelsius: temperature
    )
    func number(_ value: Any?) -> Double? { (value as? NSNumber).map { Double($0.int64Value) } }
    // mW. 막 연결을 바꾼 직후에는 0 이 온다.
    info.systemWatts = number((registry?["PowerTelemetryData"] as? [String: Any])?["SystemLoad"]).flatMap { (100 ..< 500_000).contains($0) ? $0 / 1000 : nil }
    if let mV = number(registry?["Voltage"]), let mA = number(registry?["Amperage"]) {
        let watts = mV * mA / 1_000_000
        info.batteryWatts = abs(watts) < 500 ? watts : nil
    }
    return info
}

/// 레지스트리에 `Temperature` 가 없을 때의 대체값: "gas gauge battery" 센서들의 평균(5 ..< 80 °C 만).
public func batteryTemperature(from readings: [TemperatureReading]) -> Double? {
    let values = readings.filter { $0.name.hasPrefix("gas gauge battery") && (5.0 ..< 80.0).contains($0.celsius) }.map(\.celsius)
    return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
}

/// 65 → "1시간 5분", 120 → "2시간", 45 → "45분".
public func formatBatteryMinutes(_ minutes: Int) -> String {
    let h = minutes / 60, m = minutes % 60
    if h == 0 { return String(localized: "\(m)분") }
    return m == 0 ? String(localized: "\(h)시간") : String(localized: "\(h)시간 \(m)분")
}
