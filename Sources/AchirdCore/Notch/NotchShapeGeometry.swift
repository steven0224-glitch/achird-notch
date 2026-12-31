// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Notch/NotchShape.swift (GPL-3.0)
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Notch/CustomNotchShape.swift (AGPL-3.0)
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Notch/NotchWidgetPlane.swift (AGPL-3.0) — NotchReveal
// Adapted from jonnyoo/glance @b97f521 glance/NotchOverlay/NotchOverlayView.swift, NotchGeometry.swift (MIT) — 그림자 값·여백
// Adapted from wxtsky/CodeIsland @03c77e9 Sources/CodeIsland/NotchPanelView.swift (MIT) — prehover 폭
import CoreGraphics

/// 노치 검은 모양의 수치. 몸통(`width`×`height`)은 상태별 영역과 같고, 귀는 몸통 위쪽 양옆 바깥으로 휜다.
/// 몸통은 노치 가운데에서 왼쪽으로 `left`, 오른쪽으로 `right` 만큼 나간다(날개는 좌우 따로 맞추므로 다를 수 있다).
public struct NotchShapeMetrics: Hashable, Sendable {
    public var left: CGFloat
    public var right: CGFloat
    public var height: CGFloat
    /// 위쪽 오목 모서리("귀") 반경. 몸통 바깥으로 이만큼 나간다.
    public var earRadius: CGFloat
    /// 아래 연속 모서리 반경.
    public var bottomRadius: CGFloat

    public var width: CGFloat { left + right }

    public init(left: CGFloat, right: CGFloat, height: CGFloat, earRadius: CGFloat, bottomRadius: CGFloat) {
        self.left = left
        self.right = right
        self.height = height
        self.earRadius = earRadius
        self.bottomRadius = bottomRadius
    }

    /// 좌우 대칭 몸통.
    public init(width: CGFloat, height: CGFloat, earRadius: CGFloat, bottomRadius: CGFloat) {
        self.init(left: width / 2, right: width / 2, height: height, earRadius: earRadius, bottomRadius: bottomRadius)
    }

    /// 상태별 목표 모양. idle 은 귀가 없어 하드웨어 노치와 똑같이 보인다.
    public static func target(for state: NotchState, notch: CGSize, collapsed: CGSize,
                              expanded: CGSize) -> NotchShapeMetrics {
        typealias G = NotchShapeGeometry
        switch state {
        case .idle:
            return .init(width: notch.width, height: notch.height,
                         earRadius: G.idleEarRadius, bottomRadius: G.smallBottomRadius)
        case .collapsed:
            return .init(width: collapsed.width, height: collapsed.height,
                         earRadius: G.collapsedEarRadius, bottomRadius: G.smallBottomRadius)
        case .expanded, .dropZone:
            return .init(width: expanded.width, height: expanded.height,
                         earRadius: G.largeEarRadius, bottomRadius: G.largeBottomRadius)
        }
    }

    /// 상태별 목표 모양. 접힘은 날개를 좌우 따로 붙이고(곡 변경 띠면 띠만큼 아래로 길게), 큰 상태(펼친 페이지·드롭 존)는 `large` 크기로 대칭.
    /// `prehover`(클릭 모드에서 포인터가 위에 있음)면 작은 상태(idle·접힘) 몸통을 양옆으로 조금 넓힌다.
    public static func target(for state: NotchState, notch: CGSize, wings: NotchWingWidths,
                              large: CGSize, prehover: Bool = false) -> NotchShapeMetrics {
        typealias G = NotchShapeGeometry
        let bump = prehover ? G.prehoverGrowth / 2 : 0
        switch state {
        case .idle:
            return .init(left: notch.width / 2 + bump, right: notch.width / 2 + bump, height: notch.height,
                         earRadius: G.idleEarRadius, bottomRadius: G.smallBottomRadius)
        case .collapsed(let kind):
            return .init(left: notch.width / 2 + wings.left + bump, right: notch.width / 2 + wings.right + bump,
                         height: NotchLayout.collapsedHeight(notch: notch, activity: kind),
                         earRadius: G.collapsedEarRadius, bottomRadius: G.smallBottomRadius)
        case .expanded, .dropZone:
            return .init(width: large.width, height: large.height,
                         earRadius: G.largeEarRadius, bottomRadius: G.largeBottomRadius)
        }
    }

