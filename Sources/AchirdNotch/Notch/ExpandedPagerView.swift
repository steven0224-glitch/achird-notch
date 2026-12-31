import AchirdCore
import SwiftUI

/// 펼침 상태: 페이지를 제 크기(`model.pageSizes`)로 가로 띠에 이어 붙이고, 보이는 페이지를 노치 가운데에 둔다.
/// 넘기기는 페이지 점 클릭, 가로 끌기(이 뷰), 스크롤(컨트롤러가 직접 받음). 몸통 모양은 루트가 같은 값으로 맞춘다.
struct ExpandedPagerView: View {
    let model: NotchViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// 만들어 둔 페이지. 펼칠 때는 보이는 페이지만 만들고, 스프링이 끝난 뒤 가까운 쪽부터 하나씩 더한다(한꺼번에 만들면 프레임이 빠진다).
    @State private var built: Set<Int> = []

    /// 위젯이 없을 때 안내 글자. 고정 문구라 컨트롤러가 시작할 때 한 번 재서(`size()`) 빈 페이지 크기를 정한다.
    struct EmptyLabel: View {
        var body: some View {
            Text("표시할 위젯이 없습니다 — 설정에서 켜세요")
                .font(.callout)
                .foregroundStyle(.notchSecondary)
                .fixedSize()
        }

        static func size() -> CGSize { NSHostingView(rootView: EmptyLabel()).fittingSize }
    }

    @State private var drag: (start: CGPoint, page: Int)?

