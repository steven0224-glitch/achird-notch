import AchirdCore
import SwiftUI

/// 처음 켠 사람의 둘러보기. 컨트롤러가 만들어 `NotchViewModel.guide` 에 두고, 끝나면 비운다.
@MainActor @Observable
final class TourGuide {
    var tour: Tour
    /// 이 맥에 있는 AI. 처음 켠 맥에서는 없는 AI 를 미리 꺼 둔다.
    let found: [WidgetID: AgentPresence]
    let store: SettingsStore
    @ObservationIgnored var next: @MainActor () -> Void = {}
    @ObservationIgnored var back: @MainActor () -> Void = {}
    @ObservationIgnored var skip: @MainActor () -> Void = {}

    init(tour: Tour, store: SettingsStore) {
        self.tour = tour
        self.store = store
        found = AgentPresence.look()
    }

    var height: CGFloat { TourPanel.height(tour.step) + NotchLayout.pagePadding }
}

/// 둘러보기 카드: 할 일 한 줄, 까닭 한 줄, 고르는 단계면 고를 것, 아래 줄에 단계 점과 단추. 펼친 노치의 탭 줄 아래에 붙는다.
struct TourPanel: View {
    let guide: TourGuide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 페이지를 가린 단계의 몸통 폭. 영어 안내가 한 줄에 들어간다.
    static let width: CGFloat = 476
    private static let agentHeight: CGFloat = 46, cardHeight: CGFloat = 30, gap: CGFloat = 6
    private static let textHeight: CGFloat = 36, padding: CGFloat = 12, sectionGap: CGFloat = 10

    static func height(_ step: TourStep) -> CGFloat {
        let choices: CGFloat = switch step {
        case .agents: agentHeight + sectionGap
        case .cards: 2 * cardHeight + gap + sectionGap
        default: 0
        }
        return 2 * padding + textHeight + sectionGap + choices + WidgetHeights.claudeButtonsHeight
    }

