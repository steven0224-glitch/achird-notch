// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/ContentView.swift (GPL-3.0) — 열기·닫기 스프링
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Notch/NotchActivityRegions.swift (AGPL-3.0) — 크로스페이드 스프링
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Notch/NotchConfiguration.swift (AGPL-3.0) — 페이지 전환 스프링
// Adapted from wxtsky/CodeIsland @03c77e9 Sources/CodeIsland/NotchPanelView.swift (MIT) — hover easeOut 0.21 초
// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/ContentView.swift (GPL-3.0) — 날개 교체 비대칭 전환 값(383-391행)
import AchirdCore
import SwiftUI

/// 노치 검은 모양. 왼쪽·오른쪽 몸통 너비(날개가 비대칭일 수 있음)·높이·귀·아래 반경을 모두 `animatableData` 로 움직인다.
struct NotchMorphShape: Shape {
    var metrics: NotchShapeMetrics
    /// 거짓이면 윗변 없는 테두리(`NotchShapeGeometry.path`).
    var closed = true

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>,
                                       AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(AnimatablePair(metrics.left, metrics.right),
                           AnimatablePair(metrics.height, AnimatablePair(metrics.earRadius, metrics.bottomRadius)))
        }
        set {
            metrics = NotchShapeMetrics(left: newValue.first.first, right: newValue.first.second,
                                        height: newValue.second.first, earRadius: newValue.second.second.first,
                                        bottomRadius: newValue.second.second.second)
        }
    }

    func path(in rect: CGRect) -> Path { Path(NotchShapeGeometry.path(metrics, in: rect, closed: closed)) }
}

/// 내용물을 모양 진행도에 묶는다(`NotchReveal`). 진행도가 0 이면 내용물을 뷰에서 내린다(`keeps` 면 보이지 않게 둔다).
struct NotchRevealModifier: ViewModifier, Animatable {
    var progress: CGFloat
    let reduceMotion: Bool
    var keeps = false

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        if progress > 0.001 || keeps {
            let r = NotchReveal(progress: progress, reduceMotion: reduceMotion)
            content
                .scaleEffect(r.scale, anchor: .top)
                .blur(radius: r.blur)
                .opacity(r.opacity)
                // 접힌 채 warm 으로 뷰가 살아 있어도 안 보이면 VoiceOver 에서 숨긴다.
                .accessibilityHidden(progress <= 0.001)
                // 뷰를 올릴 때 붙는 기본 페이드가 위 불투명도와 겹쳐 늦게 보이지 않게 한다.
                .transition(.identity)
        }
    }
}

/// 날개의 작은 그림이 커지며 펼친 카드의 자리로 가고, 닫으면 작아지며 날개로 돌아온다(2026-12-29 사용자 요청).
/// 가는 동안 양 끝의 그림은 `artFlight` 를 보고 숨고, 여기서 한 장만 그린다. 도착하면 같은 자리의 제 그림으로 바뀐다.
struct ArtFlight: ViewModifier, Animatable {
    enum Phase { case small, flying, large }
    nonisolated static let page = "notchPage"

    var progress: CGFloat
    let hero: NotchHero?
    let notch: CGSize

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        // 0.002 는 큰 그림에서 0.5pt 아래라 바뀌는 순간이 보이지 않는다.
        let phase: Phase = progress < 0.002 ? .small : abs(progress - 1) < 0.002 ? .large : .flying
        content
            .environment(\.artFlight, hero == nil ? nil : phase)
            .overlay(alignment: .top) {
                if phase == .flying, let hero, let large = hero.expandedRect {
                    let small = CGRect(x: -notch.width / 2 - NotchLayout.wingInnerPadding - hero.smallSize,
                                       y: (notch.height - hero.smallSize) / 2, width: hero.smallSize, height: hero.smallSize)
                    let size = small.width + (large.width - small.width) * progress
                    hero.makeView(size)
                        .offset(x: small.midX + (large.midX - small.midX) * progress,
                                y: small.minY + (large.minY - small.minY) * progress)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        // 프레임마다 자리를 직접 준다. 애니메이션이 또 걸리면 몸통보다 뒤처진다.
                        .transaction { $0.animation = nil }
                        // 가는 도중 쪽을 넘기거나 알림이 날개를 차지하면 사라진다. 한 프레임에 없어지지 않게 짧게 옅어진다.
                        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.12))))
                }
            }
    }
}

/// 노치 전환 곡선.
enum NotchMotion {
    static let open = Animation.spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)
    /// 답하자마자 비켜나게 boringNotch 0.45 보다 짧게 둔다(2026-12-22).
    static let close = Animation.spring(response: 0.34, dampingFraction: 1.0, blendDuration: 0)
    /// 닫힐 때 날개 내용이 나타나는 곡선. 몸통이 줄어드는 것을 기다리지 않는다(2026-12-29 사용자 지시).
    static let wingsIn = Animation.easeOut(duration: 0.14)
    static let crossfade = Animation.spring(response: 0.3, dampingFraction: 1)
    static let page = Animation.spring(response: 0.4, dampingFraction: 0.95)
    /// 포인터 진입·이탈(그림자 진하기·prehover 폭). CodeIsland prehover 0.21 초(NotchPanelView.swift:24).
    static let hover = Animation.easeOut(duration: 0.21)
    /// 동작 줄이기: 크기는 즉시 바꾸고 내용만 짧게 바꾼다.
    static let reducedFade = Animation.easeInOut(duration: 0.2)
    /// 위성 거품이 나타나고 사라지고 자리를 옮기고 폭이 바뀌는 곡선. 모양 전환과 맞물리지 않게 조금 느긋하다.
    static let bubble = Animation.spring(response: 0.48, dampingFraction: 0.8, blendDuration: 0)
    /// 거품 카드가 거품에서 펼쳐지는 곡선과, 제자리에서 옅어지며 사라지는 곡선(macOS 메뉴처럼).
    static let cardInDuration: TimeInterval = 0.36
    static let cardInBounce: CGFloat = 0.18
    static let cardOut = Animation.linear(duration: 0.14)

    /// 날개 내용 교체: 들어오는 쪽은 느리고 약하게(scale 0.965, spring 0.34/0.88), 나가는 쪽은 빠르고 크게(scale 0.92, smooth 0.22).
    /// 동작 줄이기면 페이드만.
    static func wingSwap(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return AnyTransition.opacity.animation(reducedFade) }
        return .asymmetric(
            insertion: AnyTransition.opacity.combined(with: .scale(scale: 0.965))
                .animation(.spring(response: 0.34, dampingFraction: 0.88)),
            removal: AnyTransition.opacity.combined(with: .scale(scale: 0.92)).animation(.smooth(duration: 0.22)))
    }

    /// 모양 곡선: 큰 상태로 가면 열기, 아니면 닫기.
    static func shape(to state: NotchState, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : (state.isLarge ? open : close)
    }

    static func content(to state: NotchState, reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedFade : (state.isLarge ? open : close)
    }

    static func wings(to state: NotchState, reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedFade : (state.isLarge ? open : wingsIn)
    }
}
