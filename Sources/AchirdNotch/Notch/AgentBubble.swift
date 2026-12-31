import AchirdCore
import SwiftUI

/// Claude·Gemini 거품이 함께 쓰는 원: 26 pt 검은 원에 마크(13 pt), 가장 급한 상태 색 테두리, 아래쪽에 세션마다 점 하나(다섯부터 숫자).
/// 답 기다림 = `attention` 깜빡임, 작업 중 = `working` 회전, 오류 = 빨강, 끝남 = 초록. 끝난 순간에는 초록 고리가 한 번 퍼지고 마크가 잠깐 체크로 바뀐다.
/// 동작 줄이기에서는 멈춘 테두리와 체크만.
struct AgentBubbleView<Mark: View>: View {
    let state: AgentBubbleState
    let finishedAt: Date?
    let attention: Color
    let working: Color
    /// 한도가 1시간 안에 바닥날 것 같다: 위쪽 모서리에 빨간 느낌표.
    let limitWarning: Bool
    /// 느낌표 자리. 겹친 거품에서는 서로 가리지 않는 바깥쪽.
    var warningEdge: HorizontalAlignment = .trailing
    let label: String
    @ViewBuilder let mark: Mark
    @State private var hovering = false
    @State private var celebrating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 레티나 화소에 딱 맞는 두께. 1.75 면 안쪽 가장자리가 반 화소에 걸려 흐렸다.
    private static var ringWidth: CGFloat { 2 }
    /// 테두리 선 가운데 반지름(원 끝에서 1.5 안쪽 + 선 절반).
    private static var ringRadius: CGFloat { SatelliteLayout.diameter / 2 - 2.5 }