    var body: some View {
        let tour = guide.tour
        VStack(alignment: .leading, spacing: Self.sectionGap) {
            ZStack(alignment: .topLeading) {
                text(tour.step).id(tour.step).appears(.textReveal())
            }
            .frame(maxWidth: .infinity, minHeight: Self.textHeight, maxHeight: Self.textHeight, alignment: .topLeading)
            if tour.step == .agents { agents.appears(.textReveal(delay: 0.05)) }
            if tour.step == .cards { cards.appears(.textReveal(delay: 0.05)) }
            HStack(spacing: 4) {
                dots(tour)
                Spacer(minLength: 0)
                if !tour.isLast { ClaudeCardButton(title: String(localized: "건너뛰기"), kind: .text) { guide.skip() } }
                if !tour.isFirst { ClaudeCardButton(title: String(localized: "이전"), kind: .outline) { guide.back() } }
                ClaudeCardButton(title: tour.isLast ? String(localized: "완료") : String(localized: "다음"),
                                 kind: tour.step.advancesWhenDone && !tour.isReviewing ? .outline : .filled) { guide.next() }
            }
        }
        .foregroundStyle(.white)
        .padding(Self.padding)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height(tour.step), alignment: .top)
        .notchCardSurface()
        .padding([.horizontal, .bottom], NotchLayout.pagePadding)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("둘러보기")
        .onChange(of: tour.step, initial: true) { AccessibilityNotification.Announcement(Self.title(tour.step, click: click)).post() }
    }

    private var click: Bool { guide.store.settings.expandTrigger == .click }

    private func text(_ step: TourStep) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(Self.title(step, click: click)).font(.system(size: 13, weight: .semibold))
                if guide.tour.isDone { SuccessCheck(size: 13) }
                Spacer(minLength: 0)
                Text(verbatim: "\(guide.tour.index + 1) / \(guide.tour.steps.count)")
                    .font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(.notchTertiary)
                    .accessibilityHidden(true)
            }
            Text(Self.detail(step, click: click)).font(.system(size: 11)).foregroundStyle(.notchSecondary).minimumScaleFactor(0.85)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private static func title(_ step: TourStep, click: Bool) -> String {
        switch step {
        case .open: click ? String(localized: "노치를 눌러 보세요") : String(localized: "포인터를 노치에 올려 보세요")
        case .turn: String(localized: "다음 페이지로 넘겨 보세요")
        case .drop: String(localized: "파일 하나를 노치에 놓아 보세요")
        case .agents: String(localized: "노치에 띄울 AI를 고르세요")
        case .cards: String(localized: "보고 싶은 카드를 고르세요")
        }
    }

    private static func detail(_ step: TourStep, click: Bool) -> String {
        switch step {
        case .open: click ? String(localized: "평소에는 닫혀 있다가 누르면 열리고, 바깥을 누르면 닫힙니다.")
            : String(localized: "평소에는 닫혀 있다가 포인터를 올리면 열리고, 빼면 닫힙니다.")
        case .turn: String(localized: "두 손가락으로 옆으로 밀거나 위의 아이콘을 누르세요.")
        case .drop: String(localized: "원본은 그대로 두고 선반에 담습니다. 필요할 때 끌어 내세요.")
        case .agents: String(localized: "승인까지 노치에서 하려면 설정 > AI 연결에서 훅을 설치하세요.")
        case .cards: String(localized: "나중에 설정 > 위젯에서 바꿀 수 있습니다.")
        }
    }

    private func dots(_ tour: Tour) -> some View {
        HStack(spacing: 5) {
            ForEach(tour.steps.indices, id: \.self) { i in
                Capsule().fill(.white.opacity(i == tour.index ? 0.9 : i < tour.index ? 0.5 : 0.2))
                    .frame(width: i == tour.index ? 14 : 5, height: 5)
            }
        }
        .animation(reduceMotion ? nil : Ease.out(0.3), value: tour.index)
        .accessibilityHidden(true)
    }

    private var agents: some View {
        HStack(spacing: Self.gap) {
            ForEach(guide.store.settings.agentOrder, id: \.self) { ai in
                TourChoice(isOn: guide.store.showsAgent(ai), height: Self.agentHeight) { guide.store.setAgent(ai, shown: $0) } label: {
                    ai.pageIcon(size: 15).frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ai.title).font(.system(size: 12, weight: .semibold))
                        Text(guide.found[ai]?.app == true ? String(localized: "이 Mac에 있음") : String(localized: "이 Mac에 없음"))
                            .font(.system(size: 9.5)).foregroundStyle(.notchTertiary)
                    }
                }
            }
        }
    }

    private var cards: some View {
        let ids = guide.store.settings.widgetOrder.filter { !WidgetID.agents.contains($0) }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: 4), spacing: Self.gap) {
            ForEach(ids, id: \.self) { id in
                TourChoice(isOn: guide.store.settings.enabledWidgets.contains(id), height: Self.cardHeight) { on in
                    if on { guide.store.settings.enabledWidgets.insert(id) } else { guide.store.settings.enabledWidgets.remove(id) }
                } label: {
                    id.pageIcon(size: 11).frame(width: 14)
                    Text(id == .system ? String(localized: "시스템") : id.title).font(.system(size: 11, weight: .medium)).minimumScaleFactor(0.8)
                }
            }
        }
    }
}

/// 켜고 끄는 칸 하나. 칸 전체를 누를 수 있다.
private struct TourChoice<Label: View>: View {
    let isOn: Bool
    let height: CGFloat
    let set: (Bool) -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NotchTheme.innerCornerRadius, style: .continuous)
        Button { set(!isOn) } label: {
            HStack(spacing: 5) {
                HStack(spacing: 5) { label }.layoutPriority(1).opacity(isOn ? 1 : 0.55)
                Spacer(minLength: 0)
                DrawnCheckbox(isOn: isOn)
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(shape.fill(.white.opacity((isOn ? 0.12 : 0.05) + (hovering ? 0.05 : 0))))
            .contentShape(shape)
            .animation(reduceMotion ? nil : Ease.out(0.15), value: isOn)
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityValue(isOn ? "켜짐" : "꺼짐")
    }
}