    /// 그릴 수 있게 자른 값: 음수·비유한 값은 0(좌우 따로), 귀 ≤ 높이/2, 아래 모서리 길이 ≤ min(폭/2, 높이 − 귀).
    public var clamped: NotchShapeMetrics {
        func safe(_ v: CGFloat) -> CGFloat { v.isFinite ? max(0, v) : 0 }
        let l = safe(left), r = safe(right), h = safe(height)
        let ear = min(safe(earRadius), h / 2)
        let bottom = min(safe(bottomRadius), min((l + r) / 2, h - ear) / NotchShapeGeometry.continuousCornerExtent)
        return .init(left: l, right: r, height: h, earRadius: ear, bottomRadius: bottom)
    }
}

public enum NotchShapeGeometry {
    /// `canvas` 위쪽 가운데(노치 가운데)에 붙인 노치 경로(y 는 아래로 증가, SwiftUI 좌표). 몸통 크기가 0 이하이거나 유한하지 않으면 빈 경로.
    /// `closed` 가 거짓이면 화면 위 끝에 붙는 윗변을 뺀 테두리(왼쪽 귀 → 아래 → 오른쪽 귀)만 준다.
    public static func path(_ metrics: NotchShapeMetrics, in canvas: CGRect, closed: Bool = true) -> CGPath {
        let path = CGMutablePath()
        guard metrics.left.isFinite, metrics.right.isFinite, metrics.height.isFinite, metrics.width > 0,
              metrics.height > 0, canvas.midX.isFinite, canvas.minY.isFinite else { return path }
        let m = metrics.clamped
        guard m.width > 0 else { return path }
        let left = canvas.midX - m.left, right = canvas.midX + m.right
        let top = canvas.minY, bottom = top + m.height
        let e = m.earRadius, r = m.bottomRadius, k = continuousCornerExtent

        path.move(to: CGPoint(x: left - e, y: top))
        path.addQuadCurve(to: CGPoint(x: left, y: top + e), control: CGPoint(x: left, y: top))
        path.addLine(to: CGPoint(x: left, y: bottom - r * k))
        addContinuousCorner(path, corner: CGPoint(x: left, y: bottom), incoming: CGVector(dx: 0, dy: -1),
                            outgoing: CGVector(dx: 1, dy: 0), radius: r)
        path.addLine(to: CGPoint(x: right - r * k, y: bottom))
        addContinuousCorner(path, corner: CGPoint(x: right, y: bottom), incoming: CGVector(dx: -1, dy: 0),
                            outgoing: CGVector(dx: 0, dy: -1), radius: r)
        path.addLine(to: CGPoint(x: right, y: top + e))
        path.addQuadCurve(to: CGPoint(x: right + e, y: top), control: CGPoint(x: right, y: top))
        if closed { path.closeSubpath() }
        return path
    }

    /// 그림자 불투명도: 큰 상태(펼침·드롭 존)만, 포인터가 안에 있으면 진하게. 접힘·idle 은 0(하드웨어 노치 둘레에 후광이 생기지 않게).
    public static func shadowOpacity(for state: NotchState, hovering: Bool) -> Double {
        state.isLarge ? (hovering ? hoverShadowOpacity : largeShadowOpacity) : 0
    }

    /// Apple 연속 모서리. 현재 점(모서리에서 `incoming` 쪽으로 반경 × 계수)에서 `outgoing` 쪽 같은 거리까지.
    private static func addContinuousCorner(_ path: CGMutablePath, corner: CGPoint, incoming a: CGVector,
                                            outgoing b: CGVector, radius r: CGFloat) {
        func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            CGPoint(x: corner.x + (a.dx * u + b.dx * v) * r, y: corner.y + (a.dy * u + b.dy * v) * r)
        }
        path.addCurve(to: point(0.63149399, 0.07491139), control1: point(1.08849296, 0),
                      control2: point(0.86840694, 0))
        path.addCurve(to: point(0.07491139, 0.63149399), control1: point(0.37282383, 0.16905956),
                      control2: point(0.16905956, 0.37282383))
        path.addCurve(to: point(0, continuousCornerExtent), control1: point(0, 0.86840694),
                      control2: point(0, 1.08849296))
    }
}

