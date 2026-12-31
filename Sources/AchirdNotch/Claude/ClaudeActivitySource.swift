import AchirdCore
import AppKit
import SwiftUI

/// Claude 위성 거품: 세션이 일하거나 답을 기다리는 동안, 그리고 끝나거나 멈춘 뒤 잠시 노치 왼쪽에 하나. 손쉬운 사용 이름은 "Claude 작업 2 · 승인 1".
/// `claudeEnabled` 가 꺼져 있으면 내지 않는다(R16). 거품만 끄는 스위치는 `enabledActivities.claude`(컨트롤러가 거른다).
@MainActor
final class ClaudeActivitySource: ActivitySource {
    private let center: ClaudeCenter
    private let settings: SettingsStore

    init(center: ClaudeCenter, settings: SettingsStore) {
        self.center = center
        self.settings = settings
        observeContinuously({
            _ = center.bubble
            _ = center.bubbleState
            _ = center.limitAboutToRunOut
            _ = center.waitingRows
            _ = center.questionsWhileAway
            _ = settings.settings.claudeEnabled
        }, onChange: { NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil) })
    }

    var activities: [LiveActivity] {
        guard settings.settings.claudeEnabled, center.bubbleState.isVisible(at: .now) || !center.waitingRows.isEmpty else { return [] }
        return [LiveActivity(kind: .claude, id: "claude", expiresAt: center.waitingRows.isEmpty ? center.bubbleState.visibleUntil : nil,
                             detail: ClaudeBubbleView.label(center))]
    }

    func makeWingsView(for activity: LiveActivity) -> NotchWings { NotchWings() }

    func makeSatelliteView(for activity: LiveActivity) -> SatelliteBubble? {
        let rows = center.waitingRows
        let label = settings.settings.enabledWidgets.contains(.claude) ? rows.first.map {
            WaitingSessionLabel(title: $0.title, additional: rows.count - 1, awayCount: center.questionsWhileAway.count)
        } : nil
        // 원과 이름 캡슐이 같은 뷰라 서로 늘어나고 줄어들며 바뀐다.
        return SatelliteBubble(activity: activity, view: AnyView(ClaudeBubbleView(center: center, waiting: label)),
                               waitingLabelWidth: label?.width, card: label == nil ? AnyView(ClaudeStatusCard(center: center)) : nil,
                               closable: label != nil && rows.first.map(center.canHide) == true)
    }
}

struct WaitingSessionLabel: View {
    let title: String
    let additional: Int
    var awayCount = 0
    private let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private let padding: CGFloat = 8
    private let spacing: CGFloat = 4

    /// 가장 넓은 거품: 상한까지 찬 이름 + 두 자리 세션 수 + 시계. 패널은 거품이 뜨고 사라져도 크기가 같게 늘 이 폭을 비워 둔다.
    static let maxWidth = WaitingSessionLabel(title: String(repeating: "가", count: 40), additional: 99, awayCount: 1).width

    private var suffix: String { "+\(additional)" }
    var width: CGFloat {
        let attributes = [NSAttributedString.Key.font: font]
        let titleWidth = min(ceil((title as NSString).size(withAttributes: attributes).width), NotchLayout.wingMaxContentWidth)
        let countWidth = additional == 0 ? 0 : spacing + ceil((suffix as NSString).size(withAttributes: attributes).width)
        let clockWidth = awayCount > 0 ? 10 + spacing : 0
        return max(SatelliteLayout.diameter, titleWidth + countWidth + clockWidth + 2 * padding)
    }