    var body: some View {
        let size = model.visiblePageSize
        let covered = model.guide?.tour.step.coversPages == true
        ZStack(alignment: .top) {
            pages(size)
                .opacity(covered ? 0 : 1)
                .allowsHitTesting(!covered)
                .accessibilityHidden(covered)
                .animation(reduceMotion ? NotchMotion.reducedFade : NotchMotion.crossfade, value: covered)
            if model.pages.count > 1, model.guide?.tour.step != .open {
                NotchPageTabs(pages: model.pages, current: current, width: size.width) { model.selectTab($0) }
                    .geometryGroup() // 밑줄 곡선이 탭 줄 자리에 걸리지 않고 몸통과 함께 움직인다.
                    .modifier(PixelSnappedDrop(y: size.height - model.tourHeight - NotchLayout.dotsBottomPadding - NotchLayout.dotsHeight, scale: displayScale))
            }
            if !covered {
                ExpandedPageHeader(model: model, current: current, displayScale: displayScale, pageWidth: size.width)
                    .animation(reduceMotion ? nil : NotchMotion.page, value: current)
            }
            if let guide = model.guide {
                TourPanel(guide: guide)
                    .frame(width: size.width)
                    .geometryGroup()
                    .modifier(PixelSnappedDrop(y: size.height - model.tourHeight, scale: displayScale))
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 채팅 화면에서 글자를 끌어 고르는 동안 페이지가 따라 움직이지 않게 한다. 탭·←/→·트랙패드로 넘긴다.
        .gesture(swipe, isEnabled: !covered && !showsChat)
        .animation(reduceMotion ? NotchMotion.reducedFade : NotchMotion.page, value: current)
        .animation(reduceMotion ? nil : NotchMotion.page, value: model.pageSizes)
    }

    private func pages(_ size: CGSize) -> some View {
        ZStack(alignment: .top) {
            if model.pages.isEmpty {
                EmptyLabel()
                    .padding(.top, NotchLayout.cardTop(model.notchSize))
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .background(alignment: .top) { backing(size) }
            } else if reduceMotion {
                // 동작 줄이기: 띠를 밀지 않고 페이지를 제 검은 바탕째 크로스페이드한다.
                page(current).id(current).transition(.opacity)
            } else {
                strip
            }
        }
    }

    private var showsChat: Bool {
        model.pages.indices.contains(current) && model.pages[current].contains { (model.widgets[$0] as? any ChatHosting)?.chat.tab == .web }
    }

    private var current: Int { min(max(model.page, 0), max(model.pages.count - 1, 0)) }

    /// 위젯을 복제하지 않고 원형으로 배치한다. 보이지 않는 반대편에서만 페이지가 띠의 다른 끝으로 돌아간다.
    private var strip: some View {
        let strip = model.strip
        let width = strip.totalWidth
        let center = strip.center(page: current, translation: model.pageDrag ?? 0)
        let wraps = model.pages.count > 1
        let lap = wraps ? CGFloat(model.pageLap) : 0
        return ZStack(alignment: .top) {
            ForEach(model.pages.indices, id: \.self) { i in
                let turns = width > 0 ? (strip.center(of: i) - center) / width - lap : 0
                let size = model.pageSizes.indices.contains(i) ? model.pageSizes[i] : .zero
                // 자리는 늘 두고 내용만 넣는다. 펼치자마자 넘겨 막 만든 쪽도 옆에서 미끄러져 온다.
                ZStack(alignment: .top) {
                    if i == current || built.contains(i) { page(i).transition(.identity) }
                }
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .modifier(CircularPageOffset(turns: turns, width: width, wraps: wraps, scale: displayScale))
                    .accessibilityHidden(i != current)
                    .environment(\.notchPageShown, i == current)
            }
        }
        .onChange(of: current, initial: true) { built.insert(current) }
        .task(id: model.state.isExpanded) {
            guard model.state.isExpanded else { return }
            let count = model.pages.count, first = current
            for i in (0 ..< count).sorted(by: { ringDistance($0, first, count) < ringDistance($1, first, count) }) where !built.contains(i) {
                try? await Task.sleep(for: .milliseconds(built.count == 1 ? 550 : 50))
                guard !Task.isCancelled else { return }
                built.insert(i)
            }
        }
        .onChange(of: model.pageDrag != nil) { _, dragging in
            // 여는 도중에 끌기 시작하면 이웃이 비어 보이지 않게 바로 만든다.
            if dragging { built.formUnion(model.pages.indices) }
        }
    }

    private func ringDistance(_ a: Int, _ b: Int, _ count: Int) -> Int { min(abs(a - b), count - abs(a - b)) }

    /// 한 페이지의 위젯을 나란히 놓는다.
    private func page(_ i: Int) -> some View {
        let size = model.pageSizes.indices.contains(i) ? model.pageSizes[i] : .zero
        let ids = model.pages.indices.contains(i) ? model.pages[i] : []
        // 한 페이지의 카드는 가장 높은 카드에 맞춰 아래 끝을 나란히 한다.
        let cardHeight = ids.compactMap { id in model.widgets[id].map { model.cardHeights[id] ?? $0.preferredHeight } }.max()
        return HStack(alignment: .top, spacing: NotchLayout.widgetSpacing) {
            ForEach(ids, id: \.self) { id in
                if let w = model.widgets[id] {
                    let room = max(0, size.width - 2 * NotchLayout.pagePadding)
                    // 머리 줄 때문에 페이지가 카드보다 넓으면 하나뿐인 카드가 그 폭을 채운다.
                    let width = ids.count == 1 ? room : min(w.preferredWidth, room)
                    w.makeExpandedView()
                        .frame(width: width, height: cardHeight)
                        // 높이가 다른 페이지로 넘길 때 나가는 카드의 단추가 탭 아이콘과 겹치지 않게 탭 줄 위에서 자른다.
                        // 유리 바탕까지 자르면 몸통 밖에 회색 조각이 남고 프레임이 절반으로 떨어진다(2026-12-29).
                        .clipShape(AboveTabs(bottom: model.visiblePageSize.height - model.tourHeight - NotchLayout.cardTop(model.notchSize)
                                                - (model.pages.count > 1 ? NotchLayout.dotsBottomPadding + NotchLayout.dotsHeight : 0)))
                        .notchCardSurface()
                        .opensOnCardClick(w)
                }
            }
        }
        .padding(.top, NotchLayout.cardTop(model.notchSize))
        .frame(width: size.width, height: size.height, alignment: .top)
        .contentShape(Rectangle())
        .coordinateSpace(.named(ArtFlight.page))
        .background(alignment: .top) { backing(size) }
    }

    @ViewBuilder private func backing(_ size: CGSize) -> some View {
        if reduceMotion {
            NotchMorphShape(metrics: .target(for: .expanded(page: 0), notch: model.notchSize, wings: .zero, large: size))
                .fill(.black)
        }
    }

    /// 가로로 끌어 넘기기: 끄는 동안 띠가 포인터를 따라가고 몸통 크기도 이웃 페이지 사이를 보간한다.
    /// 놓을 때 거리·속도로 한 페이지 넘기거나 제자리로 스프링 복귀(`PageStrip.targetPage`).
    /// 자기 제스처가 있는 컨트롤(진행 막대·단추)은 자식 제스처라 먼저 받고, 선반 항목은 AppKit 뷰가 마우스를 직접 받는다.
    /// 짧은 움직임(`dragMinimumDistance` 미만)은 끌기로 인식되지 않아 클릭으로 남는다.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: PageStrip.dragMinimumDistance, coordinateSpace: .global)
            .onChanged { value in
                if ownsDrag(value) { model.pageDrag = reduceMotion ? 0 : value.translation.width }
            }
            .onEnded { value in
                defer { drag = nil }
                guard ownsDrag(value) else { return }
                let target = model.strip.targetPage(from: current, translation: value.translation.width,
                                                    velocity: value.velocity.width)
                withAnimation(reduceMotion ? nil : NotchMotion.page) {
                    model.turnPage(to: target, forward: value.translation.width < 0)
                    model.pageDrag = nil
                }
            }
    }

    /// 끄는 동안 승인 카드 등으로 다른 쪽이 열렸으면 남은 끌기는 버린다. 그대로 쓰면 막 열린 카드가 밀려난다.
    private func ownsDrag(_ value: DragGesture.Value) -> Bool {
        if drag?.start != value.startLocation { drag = (value.startLocation, current) }
        return drag?.page == current
    }

}

/// 옆으로는 자르지 않고 아래만 자른다. 카드는 옆 페이지까지 이어진다.
private struct AboveTabs: Shape {
    var bottom: CGFloat