/// 모양 진행도(0 = 이 내용물이 안 보이는 모양, 1 = 이 내용물의 모양)에 묶은 내용물 모습.
/// 진행도는 모양과 같은 스프링으로 움직이므로 열리다 닫혀도 같은 곡선을 거꾸로 밟는다.
public struct NotchReveal: Equatable, Sendable {
    public var opacity: Double
    public var blur: CGFloat
    /// 위 가운데 기준 배율.
    public var scale: CGFloat

    public init(opacity: Double, blur: CGFloat, scale: CGFloat) {
        self.opacity = opacity
        self.blur = blur
        self.scale = scale
    }

    /// 동작 줄이기면 블러·축소 없이 불투명도만.
    public init(progress: CGFloat, reduceMotion: Bool) {
        typealias G = NotchShapeGeometry
        let p = progress.isFinite ? progress : 0
        if reduceMotion {
            self.init(opacity: Double(min(max(p, 0), 1)), blur: 0, scale: 1)
            return
        }
        self.init(opacity: Double(Self.smoothstep(G.revealFadeStart, G.revealFadeEnd, p)),
                  blur: G.revealMaxBlur * (1 - Self.smoothstep(G.revealBlurStart, 1, p)),
                  scale: G.revealMinScale + (1 - G.revealMinScale) * Self.smoothstep(0, 1, p))
    }

    private static func smoothstep(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

// MARK: - 값

extension NotchShapeGeometry {
    /// Apple 연속 모서리의 길이 계수(Sapphire CustomNotchShape.swift:322).
    public static let continuousCornerExtent: CGFloat = 1.52866483
    /// 귀 반경: idle 0(하드웨어 노치와 같게), 접힘 6 · 펼침 19(boringNotch sizing/matters.swift:18).
    public static let idleEarRadius: CGFloat = 0
    public static let collapsedEarRadius: CGFloat = 6
    public static let largeEarRadius: CGFloat = 19
    /// 아래 반경: 접힘 10(Task 4 에서 하드웨어 노치와 맞춤), 펼침 24(boringNotch·Sapphire 공통).
    public static let smallBottomRadius: CGFloat = 10
    public static let largeBottomRadius: CGFloat = 24
    /// 패널이 펼친 몸통 밖으로 두는 여유: 열기 스프링 넘침(감쇠 0.8, 약 1.5% = 폭 기준 한쪽 4 pt)과 그림자 번짐.
    /// Glance 는 반경 9 그림자에 24 를 둔다(NotchGeometry.swift:169).
    public static let panelMargin: CGFloat = 24
    /// 그림자(Glance NotchOverlayView.swift:289): 반경 9 고정(hover 로 키우면 여백이 더 필요하다), 펼침 검정 0.3 · 포인터가 안이면 0.55.
    public static let shadowRadius: CGFloat = 9
    public static let largeShadowOpacity: Double = 0.3
    public static let hoverShadowOpacity: Double = 0.55
    /// 클릭 모드 hover 때 몸통 폭 증가(CodeIsland NotchPanelView.swift:27, 0.21 초 easeOut). 배율 1.004 는 높이 32 에서 0.13 pt 라 뺐다.
    public static let prehoverGrowth: CGFloat = 7
    /// 내용물 등장: 진행도 0.3 부터 0.85 까지 나타나고, 블러는 0.5 부터 걷힌다(Sapphire NotchWidgetPlane.swift:398-415 을 진행도로 옮김).
    public static let revealFadeStart: CGFloat = 0.3
    public static let revealFadeEnd: CGFloat = 0.85
    public static let revealBlurStart: CGFloat = 0.5
    public static let revealMaxBlur: CGFloat = 8
    public static let revealMinScale: CGFloat = 0.9
}
