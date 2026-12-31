import Foundation
import Observation

/// 블루투스 소리 장치의 배터리(%). 기종에 따라 일부만 있거나 하나도 없다.
public struct EarphoneBattery: Equatable, Sendable {
    public var main: Int?
    public var left: Int?
    public var right: Int?
    public var charger: Int?

    /// 화면에 보일 값: 하나짜리면 그 값, 좌우가 있으면 덜 남은 쪽.
    public var level: Int? { main ?? [left, right].compactMap { $0 }.min() }

    /// `system_profiler SPBluetoothDataType -json` 의 연결된 장치에서 이 오디오 장치의 값을 찾는다.
    /// 오디오 장치 UID 는 "AA-BB-CC-DD-EE-FF:output" 꼴이라 주소로 맞춘다. 배터리 값이 하나도 없으면 nil.
    static func parse(_ report: Data, deviceUID: String) -> EarphoneBattery? {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: report) else { return nil }
        let address = hexDigits(deviceUID.prefix { $0 != ":" })
        guard address.count == 12 else { return nil }
        for controller in root["SPBluetoothDataType"]?.array ?? [] {
            for entry in controller["device_connected"]?.array ?? [] {
                guard case .object(let named) = entry else { continue }
                for device in named.values where hexDigits(device["device_address"]?.string ?? "") == address {
                    func level(_ key: String) -> Int? {
                        device["device_batteryLevel" + key]?.string.flatMap { Int($0.filter(\.isNumber)) }
                            .flatMap { (0...100).contains($0) ? $0 : nil }
                    }
                    let battery = EarphoneBattery(main: level("Main"), left: level("Left"), right: level("Right"), charger: level("Case"))
                    return battery.level == nil && battery.charger == nil ? nil : battery
                }
            }
        }
        return nil
    }

    private static func hexDigits(_ text: some StringProtocol) -> String {
        text.uppercased().filter(\.isHexDigit)
    }
}

/// 블루투스 이어폰·스피커가 연결되면 잠깐 알린다. 소리 장치 목록만 보므로 블루투스 권한이 필요 없다.
@MainActor @Observable
public final class EarphoneMonitor {
    public struct Connection: Equatable, Sendable {
        public let uid: String
        public let name: String
        public var battery: EarphoneBattery?
        public var expiresAt: Date
    }

    public private(set) var connection: Connection?

    /// 보여 주는 시간. 배터리를 늦게 알게 되면 그때부터 `afterBattery` 만큼은 더 보인다.
    static let showFor: TimeInterval = 5
    static let afterBattery: TimeInterval = 3
    /// 통화로 바뀔 때처럼 장치가 잠깐 사라졌다 돌아와도 다시 알리지 않는다.
    static let quietFor: TimeInterval = 60

    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let devices: @Sendable () async -> [AudioDeviceRecord]?
    @ObservationIgnored private let battery: @Sendable (String) async -> EarphoneBattery?
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async throws -> Void
    /// 지금 연결된 장치. 처음 읽기 전에는 nil 이라, 앱을 켤 때 이미 연결돼 있던 것은 알리지 않는다.
    @ObservationIgnored private var known: Set<String>?
    @ObservationIgnored private var lastSeen: [String: Date] = [:]
    @ObservationIgnored private var showing: Task<Void, Never>?
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var appliedRefreshGeneration = 0

    public init(devices: @escaping @Sendable () async -> [AudioDeviceRecord]?,
                battery: @escaping @Sendable (String) async -> EarphoneBattery? = EarphoneMonitor.readBattery,
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                now: @escaping @Sendable () -> Date = Date.init) {
        self.devices = devices
        self.battery = battery
        self.sleep = sleep
        self.now = now
    }

    /// 소리 장치 목록이 바뀔 때마다, 그리고 시작할 때 한 번 부른다.
    public func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        guard let list = await devices() else { return }
        // 이전 읽기가 최신 읽기보다 늦게 도착해도 방금 연결된 장치를 지우지 않는다.
        guard generation > appliedRefreshGeneration else { return }
        appliedRefreshGeneration = generation
        let connected = list.filter { $0.transport == .bluetooth && $0.outputChannels > 0 && !$0.isHidden }
        let before = known
        let uids = Set(connected.map(\.uid))
        known = uids
        let at = now()
        for gone in (before ?? []).subtracting(uids) { lastSeen[gone] = at }
        if let shown = connection, !uids.contains(shown.uid) { hide() }
        guard let before,
              let new = connected.first(where: {
                  !before.contains($0.uid) && lastSeen[$0.uid].map { at.timeIntervalSince($0) >= Self.quietFor } != false
              }) else { return }
        show(new)
    }

    private func show(_ device: AudioDeviceRecord) {
        showing?.cancel()
        connection = Connection(uid: device.uid, name: device.name, expiresAt: now().addingTimeInterval(Self.showFor))
        showing = Task { [weak self, battery, sleep] in
            // 배터리는 연결되고 몇 초 뒤에야 알려지기도 한다.
            for delay in [0.3, 1.2, 2.0] {
                do { try await sleep(delay) } catch { return }
                if let found = await battery(device.uid) {
                    self?.found(found, for: device.uid)
                    break
                }
            }
            while let left = self?.remaining(for: device.uid), left > 0 {
                do { try await sleep(left) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func found(_ battery: EarphoneBattery, for uid: String) {
        guard connection?.uid == uid, let expiry = connection?.expiresAt else { return }
        connection?.battery = battery
        connection?.expiresAt = max(expiry, now().addingTimeInterval(Self.afterBattery))
    }

    private func remaining(for uid: String) -> TimeInterval? {
        connection.flatMap { $0.uid == uid ? $0.expiresAt.timeIntervalSince(now()) : nil }
    }

    private func hide() {
        showing?.cancel()
        showing = nil
        connection = nil
    }

    /// macOS 시스템 정보에서 한 번 읽는다(약 0.1초).
    @Sendable nonisolated public static func readBattery(deviceUID: String) async -> EarphoneBattery? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let report = DMGInstaller.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"], timeout: 5, captureOutput: true)
                continuation.resume(returning: report.succeeded ? EarphoneBattery.parse(report.output, deviceUID: deviceUID) : nil)
            }
        }
    }
}
