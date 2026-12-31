import AchirdCore
import SwiftUI

/// 잠자기 방지 라이브 액티비티: 켜진 동안 노치 왼쪽 위성 거품에 호박색 컵. 올리면 도움말 "잠자기 방지 · 42분 남음"(무기한이면 "무기한").
/// 위성 종류라 날개는 쓰지 않는다(`selectDisplay`).
@MainActor
final class CaffeinateSource: ActivitySource {
    private let caffeinate: Caffeinate

    init(caffeinate: Caffeinate) {
        self.caffeinate = caffeinate
        observeContinuously({ _ = caffeinate.state },
                            onChange: { NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil) })
    }

    var activities: [LiveActivity] { caffeinate.state.activity.map { [$0] } ?? [] }

    func makeWingsView(for activity: LiveActivity) -> NotchWings { NotchWings() }

    func makeSatelliteView(for activity: LiveActivity) -> SatelliteBubble? {
        func bubble(_ now: Date) -> SatelliteBubbleView {
            SatelliteBubbleView(symbol: "cup.and.saucer.fill", color: Self.amber, symbolSize: 11,
                                label: SatelliteTooltip.text(for: activity, now: now) ?? "")
        }
        let view = activity.expiresAt.map { end in AnyView(KeepAwakeMinutes(end: end) { bubble($0) }) } ?? AnyView(bubble(.now))
        return SatelliteBubble(activity: activity, view: view)
    }

    /// 호박색(amber, #FFBF00).
    private static let amber = Color(red: 1, green: 0.75, blue: 0)
}

/// 남은 시간 글자("42분")가 바뀌는 순간(끝에서 1분 간격)에만 `content` 를 다시 그린다. `content` 는 그 순간의 시각을 받는다.
struct KeepAwakeMinutes<Content: View>: View {
    let end: Date
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        // 기준점 = 지금 이전의 "끝 - n분". 분 글자(올림)는 정확히 그 간격으로 바뀐다.
        let start = end.addingTimeInterval(-60 * (max(0, end.timeIntervalSinceNow) / 60).rounded(.up))
        TimelineView(.periodic(from: start, by: 60)) { context in content(context.date) }
    }
}

/// 남은 시간 글자("42분").
struct KeepAwakeRemainingText: View {
    let end: Date
    var suffix = ""

    var body: some View {
        KeepAwakeMinutes(end: end) { Text(KeepAwake.durationText(end.timeIntervalSince($0)) + suffix).monospacedDigit() }
    }
}