    var body: some View {
        ZStack {
            Circle().fill(.black)
            Circle().fill(.white.opacity(hovering ? 0.12 : 0))
            // 도는 테두리의 빈틈이 겹친 자리에 와도 두 원이 한 덩어리로 보이지 않게 옅은 바탕 고리를 늘 깐다(타이머와 같다).
            if ringKey != nil { Circle().strokeBorder(.white.opacity(0.14), lineWidth: Self.ringWidth).padding(1.5) }
            ring.id("\(ringKey)-\(reduceMotion)").padding(1.5)
            if celebrating {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.green)
                    .transition(reduceMotion ? .identity : .scale(scale: 0.4).combined(with: .opacity))
                if !reduceMotion { FinishRipple() }
            } else {
                mark
                    // 숫자가 마크 아래를 덮지 않게 조금 작게, 위로.
                    .scaleEffect(showsCount ? 0.82 : 1).offset(y: showsCount ? -1.5 : 0)
                    .transition(reduceMotion ? .identity : .scale(scale: 0.6).combined(with: .opacity))
            }
            sessions
        }
        .frame(width: SatelliteLayout.diameter, height: SatelliteLayout.diameter)
        .overlay(alignment: Alignment(horizontal: warningEdge, vertical: .top)) {
            if limitWarning { warning.transition(pop()) }
        }
        // 올렸을 때 키우지 않는다. 이미 그린 그림을 늘려 글자와 아이콘이 뭉개진다.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
        .animation(change, value: celebrating)
        .animation(change, value: state.dots)
        .animation(change, value: limitWarning)
        .contentShape(Circle())
        .onHover { hovering = $0 }
        .task(id: finishedAt) {
            // 지금 막 끝난 것만. 거품이 다시 그려질 때 지난 끝남을 되풀이하지 않는다.
            let left = finishedAt.map { $0.timeIntervalSinceNow + AgentBubbleState.finishFor } ?? 0
            celebrating = left > 0
            guard left > 0, (try? await Task.sleep(for: .seconds(left))) != nil else { return }
            celebrating = false
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    /// 점·숫자·테두리·느낌표가 바뀔 때.
    private var change: Animation? { reduceMotion ? nil : Ease.spring(0.35) }
    /// 제자리에서 커진다. `offset` 으로 옮긴 것은 그 자리를 기준점으로 줘야 원 가운데서 튀어나오지 않는다.
    private func pop(_ anchor: UnitPoint = .center) -> AnyTransition {
        reduceMotion ? .identity : .scale(scale: 0.3, anchor: anchor).combined(with: .opacity)
    }
    private var showsCount: Bool { state.dots.count > AgentBubbleState.maxDots }
    private var ringKey: AgentDot? { celebrating && state.urgent != .attention ? .done : state.urgent }

    @ViewBuilder private var ring: some View {
        switch ringKey {
        case .attention: AnimatedRing(color: attention, lineWidth: Self.ringWidth, motion: .blink(minOpacity: 0.7), animated: !reduceMotion)
        case .working: AnimatedRing(color: working, lineWidth: Self.ringWidth, motion: .spin, animated: !reduceMotion)
        case .failed: Circle().strokeBorder(.red, lineWidth: Self.ringWidth)
        case .done: Circle().strokeBorder(.green, lineWidth: Self.ringWidth)
        case nil: EmptyView()
        }
    }

    /// 세션이 하나면 테두리만으로 충분하다.
    @ViewBuilder private var sessions: some View {
        if showsCount {
            Text("\(state.dots.count)")
                .contentTransition(.numericText(value: Double(state.dots.count)))
                .font(.system(size: 7.5, weight: .bold)).monospacedDigit()
                .foregroundStyle(.black)
                .padding(.horizontal, 3)
                .frame(minWidth: 10, minHeight: 9)
                .background(Capsule().fill(color(state.dots[0])))
                .background(Capsule().fill(.black).padding(-1.2))
                .offset(y: Self.ringRadius)
                .transition(pop(UnitPoint(x: 0.5, y: 0.5 + Self.ringRadius / 9)))
        } else if state.dots.count > 1 {
            ForEach(Array(state.dots.enumerated()), id: \.offset) { i, dot in
                // 아래 가운데를 중심으로 테두리를 따라 왼쪽부터.
                let angle = (Double(state.dots.count - 1) / 2 - Double(i)) * 30 + 90
                let x = Self.ringRadius * cos(angle * .pi / 180), y = Self.ringRadius * sin(angle * .pi / 180)
                Circle().fill(color(dot)).frame(width: 4, height: 4)
                    .background(Circle().fill(.black).padding(-1.2))
                    .offset(x: x, y: y)
                    .transition(pop(UnitPoint(x: 0.5 + x / 4, y: 0.5 + y / 4)))
            }
        }
    }

    private var warning: some View {
        Image(systemName: "exclamationmark").font(.system(size: 7, weight: .black)).foregroundStyle(.white)
            .frame(width: 10, height: 10)
            .background(Circle().fill(.red))
            .background(Circle().fill(.black).padding(-1.2))
            .offset(x: warningEdge == .trailing ? 1 : -1, y: -1)
    }

    private func color(_ dot: AgentDot) -> Color {
        switch dot {
        case .attention: attention
        case .working: working
        case .failed: .red
        case .done: .green
        }
    }
}

/// 끝남 신호: 거품 테두리에서 초록 고리가 한 번 퍼지며 사라진다.
private struct FinishRipple: View {
    @State private var spread = false

    var body: some View {
        Circle().stroke(.green, lineWidth: 1.5)
            .scaleEffect(spread ? 1.55 : 0.9)
            .opacity(spread ? 0 : 0.9)
            .onAppear { withAnimation(Ease.out(0.8)) { spread = true } }
            .allowsHitTesting(false)
    }
}

// MARK: - 상태 카드

struct AgentCardSession: Identifiable {
    let id: String
    let title: String
    let status: (text: String, color: Color)
    /// 사용자가 손을 써야 한다(답 기다림·오류).
    let needsYou: Bool
    var workingSince: Date?
}

/// 거품에 포인터를 올리면 뜨는 카드: 세션 이름과 상태, 5시간·주간 한도와 초기화 시각. 노치를 펼치지 않고 보기만 한다.
/// 바탕은 펼친 노치와 같다(유리 또는 검정). 2026-12-28 사용자 선택.
struct AgentStatusCard<Mark: View>: View {
    let name: String
    let sessions: [AgentCardSession]
    let limits: [LimitRow]
    @ViewBuilder let mark: Mark
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.notchGlass) private var glass