    var body: some View {
        HStack(spacing: spacing) {
            if awayCount > 0 {
                Image(systemName: "clock").font(.system(size: 9, weight: .semibold))
                    .frame(width: 10).foregroundStyle(ClaudeBubbleView.orange)
            }
            Text(verbatim: title).lineLimit(1)
            if additional > 0 { Text(verbatim: suffix).fixedSize().foregroundStyle(ClaudeBubbleView.orange) }
        }
        .font(Font(font))
        .foregroundStyle(.white)
        .padding(.horizontal, padding)
        .frame(width: width, height: SatelliteLayout.diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(additional > 0 ? "답 기다림 · \(title) 외 \(additional)개 세션" : "답 기다림 · \(title)")
        .accessibilityValue(awayCount > 0 ? "자리 비운 사이 \(awayCount)개" : "")
    }
}

/// Claude 거품. 답을 기다리는 세션이 있으면 원(`AgentBubbleView`)이 왼쪽으로 늘어나 세션 이름 캡슐이 된다.
/// 폭은 바깥(`SatelliteBubblesView`)이 정하고, 여기서는 주어진 폭을 검은 캡슐로 채운다.
struct ClaudeBubbleView: View {
    let center: ClaudeCenter
    var waiting: WaitingSessionLabel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 원일 때는 안쪽 거품이 바탕을 칠한다. 같은 자리에 두 번 칠하면 가장자리가 진해져 계단이 보이므로 살짝 안으로 넣는다.
        Capsule().fill(.black).padding(waiting == nil ? 1 : 0)
            .overlay { Capsule().strokeBorder(Self.orange.opacity(waiting == nil ? 0 : 0.8), lineWidth: 1.5).padding(1.5) }
            // 이름은 노치 쪽 끝에 붙어 있고, 캡슐이 늘어나며 드러난다.
            .overlay(alignment: .trailing) { if let waiting { waiting.transition(swap) } }
            .clipShape(Capsule())
            .overlay(alignment: .trailing) {
                if waiting == nil {
                    AgentBubbleView(state: center.bubbleState, finishedAt: center.finishedAt, attention: Self.orange, working: .blue,
                                    limitWarning: center.limitAboutToRunOut != nil, warningEdge: .leading, label: Self.label(center) ?? "Claude Code") {
                        ClaudeMark(size: SatelliteLayout.iconSize + 1.5).foregroundStyle(Self.orange)
                    }
                    .transition(swap)
                }
            }
            .animation(reduceMotion ? nil : NotchMotion.bubble, value: waiting == nil)
    }

    private var swap: AnyTransition { reduceMotion ? .identity : AnyTransition(.blurReplace(.downUp)) }

    /// 손쉬운 사용 이름. 한도가 곧 바닥나면 뒤에 붙인다.
    static func label(_ center: ClaudeCenter) -> String? {
        guard let text = center.bubble?.tooltip ?? agentRestingLabel("Claude Code", center.bubbleState) else { return nil }
        return center.limitAboutToRunOut.map { String(localized: "\(text) · \($0) 한도 1시간 안에 소진 예상") } ?? text
    }

    static let orange = Color(red: 0.85, green: 0.47, blue: 0.34)
}

/// 거품 문구가 없을 때의 이름: 끝나거나 멈춘 세션만 남았거나, 하위 작업의 결과를 기다리며 쉰다.
func agentRestingLabel(_ name: String, _ state: AgentBubbleState) -> String? {
    switch state.urgent {
    case .failed: String(localized: "\(name) 오류로 멈춤")
    case .done: String(localized: "\(name) 끝남")
    case .working: String(localized: "\(name) 작업 중")
    default: nil
    }
}

/// Claude 공식 12갈래 비대칭 스파크버스트 마크. 작은 크기(10.5~13 pt)에서도 선명하게 그려진다.
struct ClaudeMark: View {
    let size: CGFloat

    var body: some View {
        ClaudeMarkShape()
            .fill(.foreground)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct ClaudeMarkShape: Shape {
    private static let rays: [(deg: CGFloat, len: CGFloat, tip: CGFloat, base: CGFloat)] = [
        (-117, 0.94, 0.125, 0.080),
        (-80,  0.90, 0.082, 0.055),
        (-48,  0.92, 0.118, 0.075),
        (-12,  0.89, 0.085, 0.058),
        (14,   0.86, 0.095, 0.065),
        (43,   0.80, 0.072, 0.050),
        (58,   0.86, 0.090, 0.060),
        (96,   0.92, 0.092, 0.062),
        (127,  0.84, 0.075, 0.052),
        (150,  0.86, 0.088, 0.060),
        (-176, 0.91, 0.078, 0.055),
        (-145, 0.91, 0.112, 0.072),
    ]

    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) / 2
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        let core = r * 0.24
        path.addEllipse(in: CGRect(x: c.x - core, y: c.y - core, width: core * 2, height: core * 2))
        for ray in Self.rays {
            let rad = ray.deg * .pi / 180
            let ux = cos(rad), uy = sin(rad)
            let vx = -uy, vy = ux
            let tipR = r * ray.tip
            let baseR = r * ray.base
            let dist = r * ray.len - tipR
            let tipCenter = CGPoint(x: c.x + ux * dist, y: c.y + uy * dist)
            path.move(to: CGPoint(x: c.x - vx * baseR, y: c.y - vy * baseR))
            path.addArc(center: tipCenter, radius: tipR,
                        startAngle: .radians(rad - .pi / 2), endAngle: .radians(rad + .pi / 2),
                        clockwise: false)
            path.addLine(to: CGPoint(x: c.x + vx * baseR, y: c.y + vy * baseR))
            path.closeSubpath()
        }
        return path
    }
}
