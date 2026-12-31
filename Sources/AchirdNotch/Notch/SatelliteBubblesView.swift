// cshariq/Sapphire @45341a6 Sapphire/Notch/NotchSatellites.swift (AGPL-3.0) 의 위성 거품 생각만 참고했다(값은 사용자 데모 B, 코드 새로 씀).
import AchirdCore
import SwiftUI

/// 노치 왼쪽 위성 거품 하나: 활동(종류 = 순서·전환의 기준, 도움말 글자의 근거)과 출처가 그린 거품(`ActivitySource.makeSatelliteView`).
struct SatelliteBubble {
    let activity: LiveActivity
    let view: AnyView
    var waitingLabelWidth: CGFloat?
    /// 올렸을 때 글자 도움말 대신 띄울 카드(Claude·Gemini).
    var card: AnyView? = nil
    /// 사용자의 답을 기다린다. 메뉴를 덮더라도 숨기지 않는다.
    var needsAnswer = false
    /// 이름이 보이는 세션을 위성에서 지울 수 있다(노치가 답을 쥐고 있는 승인·질문은 못 지운다).
    var closable = false
    /// 포인터가 올라와 ✕ 를 내놓았다(컨트롤러가 켜고 끈다).
    var showsClose = false

    var kind: ActivityKind { activity.kind }
    var width: CGFloat { (waitingLabelWidth ?? SatelliteLayout.diameter) + (showsClose ? SatelliteLayout.closeWidth : 0) }
}

/// 거품 한 개: 지름 26 검은 원 가운데 13 pt 아이콘. 손쉬운 사용 이름은 도움말과 같은 글자(`SatelliteTooltip.text`).
/// 도움말은 AppKit `.help` 가 아니라 `SatelliteTooltipView` 가 그린다(앱이 비활성이면 `.help` 가 뜨지 않았다).
struct SatelliteBubbleView: View {
    let symbol: String
    let color: Color
    /// 넓은 기호(잔·카메라)는 작게 줘 Claude·Gemini 마크보다 무거워 보이지 않게 한다.
    var symbolSize: CGFloat = SatelliteLayout.iconSize
    let label: String
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: symbolSize, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: SatelliteLayout.diameter, height: SatelliteLayout.diameter)
            .background(Circle().fill(.white.opacity(hovering ? 0.12 : 0)))
            .background(Circle().fill(.black))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }
}

/// idle·접힘에서 노치 왼쪽에 거품을 세운다. 펼침·드롭 존에서는 숨긴다(펼친 모양과 겹치지 않게).
/// 자리는 지금 몸통 왼쪽 끝(`SatelliteLayout`)이라 날개 폭이 바뀌면 루트의 모양 곡선을 타고 함께 움직인다.
/// 노치 옆 거품은 물방울처럼 떨어져 나오고 사라질 때는 노치로 흡수된다(`BubbleEmerge`). 동작 줄이기에서는 바로 바뀐다.
/// 클릭·포인터 판정은 컨트롤러가 같은 자리(`SatelliteLayout.rects`)로 한다.
struct SatelliteBubblesView: View {
    let model: NotchViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let bubbles = model.state.isLarge ? [] : model.satellites
        let left = model.metrics(for: model.state).left
        let gaps = NotchViewModel.gaps(bubbles)
        let bottomRadius = model.metrics(for: model.state).bottomRadius
        // 패널은 노치 가운데에 대칭이라 왼쪽 절반의 오른쪽 끝이 노치 가운데다. 거품 줄은 거기서 몸통만큼 왼쪽에 붙고, 간격은 거품마다 뒤에 단다.
        // offset 이 아니라 배치로 자리를 잡아 커지는 전환이 거품 제 가운데를 기준으로 한다.
        HStack(spacing: 0) {
            Color.clear.overlay(alignment: .trailing) {
                HStack(spacing: 0) {
                    ForEach(Array(bubbles.enumerated().reversed()), id: \.element.kind) { i, bubble in
                        bubble.view.modifier(BubbleWidth(width: bubble.width))
                            .overlay(alignment: .leading) {
                                if bubble.showsClose {
                                    BubbleCloseMark().transition(reduceMotion ? .identity : .scale(scale: 0.5).combined(with: .opacity))
                                }
                            }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { model.openFromAccessibility?(bubble) }
                            .accessibilityAction(named: "1시간 숨기기") { model.hideFromAccessibility?(bubble.kind) }
                            .accessibilityActions { if bubble.closable { Button("위성에서 삭제") { model.closeFromAccessibility?() } } }
                            .padding(.trailing, gaps[i])
                            .transition(emerge(i, bubbles, gaps, bottomRadius: bottomRadius))
                            // 겹친 둘 중 답을 기다리는 쪽이 앞, 같으면 노치 쪽이 앞.
                            .zIndex(bubble.needsAnswer ? 100 : Double(bubbles.count - i))
                    }
                }
                .padding(.trailing, left)
            }
            Color.clear
        }
        .frame(height: model.notchSize.height)
        // 펼칠 때는 몸통에 덮이기 전에 사라지고, 접을 때는 몸통이 줄어든 뒤에 나온다. 안쪽 곡선이 이긴다.
        .animation(reduceMotion ? nil : model.state.isLarge ? .easeOut(duration: 0.1) : NotchMotion.bubble.delay(0.15), value: model.state.isLarge)
        .animation(reduceMotion ? nil : NotchMotion.bubble, value: bubbles.map(\.kind))
        .animation(reduceMotion ? nil : NotchMotion.bubble, value: bubbles.map(\.width))
    }

    private func emerge(_ i: Int, _ bubbles: [SatelliteBubble], _ gaps: [CGFloat], bottomRadius: CGFloat) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let width = bubbles[i].width
        let origin: BubbleEmerge.Origin = i == 0 ? .notch(bottomRadius: bottomRadius)
            : gaps[i] < 0 ? .neighbor((width + bubbles[i - 1].width) / 2 + gaps[i]) : .place
        func at(_ progress: CGFloat) -> BubbleEmerge {
            BubbleEmerge(progress: progress, origin: origin, width: width, gap: gaps[i], notchHeight: model.notchSize.height)
        }
        return .modifier(active: at(0), identity: at(1))
    }
}