    var animatableData: CGFloat {
        get { bottom }
        set { bottom = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - 4_000, y: rect.minY, width: rect.width + 8_000, height: max(0, bottom)))
    }
}

/// 단추는 몸통이 넓어지거나 좁아지는 매 프레임의 실제 폭을 따르고, 제목은 멈췄을 때의 폭으로 고른다(넘기는 도중 글자가 바뀌지 않게).
private struct ExpandedPageHeader: View, Animatable {
    let model: NotchViewModel
    let current: Int
    let displayScale: CGFloat
    var pageWidth: CGFloat
    @State private var pinBursts = 0

    nonisolated var animatableData: CGFloat {
        get { pageWidth }
        set { pageWidth = newValue }
    }

    var body: some View {
        // 반쪽 폭을 화소에 맞춘다. 소수 자리에 놓인 글자는 움직이는 동안 흐려졌다 선명해져 떨려 보인다.
        let half = (pageWidth / 2).snapped(displayScale)
        let (usable, inset) = room(pageWidth)
        let settled = model.pageSizes.indices.contains(current) ? room(model.pageSizes[current].width).usable : usable
        return HStack(spacing: 0) {
            Group {
                if model.pages.indices.contains(current), let first = model.pages[current].first {
                    let widgets = model.pages[current]
                    let title = widgets.map(name).joined(separator: " · ")
                    let shortTitle = widgets.map { $0 == .system ? String(localized: "시스템") : name($0) }.joined(separator: " · ")
                    let compact = widgets.count > 1 ? "\(name(first)) +\(widgets.count - 1)" : name(first)
                    let running = widgets.contains(.claude) && model.memoryBankWorking
                    // 펼친 동안 온 알림(못 보냄 · 복사됨)은 날개가 없으니 제목 자리에 잠깐 보인다.
                    let notice = model.wingsActivity.flatMap { [.taskProgress, .fileDrag].contains($0.kind) && $0.expiresAt != nil ? $0 : nil }
                    // 아이콘 폭이 달라도 제목은 어느 탭에서나 같은 자리에서 시작한다.
                    let titleIcon = first.pageIcon(size: 11).frame(width: 18, alignment: .leading)
                    let pageLabel = ViewThatFits(in: .horizontal) {
                        HStack(spacing: 3) { titleIcon; Text(verbatim: title) }.fixedSize()
                        if shortTitle != title {
                            HStack(spacing: 3) { titleIcon; Text(verbatim: shortTitle) }.fixedSize()
                        }
                        // 가장 좁은 창에서는 아이콘 칸의 빈자리를 줄여 아이콘을 지킨다.
                        HStack(spacing: 5) { first.pageIcon(size: 11); Text(verbatim: shortTitle) }.fixedSize()
                        Text(verbatim: title).fixedSize()
                        if shortTitle != title { Text(verbatim: shortTitle).fixedSize() }
                        Text(verbatim: compact).fixedSize()
                        first.pageIcon(size: 11)
                    }
                    Group {
                        if let notice {
                            HStack(spacing: 5) { model.wings?.leading; model.wings?.trailing }
                                .id(notice.id)
                                .accessibilityElement(children: .combine)
                        } else if running {
                            let name = Text(verbatim: "Memory Bank")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color(red: 0.56, green: 0.72, blue: 0.87))
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) { pageLabel; name.fixedSize() }
                                HStack(spacing: 4) { Text(verbatim: compact); name }.fixedSize()
                                pageLabel
                            }
                            .modifier(PageHeading(label: String(localized: "현재 탭, \(title), Memory Bank")))
                        } else {
                            pageLabel.modifier(PageHeading(label: String(localized: "현재 탭, \(title)")))
                        }
                    }
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .accessibilityIdentifier("expanded-page-title")
                    .help(running ? "\(title) · Memory Bank" : title)
                }
            }
            .frame(width: settled, alignment: .leading)
            .frame(width: usable, alignment: .leading).clipped()
            .padding(.horizontal, inset)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                if model.waitingSessionCount > 0, usable >= 2 * Self.buttonWidth + 4 {
                    waitButton(count: model.waitingSessionCount)
                }
                // 머리 줄이 좁으면 대기 목록과 핀이 먼저다.
                if usable >= CGFloat(model.waitingSessionCount > 0 ? 3 : 2) * (Self.buttonWidth + 4) - 4 { timerButton }
                if usable > 0 { pin(width: min(usable, Self.buttonWidth)) }
            }
            .frame(width: usable, alignment: .trailing).clipped()
            .padding(.horizontal, inset)
        }
        .lineLimit(1)
        .frame(width: max(0, 2 * half), height: model.notchSize.height)
        .frame(maxWidth: .infinity)
        // 위치는 보간된 폭이 결정한다. 이전 탭의 글자·심벌을 새 제목 위에 페이드하지 않는다.
        .transaction { $0.animation = nil }
    }

    /// 노치 한쪽에 남는 폭과 여백.
    private func room(_ width: CGFloat) -> (usable: CGFloat, inset: CGFloat) {
        let side = max(0, (width / 2).snapped(displayScale) - model.notchSize.width / 2)
        let target = side >= 2 * Self.buttonWidth + 4 ? 2 * Self.buttonWidth + 4 : Self.buttonWidth
        let inset = min(NotchLayout.pagePadding, max(0, (side - target) / 2)).snapped(displayScale)
        return (max(0, side - 2 * inset), inset)
    }

    /// AI 페이지는 보고 있는 화면의 이름을 쓴다(Codex 작업이면 Codex, 채팅이면 ChatGPT).
    private func name(_ id: WidgetID) -> String {
        (model.widgets[id] as? any ChatHosting).map { $0.chat.title($0.chat.tab) } ?? id.title
    }

    private func waitButton(count: Int) -> some View {
        let number = count > 99 ? "99+" : String(count)
        let agents = AgentBrand.allCases.compactMap { brand -> (brand: AgentBrand, count: Int)? in
            guard model.pages.contains(where: { $0.contains(brand.widget) }), let n = (model.widgets[brand.widget] as? GeminiWidget)?.pendingApprovalCount, n > 0 else { return nil }
            return (brand, n)
        }
        let claudeCount = max(0, count - agents.reduce(0) { $0 + $1.count })
        // Claude 가 기다리지 않으면 누를 때 열리는 첫 AI 의 표시를 쓴다.
        let first = claudeCount == 0 ? agents.first?.brand : nil
        let waiting = ((claudeCount > 0 ? [String(localized: "답을 기다리는 Claude Code 세션 \(claudeCount)개")] : []) + agents.map { String(localized: "승인을 기다리는 \($0.brand.name) 요청 \($0.count)건") })
            .joined(separator: " · ")
        let accessibilityLabel = first.map { String(localized: "\($0.name) 승인 카드 열기") } ?? String(localized: "Claude Code 대기 목록 열기")
        return Button { model.openWaitingSessions?() } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { waitIcon(first); Text(verbatim: String(localized: "대기 \(number)")) }.fixedSize()
                HStack(spacing: 3) { waitIcon(first); Text(verbatim: number) }.fixedSize()
                Text(verbatim: number).fixedSize()
            }
            .font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
            .foregroundStyle(first?.attention ?? ClaudeBubbleView.orange)
            .frame(minWidth: Self.buttonWidth, minHeight: Self.buttonWidth)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(String(localized: "\(waiting) 보기"))
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(waiting)
        .accessibilityIdentifier("expanded-claude-waiting")
    }

    @ViewBuilder private func waitIcon(_ brand: AgentBrand?) -> some View {
        if let brand {
            brand.mark(size: 10.5, weight: .semibold).accessibilityHidden(true)
        } else {
            ClaudeMark(size: 10.5)
        }
    }

    /// 타이머 시간 메뉴. 도는 동안은 남은 분을 보인다.
    private var timerButton: some View {
        Button { model.openTimerMenu?() } label: {
            Group {
                if let run = model.timer {
                    TimerRemaining(run: run) { text, last in
                        let ring = AnimatedRing(color: last ? .orange : .white, lineWidth: 1.6,
                                                motion: .drain(from: run.start, to: run.end), animated: true)
                            .background(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1.6))
                            .frame(width: 10, height: 10)
                        // 좁은 창(날씨)에서는 고리만 남는다. 남은 시간은 가리키면 보인다.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 4) {
                                ring
                                Text(verbatim: text).monospacedDigit().foregroundStyle(last ? .orange : .white.opacity(0.9))
                            }
                            .fixedSize()
                            ring
                        }
                    }
                } else {
                    Image(systemName: "timer").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
                }
            }
            .font(.system(size: 10.5, weight: .semibold))
            .frame(minWidth: Self.buttonWidth, minHeight: Self.buttonWidth, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(model.timer?.statusText(at: .now).map { "타이머 · \($0)" } ?? "타이머 켜기")
        .accessibilityLabel("타이머")
        .accessibilityValue(model.timer?.statusText(at: .now) ?? String(localized: "꺼짐"))
        .accessibilityIdentifier("expanded-timer")
    }

    private func pin(width: CGFloat) -> some View {
        Button { model.togglePin?() } label: {
            SwapIcon(symbol: model.pinned ? "pin.fill" : "pin")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(model.pinned ? 0.9 : 0.45))
                .bursts(on: pinBursts, color: .orange)
                // 그림을 카드 오른쪽 끝에 맞춘다. 누르는 자리는 그대로다.
                .frame(width: width, height: Self.buttonWidth, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onChange(of: model.pinned) { _, pinned in if pinned { pinBursts += 1 } }
        .help(model.pinned ? "고정 해제" : "펼친 채로 고정")
        .accessibilityLabel("노치 고정")
        .accessibilityValue(model.pinned ? "켜짐" : "꺼짐")
        .accessibilityIdentifier("expanded-pin")
    }

    private static let buttonWidth: CGFloat = 24

}

