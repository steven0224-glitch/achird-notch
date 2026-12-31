import AchirdCore
import SwiftUI

/// Gemini·GPT 위성 거품: 세션이 일하거나 승인을 기다리는 동안, 그리고 끝나거나 멈춘 뒤 잠시 노치 왼쪽에 하나.
@MainActor
final class GeminiActivitySource: ActivitySource {
    private let center: GeminiCenter
    private let settings: SettingsStore

    init(center: GeminiCenter, settings: SettingsStore) {
        self.center = center
        self.settings = settings
        observeContinuously({
            _ = center.bubble
            _ = center.bubbleState
            _ = center.limitAboutToRunOut
            _ = settings.settings[agent: center.brand].enabled
        }, onChange: { NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil) })
    }

    var activities: [LiveActivity] {
        guard settings.settings[agent: center.brand].enabled, center.bubbleState.isVisible(at: .now) else { return [] }
        return [LiveActivity(kind: center.brand.activity, id: center.brand.rawValue, expiresAt: center.bubbleState.visibleUntil, detail: GeminiBubbleView.label(center))]
    }

    func makeWingsView(for activity: LiveActivity) -> NotchWings { NotchWings() }

    func makeSatelliteView(for activity: LiveActivity) -> SatelliteBubble? {
        SatelliteBubble(activity: activity, view: AnyView(GeminiBubbleView(center: center)),
                        card: AnyView(GeminiStatusCard(center: center)))
    }
}

/// Gemini·GPT 거품. 모양은 `AgentBubbleView`.
struct GeminiBubbleView: View {
    let center: GeminiCenter

    var body: some View {
        AgentBubbleView(state: center.bubbleState, finishedAt: center.finishedAt, attention: center.brand.attention, working: center.brand.working,
                        limitWarning: center.limitAboutToRunOut != nil, label: Self.label(center) ?? center.brand.name) {
            center.brand.mark(size: SatelliteLayout.iconSize).foregroundStyle(center.brand.accent)
                .offset(y: center.brand == .gemini ? -0.5 : 0) // 별 기호는 글자 줄에 맞춰져 원 가운데보다 한 화소 낮다.
        }
    }

    static func label(_ center: GeminiCenter) -> String? {
        guard let text = center.bubble?.tooltip ?? agentRestingLabel(center.brand.name, center.bubbleState) else { return nil }
        return center.limitAboutToRunOut.map { String(localized: "\(text) · \($0) 한도 1시간 안에 소진 예상") } ?? text
    }
}
