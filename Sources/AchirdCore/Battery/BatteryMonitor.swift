import Foundation
import IOKit
import IOKit.ps
import Observation

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/managers/BatteryActivityManager.swift (GPL-3.0):
//   `IOPSNotificationCreateRunLoopSource` 로 전원 변화를 받는 구조와 컨텍스트 포인터 전달 방식.
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Battery/BatteryMonitor.swift (AGPL-3.0):
//   변화 알림에서 상태를 다시 읽고 같은 값이면 게시하지 않는 방식, 메인 런루프에 붙이는 방식.
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Battery/BatteryManager.swift (AGPL-3.0):
//   `AppleSmartBattery` 서비스를 IORegistry 에서 찾아 속성을 읽는 방식. 충전 제한·SMC 쓰기·헬퍼는 가져오지 않았다(읽기 전용).

/// 배터리 상태 읽기. 구현은 상태가 없고 어느 스레드에서 불러도 된다.
public protocol BatterySource: Sendable {
    /// 내장 배터리의 현재 값(빠름, 약 1 ms). 내장 배터리가 없거나 읽지 못하면 nil.
    func read() -> BatteryInfo?
    /// 레지스트리에 `Temperature` 가 없을 때 쓰는 느린(약 90 ms) 대체 온도. 메인 스레드 밖에서 부른다.
    func fallbackTemperature() -> Double?
}

/// 이 Mac 의 실제 배터리. IOPS 전원 소스 + `AppleSmartBattery` 레지스트리, 읽기만 한다(루트·헬퍼 없음).
public struct HostBatterySource: BatterySource {
    public init() {}

    public func read() -> BatteryInfo? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
            return makeBatteryInfo(power: description, adapter: adapter, registry: Self.registryProperties())
        }
        return nil
    }

    public func fallbackTemperature() -> Double? {
        batteryTemperature(from: HostSensorSource().temperatures())
    }

    private static func registryProperties() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return properties?.takeRetainedValue() as? [String: Any]
    }
}

/// 전원 소스 변화(퍼센트·전원 연결·시간 추정)를 받는 런루프 소스. 해제하면 런루프에서 뗀다.
final class PowerSourceWatcher: @unchecked Sendable {
    private let handler: @Sendable () -> Void
    private var source: CFRunLoopSource?

    init?(handler: @escaping @Sendable () -> Void) {
        self.handler = handler
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let created = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<PowerSourceWatcher>.fromOpaque(context).takeUnretainedValue().handler()
        }, context)?.takeRetainedValue() else { return nil }
        source = created
        // 메뉴 추적 같은 다른 런루프 모드에서도 날개 숫자가 멈추지 않게 common 모드에 붙인다.
        CFRunLoopAddSource(CFRunLoopGetMain(), created, .commonModes)
    }

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }
}

public struct TimedBatteryEvent: Equatable, Sendable {
    public let event: BatteryEvent
    public let expiresAt: Date
}

/// 배터리 상태 측정기. `start()` 이후 전원 변화 알림마다 `info` 를 갱신한다(펼침과 무관하게 접힌 상태에서도 최신).
/// 전원 연결·분리·부족 경고는 이벤트마다 `eventLife` 초 동안 라이브 액티비티로 남는다.
/// 레지스트리에 온도가 없는 기계에서는 활성(펼침) 동안만 센서 온도를 `sensorInterval` 주기로 따로 읽는다.
@MainActor @Observable
public final class BatteryMonitor {
    public private(set) var info: BatteryInfo?
    /// 만료 여부와 상관없이 마지막으로 일어난 이벤트들(종류별 하나). 쓸 때는 `liveEvents` 를 본다.
    public private(set) var events: [TimedBatteryEvent] = []
    /// 최근 12시간 잔량. 앱을 껐다 켜도 이어지게 `defaults` 에 남긴다.
    public private(set) var trend: BatteryTrend
    /// 새 이벤트가 생길 때마다 호출한다(로그용). 값은 넘기지 않는다.
    @ObservationIgnored public var onEvent: ((BatteryEvent) -> Void)?