/// 탭 위치를 고정해 페이지 이름이 바뀌어도 포인터 아래 목적지가 밀리지 않게 한다.
struct NotchPageTabs: View {
    let pages: [[WidgetID]]
    let current: Int
    let width: CGFloat
    let select: (Int) -> Void
    @State private var hovered: Int?
    @Namespace private var activeTabIndicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let available = max(0, width - 2 * NotchLayout.pagePadding)
        let tabWidth = NotchLayout.tabWidth(page: width, count: pages.count)
        let labelWidth = min(116, (available - CGFloat(pages.count) * tabWidth) / 2 - 7)
        HStack(spacing: 0) {
            ForEach(pages.indices, id: \.self) { index in
                let chosen = index == current
                Button { select(index) } label: {
                    Group {
                        if let first = pages[index].first {
                            first.pageIcon(size: 11, weight: chosen ? .bold : .medium)
                        } else {
                            Image(systemName: "circle").font(.system(size: 10.5, weight: chosen ? .bold : .medium))
                        }
                    }
                        .foregroundStyle(.white.opacity(chosen || hovered == index ? 1 : 0.7))
                        .frame(width: tabWidth, height: NotchLayout.dotsHeight)
                        .background {
                            if chosen {
                                Capsule().fill(.white.opacity(0.17)).frame(width: 26, height: 17)
                                    .matchedGeometryEffect(id: "active-tab", in: activeTabIndicator)
                            }
                        }
                        // 회색 바탕까지 한 덩어리로 띄운다.
                        .modifier(TabLift(distance: hovered.map { abs($0 - index) }))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .onHover { inside in
                    if inside { hovered = index } else if hovered == index { hovered = nil }
                }
                .accessibilityLabel(title(for: index))
                .accessibilityValue("\(index + 1) / \(pages.count)")
                .accessibilityAddTraits(chosen ? [.isSelected] : [])
                .help(title(for: index))
            }
        }
        .animation(reduceMotion ? nil : Ease.out(0.25), value: current)
        .overlay(alignment: .trailing) {
            if let hovered, pages.indices.contains(hovered), labelWidth >= 42 {
                Text(verbatim: title(for: hovered))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .frame(width: labelWidth, alignment: .leading)
                    .offset(x: labelWidth + 7)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("위젯 페이지")
    }

    private func title(for index: Int) -> String {
        pages[index].map(\.title).joined(separator: " · ")
    }

}

/// 가리킨 탭이 떠오르고 이웃은 거리마다 0.45배로 따라 뜬다. 떠나면 튕기며 내려앉는다.
private struct TabLift: ViewModifier {
    let distance: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let lift = reduceMotion ? 0 : distance.map { pow(0.45, Double($0)) } ?? 0
        // 키우지는 않는다. 이미 그린 아이콘을 늘려 흐려진다.
        content.offset(y: -2.5 * lift)
            .animation(reduceMotion ? nil : (distance == nil ? Ease.bouncy(0.32) : Ease.out(0.32)), value: lift)
    }
}

extension WidgetID {
    @ViewBuilder
    func pageIcon(size: CGFloat, weight: Font.Weight = .semibold) -> some View {
        if self == .claude {
            ClaudeMark(size: size)
        } else if self == .gpt {
            GPTMark(size: size)
        } else {
            // 배터리 그림은 옆으로 길어 같은 크기면 제목에 붙고 탭 줄에서 혼자 커 보인다.
            Image(systemName: pageSymbol).font(.system(size: self == .battery ? size * 0.82 : size, weight: weight))
        }
    }