/// 이름 캡슐 왼쪽 끝의 ✕. 누름은 컨트롤러가 같은 자리(`SatelliteLayout.closeHitWidth`)로 받는다.
private struct BubbleCloseMark: View {
    @State private var hovering = false

    var body: some View {
        Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(.white.opacity(hovering ? 1 : 0.7))
            .frame(width: 18, height: 18)
            .background(Circle().fill(.white.opacity(hovering ? 0.24 : 0.12)))
            .frame(width: SatelliteLayout.closeHitWidth, height: SatelliteLayout.diameter)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .accessibilityHidden(true)
    }
}

/// 거품 폭을 프레임마다 직접 배치한다. 그냥 `frame` 을 쓰면 안쪽 조각마다 따로 보간돼, 원이 이름 캡슐로 늘어날 때 글자와 테두리가 어긋난다.
private struct BubbleWidth: ViewModifier, Animatable {
    var width: CGFloat

    nonisolated var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    func body(content: Content) -> some View { content.frame(width: max(width, 0), height: SatelliteLayout.diameter) }
}

/// 포인터 아래 거품의 도움말: 그 거품 가운데 아래, 노치 높이 줄 밑에 작은 검은 캡슐 글자(Claude·Gemini 는 상태 카드). 컨트롤러가 머문 시간을 재 `model.satelliteTooltip` 을 켠다.
/// 그리기 전용이라 클릭을 받지 않는다(컨트롤러의 클릭 통과 판정에도 넣지 않는다). 나타날 때만 짧게 페이드, 사라질 때와 동작 줄이기에서는 바로.
/// 펼침·드롭 존에서는 거품과 함께 숨는다.
struct SatelliteTooltipView: View {
    let model: NotchViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let bubbles = model.state.isLarge ? [] : model.satellites
        let index = model.satelliteTooltip.flatMap { kind in bubbles.firstIndex { $0.kind == kind } }
        let left = model.metrics(for: model.state).left
        let frames = SatelliteLayout.rects(widths: bubbles.map(\.width), gaps: NotchViewModel.gaps(bubbles), shapeLeft: left, notchRect: .zero)
        TooltipPlacement(distance: index.map { -frames[$0].midX } ?? 0,
                         top: model.notchSize.height + SatelliteTooltip.gap) {
            if let index {
                Group {
                    if let card = bubbles[index].card { UnfoldingCard(card: card, unfolds: !model.tooltipFollows) } else { label(bubbles[index].activity) }
                }
                    .id(bubbles[index].kind)
                    .transition(bubbles[index].card == nil || reduceMotion ? .opacity.animation(reduceMotion ? nil : .easeOut(duration: SatelliteTooltip.fadeIn))
                        : .asymmetric(insertion: .identity, // 펼쳐지는 움직임은 카드가 직접 한다.
                                      removal: .scale(scale: 0.96, anchor: .top).combined(with: .opacity).animation(NotchMotion.cardOut)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true) // 거품 자체의 손쉬운 사용 이름이 같은 글자다.
        .animation(reduceMotion || model.satelliteTooltip == nil ? nil : .easeOut(duration: SatelliteTooltip.fadeIn),
                   value: model.satelliteTooltip)
    }

    /// 잠자기 방지는 남은 분이 바뀌는 순간마다 다시 그린다(떠 있는 동안 분이 넘어가도 맞다).
    @ViewBuilder private func label(_ activity: LiveActivity) -> some View {
        if let end = activity.expiresAt {
            KeepAwakeMinutes(end: end) { capsule(activity, now: $0) }
        } else {
            capsule(activity, now: .now)
        }
    }

    private func capsule(_ activity: LiveActivity, now: Date) -> some View {
        Text(SatelliteTooltip.text(for: activity, now: now) ?? "")
            .font(.system(size: SatelliteTooltip.fontSize, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, SatelliteTooltip.horizontalPadding)
            .padding(.vertical, SatelliteTooltip.verticalPadding)
            .background(Capsule().fill(.black))
    }
}

/// 도움말 하나를 거품 가운데(패널 가운데 = 노치 가운데에서 왼쪽으로 `distance`) 아래 `top` 에 둔다.
/// 맨 바깥 거품 + 긴 날개에서는 가운데 맞춤이 패널 왼쪽 끝을 넘으므로 안으로 민다(잘리지 않게).
private struct TooltipPlacement: Layout {
    let distance: CGFloat
    let top: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            let x = max(bounds.minX, bounds.midX - distance - size.width / 2)
            view.place(at: CGPoint(x: x, y: bounds.minY + top), proposal: ProposedViewSize(size))
        }
    }
}
