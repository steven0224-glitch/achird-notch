import AchirdCore
import CoreAudio
import SwiftUI

/// 이어폰 연결 라이브 액티비티: 블루투스 소리 장치가 연결되면 접힌 노치에 이름과 배터리를 잠깐 보인다.
@MainActor
final class EarphoneSource: ActivitySource {
    private let monitor: EarphoneMonitor
    private var listening = false

    init(monitor: EarphoneMonitor = EarphoneMonitor(devices: { try? await CoreAudioHAL.run { try CoreAudioHAL.readDevices() } })) {
        self.monitor = monitor
        observeContinuously({ _ = monitor.connection },
                            onChange: { NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil) })
    }

    /// 앱이 도는 동안 장치 목록이 바뀔 때만 깨어난다.
    func start() {
        guard !listening else { return }
        listening = true
        var address = HALProp.address(kAudioHardwarePropertyDevices)
        let monitor = monitor
        // `@Sendable` 이 없으면 이 블록이 메인 액터 것이 되어, HAL 큐에서 불리는 순간 앱이 죽는다.
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, CoreAudioHAL.queue) { @Sendable _, _ in
            Task { @MainActor in await monitor.refresh() }
        }
        Task { await monitor.refresh() }
    }

    var activities: [LiveActivity] {
        monitor.connection.map { [LiveActivity(kind: .earphone, id: "earphone-\($0.uid)", expiresAt: $0.expiresAt)] } ?? []
    }

    func makeWingsView(for activity: LiveActivity) -> NotchWings {
        guard let connection = monitor.connection else { return NotchWings() }
        return NotchWings(leading: EarphoneIcon(name: connection.name), trailing: EarphoneWingText(monitor: monitor, name: connection.name))
    }
}

private struct EarphoneIcon: View {
    let name: String
    @State private var arrived = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .symbolEffect(.bounce, value: arrived)
            .onAppear { if !reduceMotion { arrived = true } }
            .accessibilityHidden(true)
    }

    private var symbol: String {
        let name = name.lowercased()
        if name.contains("airpods max") { return "airpods.max" }
        if name.contains("airpods pro") { return "airpods.pro" }
        if name.contains("airpods") { return "airpods" }
        return "headphones"
    }
}

/// 이름, 그리고 알게 되면 배터리 %. monitor 를 직접 읽어 늦게 온 배터리도 같은 날개에 나타난다.
private struct EarphoneWingText: View {
    let monitor: EarphoneMonitor
    let name: String

    var body: some View {
        let level = monitor.connection?.battery?.level
        HStack(spacing: 5) {
            Text(verbatim: name).lineLimit(1).truncationMode(.tail).foregroundStyle(.white)
            if let level {
                GaugeRing(percent: Double(level), color: level <= 20 ? .red : .green)
                Text(verbatim: "\(level)%").monospacedDigit().fixedSize()
                    .foregroundStyle(level <= 20 ? .red : .green)
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(level.map { $0 <= 20 ? "\(name) 연결됨, 배터리 부족 \($0)%" : "\(name) 연결됨, 배터리 \($0)%" } ?? "\(name) 연결됨")
    }
}