    private var pageSymbol: String {
        switch self {
        case .music: "music.note"
        case .battery: "battery.75percent"
        case .shelf: "tray"
        case .clipboard: "clipboard"
        case .weather: "cloud.sun"
        case .system: "cpu"
        case .storage: "internaldrive"
        case .claude: "asterisk"
        case .gemini: "sparkle"
        case .gpt: "hexagon"
        }
    }
}

/// 회전 위치를 보간한 다음 화면에서 가장 가까운 위치에 그려, 경계에서 중간 페이지가 화면을 가로지르지 않는다.
private struct CircularPageOffset: GeometryEffect {
    var turns: CGFloat
    let width: CGFloat
    let wraps: Bool
    let scale: CGFloat

    var animatableData: CGFloat {
        get { turns }
        set { turns = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let offset = wraps ? turns.remainder(dividingBy: 1) : turns
        return ProjectionTransform(CGAffineTransform(translationX: (offset * width).snapped(scale), y: 0))
    }
}

/// 몸통 높이를 따라 내려가는 탭 줄. 화소에 맞춰 옮겨 움직이는 동안에도 아이콘이 선명하다.
private struct PixelSnappedDrop: GeometryEffect {
    var y: CGFloat
    let scale: CGFloat

    var animatableData: CGFloat {
        get { y }
        set { y = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: y.snapped(scale)))
    }
}

private extension CGFloat {
    func snapped(_ scale: CGFloat) -> CGFloat { (self * scale).rounded() / Swift.max(scale, 1) }
}

/// 머리 줄 제목의 손쉬운 사용 이름.
private struct PageHeading: ViewModifier {
    let label: String
    func body(content: Content) -> some View {
        content.accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityAddTraits(.isHeader)
    }
}