    @ObservationIgnored private let source: any BatterySource
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let eventLife: TimeInterval
    @ObservationIgnored private let sensorInterval: TimeInterval
    @ObservationIgnored private var watcher: PowerSourceWatcher?
    @ObservationIgnored private var sensorTask: Task<Void, Never>?
    @ObservationIgnored private var registryHasTemperature = false
    @ObservationIgnored private var sensorTemperature: Double?
    @ObservationIgnored private let defaults: UserDefaults?
    private static let trendKey = "BatteryTrend.v1"

    public init(source: any BatterySource = HostBatterySource(), now: @escaping @Sendable () -> Date = Date.init,
                eventLife: TimeInterval = 4, sensorInterval: TimeInterval = 10, defaults: UserDefaults? = nil) {
        self.source = source
        self.now = now
        self.eventLife = eventLife
        self.sensorInterval = sensorInterval
        self.defaults = defaults
        trend = defaults?.data(forKey: Self.trendKey).flatMap { try? JSONDecoder().decode(BatteryTrend.self, from: $0) } ?? BatteryTrend()
    }

    /// 아직 만료되지 않은 이벤트.
    public var liveEvents: [TimedBatteryEvent] {
        let t = now()
        return events.filter { $0.expiresAt > t }
    }

    /// 전원 변화 알림 구독을 시작하고 한 번 읽어 기준을 잡는다. 두 번 불러도 한 번만 구독한다.
    public func start() {
        guard watcher == nil else { return }
        refresh()
        watcher = PowerSourceWatcher { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// 지금 값을 읽어 `info` 를 갱신하고 이벤트를 만든다. 읽기에 실패하면 직전 값을 그대로 둔다.
    public func refresh() {
        guard var new = source.read() else { return }
        registryHasTemperature = new.temperatureCelsius != nil
        if new.temperatureCelsius == nil { new.temperatureCelsius = sensorTemperature } // 센서 값을 이어받아 깜빡이지 않게
        let previous = info
        guard new != previous else { return }
        info = new
        recordTrend(new)

        let found = batteryEvents(previous: previous, current: new)
        guard !found.isEmpty else { return }
        let t = now()
        var kept = events.filter { $0.expiresAt > t }
        for event in found {
            // 같은 액티비티 종류 안에서는 마지막 이벤트만 남긴다(low20 뒤 low10 이면 low10).
            kept.removeAll { $0.event.activityKind == event.activityKind }
            kept.append(TimedBatteryEvent(event: event, expiresAt: t.addingTimeInterval(eventLife)))
        }
        events = kept
        found.forEach { onEvent?($0) }
    }

    private func recordTrend(_ info: BatteryInfo) {
        var next = trend
        guard next.record(percent: info.percent, charging: info.isCharging, now: now()) else { return }
        trend = next
        defaults?.set(try? JSONEncoder().encode(next), forKey: Self.trendKey)
    }

    /// 펼침 동안 켠다. 켜질 때 한 번 읽고, 레지스트리에 온도가 없으면 센서 온도 읽기를 돌린다.
    public func setActive(_ on: Bool) {
        sensorTask?.cancel()
        sensorTask = nil
        guard on else { return }
        refresh()
        sensorTask = Task { [weak self] in await self?.runSensorTemperature() }
    }

    private func runSensorTemperature() async {
        while !Task.isCancelled {
            if !registryHasTemperature {
                let source = self.source
                let temperature = await Task.detached { source.fallbackTemperature() }.value
                guard !Task.isCancelled else { return }
                applySensorTemperature(temperature)
            }
            try? await Task.sleep(for: .seconds(sensorInterval))
            guard !Task.isCancelled else { return }
            refresh() // 쓰는 전력은 전원 변화 알림이 오지 않는다.
        }
    }

    private func applySensorTemperature(_ temperature: Double?) {
        guard let temperature else { return }
        sensorTemperature = temperature
        if var current = info, !registryHasTemperature, current.temperatureCelsius != temperature {
            current.temperatureCelsius = temperature
            info = current
        }
    }
}
