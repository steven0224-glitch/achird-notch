import AchirdCore
import SwiftUI

/// 노치 타이머 라이브 액티비티: 도는 동안 노치 왼쪽 거품에 남은 분과 줄어드는 고리. 누르면 시간 메뉴가 뜬다.
@MainActor
final class TimerSource: ActivitySource {
    private let timer: NotchTimer

    init(timer: NotchTimer) {
        self.timer = timer
        observeContinuously({ _ = timer.run },
                            onChange: { NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil) })
    }

    var activities: [LiveActivity] { timer.run.map { [LiveActivity(kind: .timer, id: "timer", expiresAt: $0.end)] } ?? [] }

    func makeWingsView(for activity: LiveActivity) -> NotchWings { NotchWings() }

    func makeSatelliteView(for activity: LiveActivity) -> SatelliteBubble? {
        timer.run.map { SatelliteBubble(activity: activity, view: AnyView(TimerBubbleView(run: $0, activity: activity))) }
    }
}

struct TimerBubbleView: View {
    let run: NotchTimer.Run
    let activity: LiveActivity
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimerRemaining(run: run, compact: true) { text, last in
            Text(verbatim: text)
                .font(.system(size: 10.5, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(last ? .orange : .white)
                .frame(width: SatelliteLayout.diameter, height: SatelliteLayout.diameter)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(SatelliteTooltip.text(for: activity, now: .now) ?? String(localized: "타이머"))
                .background(Circle().fill(.white.opacity(hovering ? 0.12 : 0)))
                .background(Circle().fill(.black))
                .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 2).padding(1.5))
                // 남은 양을 알리는 고리라 동작 줄이기에서도 줄어든다.
                .overlay {
                    AnimatedRing(color: last ? .orange : .white, lineWidth: 2, motion: .drain(from: run.start, to: run.end), animated: true).padding(1.5)
                }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
        .contentShape(Circle())
        .onHover { hovering = $0 }
    }
}

/// 남은 시간 글자. 글자가 바뀌는 순간에만 깨어나고, 마지막 1분은 초를 센다(`content` 의 둘째 값이 true).
struct TimerRemaining<Content: View>: View {
    let run: NotchTimer.Run
    /// 거품처럼 숫자만 들어가는 자리.
    var compact = false
    @ViewBuilder let content: (String, Bool) -> Content

    var body: some View {
        TimelineView(.explicit(NotchTimer.ticks(for: run, from: .now))) { tick in
            let left = run.end.timeIntervalSince(max(tick.date, run.start))
            content(NotchTimer.shortText(left, compact: compact), left <= 60)
        }
    }
}
