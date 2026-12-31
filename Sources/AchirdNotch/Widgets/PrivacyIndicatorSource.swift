import AchirdCore
import SwiftUI

/// 카메라·마이크 사용 라이브 액티비티: 노치 왼쪽 위성 거품(초록 카메라, 주황 마이크 — macOS 메뉴 막대 표시 색).
/// 위성 종류라 날개는 쓰지 않는다(`selectDisplay`).
@MainActor
final class PrivacyIndicatorSource: ActivitySource {
    private let monitor: PrivacyMonitor

    init(monitor: PrivacyMonitor) {
        self.monitor = monitor
        observeContinuously({ _ = monitor.camera; _ = monitor.microphone; _ = monitor.microphoneApps },
                            onChange: { NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil) })
    }

    var activities: [LiveActivity] { monitor.activities }

    func makeWingsView(for activity: LiveActivity) -> NotchWings { NotchWings() }

    func makeSatelliteView(for activity: LiveActivity) -> SatelliteBubble? {
        let label = SatelliteTooltip.text(for: activity, now: .now) ?? ""
        let bubble: SatelliteBubbleView
        switch activity.kind {
        case .camera: bubble = SatelliteBubbleView(symbol: "video.fill", color: .green, symbolSize: 11.5, label: label)
        case .microphone: bubble = SatelliteBubbleView(symbol: "mic.fill", color: .orange, label: label)
        default: return nil
        }
        return SatelliteBubble(activity: activity, view: AnyView(bubble))
    }
}