    private var shownSessions: Int { 4 }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                mark
                Text(name).font(.system(size: 11, weight: .semibold))
                Spacer()
                if !sessions.isEmpty {
                    Text("세션 \(sessions.count)개").font(.system(size: 10)).monospacedDigit().foregroundStyle(.notchTertiary)
                }
            }
            if !sessions.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(sessions.prefix(shownSessions)) { session in
                        HStack(spacing: 8) {
                            Text(verbatim: session.title).fontWeight(.medium).lineLimit(1)
                            Spacer(minLength: 0)
                            if let since = session.workingSince { WorkTimeText(since: since) }
                            StatusChip(label: session.status.text, base: session.status.color, needsYou: session.needsYou)
                        }
                        .transition(row)
                    }
                    if sessions.count > shownSessions {
                        Text("외 \(sessions.count - shownSessions)개").font(.system(size: 10)).foregroundStyle(.notchTertiary)
                            .transition(row)
                    }
                }
            }
            if !limits.isEmpty {
                Rectangle().fill(.white.opacity(0.12)).frame(height: 0.5)
                // 남은 시간을 분 단위로 다시 센다.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    VStack(spacing: 8) { ForEach(limits, id: \.kind) { limit($0, now: context.date) } }
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.white)
        .padding(12)
        .frame(width: UnfoldingCard.width, alignment: .leading)
        .background { surface }
        // 떠 있는 동안 세션이 늘고 줄거나 상태가 바뀌면 카드가 바탕까지 함께 커지고 줄어든다.
        .animation(reduceMotion ? nil : Ease.out(0.3), value: sessions.map { $0.id + $0.status.text })
    }

    @ViewBuilder private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
        if glass, #available(macOS 26, *) {
            ZStack {
                // 유리는 같은 창에 그린 것도 비추므로 그림자는 안쪽을 뚫어 둘레만 남긴다.
                shape.fill(.black).shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                    .overlay { shape.fill(.black).blendMode(.destinationOut) }
                    .compositingGroup()
                Color.clear.glassEffect(.regular, in: shape)
                shape.fill(.black.opacity(0.74))
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.1), .white.opacity(0.32)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
            }
        } else {
            shape.fill(.black).overlay { shape.strokeBorder(NotchTheme.notchEdgeStroke, lineWidth: 0.5) }
        }
    }

    /// 새 줄은 자리가 벌어진 뒤에 나타난다. 바로 나타나면 아직 내려가지 않은 한도 막대와 겹친다.
    private var row: AnyTransition {
        reduceMotion ? .identity : .asymmetric(insertion: .opacity.animation(Ease.out(0.2).delay(0.12)), removal: .opacity.animation(Ease.out(0.08)))
    }

    private func limit(_ row: LimitRow, now: Date) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(row.label).font(.system(size: 10, weight: .medium)).fixedSize()
                if let reset = ClaudeLimitsView.shortReset(row, now: now) {
                    let short = Text(reset.text).foregroundStyle(reset.urgent ? AnyShapeStyle(.orange) : AnyShapeStyle(.notchTertiary))
                    ViewThatFits(in: .horizontal) {
                        if let more = reset.more { short + Text(more).foregroundStyle(.notchTertiary) }
                        short
                    }
                    .font(.system(size: 9.5)).lineLimit(1).layoutPriority(1)
                }
                Spacer(minLength: 0)
                Text("\(Int(row.percent.rounded()))%").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().fixedSize()
            }
            ClaudeBar(percent: row.percent)
        }
        .opacity(row.isStale ? 0.55 : 1)
    }
}

/// 떠 있는 동안에도 세션과 한도가 바뀌면 따라 바뀐다.
struct ClaudeStatusCard: View {
    let center: ClaudeCenter

    var body: some View {
        AgentStatusCard(name: "Claude Code", sessions: center.rows.compactMap { row in
            let status = center.bubbleStatus(row)
            return status.bubbleDot.map {
                AgentCardSession(id: row.id, title: row.title, status: ClaudeChip.style(status), needsYou: $0.dot == .attention || $0.dot == .failed,
                                 workingSince: row.workingSince)
            }
        }, limits: center.limits) { ClaudeMark(size: 11).foregroundStyle(ClaudeBubbleView.orange) }
    }
}

struct GeminiStatusCard: View {
    let center: GeminiCenter

    var body: some View {
        AgentStatusCard(name: center.brand.name, sessions: center.rows.compactMap { row in
            row.status.bubbleDot.map {
                AgentCardSession(id: row.id, title: row.title, status: GeminiChip.style(row.status, center.brand), needsYou: $0.dot == .attention || $0.dot == .failed,
                                 workingSince: row.workingSince)
            }
        }, limits: center.limits) {
            center.brand.mark(size: 11).foregroundStyle(center.brand.accent)
        }
    }
}
