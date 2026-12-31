import AppKit
import QuartzCore
import AchirdCore
import SwiftUI

// 노치 안 작은 움직임 모음. 수치는 transitions.dev 미리보기를 잰 값(2026-12-22 사용자 제공 목록 20개)을 노치 크기에 맞춘 것이다.
// 모두 값이 바뀔 때 한 번만 돌고, 계속 도는 것(쉬머)은 Core Animation 에 맡긴다. 동작 줄이기에서는 바로 바뀐다.

enum Ease {
    /// 빠르게 시작해 길고 부드럽게 끝난다. 거의 모든 전환이 쓰는 곡선.
    static func out(_ duration: Double) -> Animation { .timingCurve(0.22, 1, 0.36, 1, duration: duration) }
    /// 살짝 넘쳤다 돌아온다.
    static func spring(_ duration: Double) -> Animation { .timingCurve(0.34, 1.35, 0.64, 1, duration: duration) }
    /// 놓았을 때 통통 튄다.
    static func bouncy(_ duration: Double) -> Animation { .timingCurve(0.34, 3.85, 0.64, 1, duration: duration) }
}

/// 전환 양 끝 모습: 자리·크기·블러·투명도.
private struct Offstage: ViewModifier {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var scale: CGFloat = 1
    var blur: CGFloat = 0
    var opacity: Double = 1

    func body(content: Content) -> some View {
        content.scaleEffect(scale).modifier(Shift(x: x, y: y)).blur(radius: blur).opacity(opacity)
    }
}

/// 전환 안의 자리 이동. `.offset` 은 전환에서 보간되지 않고 첫 프레임에 끝 자리로 튄다(macOS 27.3 에서 시험, 2026-12-28).
private struct Shift: GeometryEffect {
    var x: CGFloat
    var y: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(x, y) }
        set { (x, y) = (newValue.first, newValue.second) }
    }

    func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: x, y: y)) }
}

extension AnyTransition {
    private static func offstage(x: CGFloat = 0, y: CGFloat = 0, scale: CGFloat = 1, blur: CGFloat = 0) -> AnyTransition {
        .modifier(active: Offstage(x: x, y: y, scale: scale, blur: blur, opacity: 0), identity: Offstage())
    }

    /// 텍스트 리빌: 아래에서 흐림이 풀리며 올라온다. 나갈 때는 움직임 없이 페이드.
    static func textReveal(delay: Double = 0) -> AnyTransition {
        .asymmetric(insertion: offstage(y: 12, blur: 3).animation(Ease.out(0.5).delay(delay)),
                    removal: .opacity.animation(.easeOut(duration: 0.12)))
    }

    /// 아이콘 스왑: 줄어들며 흐려지는 아이콘과 커지며 선명해지는 아이콘이 겹쳐 하나가 변하는 것처럼 보인다.
    static var iconSwap: AnyTransition { offstage(scale: 0.25, blur: 4).animation(.easeInOut(duration: 0.25)) }

    /// 토스트: 살짝 올라오며 나타나고 더 빨리 내려간다.
    static var toast: AnyTransition {
        .asymmetric(insertion: offstage(y: 16, scale: 0.97, blur: 2).animation(Ease.out(0.35)),
                    removal: offstage(y: 16, scale: 0.97, blur: 2).animation(Ease.out(0.25)))
    }

    /// 드롭다운 모핑의 내용물: 한 화면은 `x` 쪽으로 밀려나고 다른 화면이 반대쪽에서 들어온다.
    static func panel(from x: CGFloat) -> AnyTransition {
        .asymmetric(insertion: offstage(x: x, scale: 0.97, blur: 2).animation(Ease.out(0.35)),
                    removal: offstage(x: x, scale: 0.97, blur: 2).animation(Ease.out(0.2)))
    }

    /// 답한 카드와 목록이 제자리에서 흐려지며 바뀐다. 누른 자리가 움직이면 노치가 튄 것처럼 보여 밀지 않는다.
    static var settle: AnyTransition {
        .asymmetric(insertion: offstage(blur: 2).animation(Ease.out(0.35)),
                    removal: offstage(blur: 2).animation(Ease.out(0.2)))
    }

    /// 디졸브 삭제: 위로 떠오르며 흩어진다.
    static func dissolve() -> AnyTransition {
        .asymmetric(insertion: offstage(y: 6, blur: 2).animation(Ease.out(0.35)),
                    removal: offstage(y: -12, blur: 2).animation(Ease.out(0.25)))
    }

    /// 스켈레톤 리빌: 제자리에서 흐림이 풀리며 겹쳐 바뀐다.
    static var skeletonReveal: AnyTransition { offstage(blur: 2).animation(.easeInOut(duration: 0.4)) }
}

/// 숫자 팝인: 바뀐 자리만 위로 빠지고 새 숫자가 아래에서 튀어 오른다. 뒤에서부터 자리를 맞춰 "9%" → "10%" 에서 % 는 그대로다.
struct PopNumber: View {
    let text: String
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ text: String, size: CGFloat) {
        self.text = text
        self.size = size
    }

    var body: some View {
        let count = text.count
        let glyphs = text.enumerated().map { (order: $0.offset, place: count - 1 - $0.offset, glyph: $0.element) }
        HStack(spacing: 0) {
            ForEach(glyphs, id: \.place) { item in
                ZStack {
                    Text(String(item.glyph))
                        .id(item.glyph)
                        .transition(reduceMotion ? .identity : swap(order: item.order))
                }
                .animation(reduceMotion ? nil : Ease.out(0.6), value: item.glyph)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private func swap(order: Int) -> AnyTransition {
        let travel = size * 0.52
        return .asymmetric(
            insertion: .modifier(active: Offstage(y: travel, scale: 0.7, blur: 2, opacity: 0), identity: Offstage())
                .animation(.timingCurve(0.22, 1.25, 0.36, 1, duration: 0.6).delay(0.05 + 0.04 * Double(order))),
            removal: .modifier(active: Offstage(y: -travel, blur: 1, opacity: 0), identity: Offstage())
                .animation(Ease.out(0.155)))
    }
}

/// 같은 자리에서 기호가 바뀌는 아이콘.
struct SwapIcon: View {
    let symbol: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Image(systemName: symbol).id(symbol).transition(reduceMotion ? .identity : .iconSwap)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: symbol)
    }
}

private struct CheckShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.27, y: r.minY + r.height * 0.52))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.44, y: r.minY + r.height * 0.68))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.74, y: r.minY + r.height * 0.34))
        return p
    }
}

/// 성공 체크: 원이 돌며 튀어 올라오고 이어서 체크가 그려진다. 나타날 때 한 번.
struct SuccessCheck: View {
    let size: CGFloat
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(.green)
            CheckShape()
                .trim(from: 0, to: shown ? 1 : 0)
                .stroke(.black, style: StrokeStyle(lineWidth: max(1.4, size * 0.11), lineCap: .round, lineJoin: .round))
                .animation(reduceMotion ? nil : Ease.out(0.5).delay(0.08), value: shown)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(shown ? 0 : 80))
        .blur(radius: shown ? 0 : size * 0.2)
        .opacity(shown ? 1 : 0)
        .animation(reduceMotion ? nil : Ease.out(0.5), value: shown)
        .offset(y: shown ? 0 : size * 0.6)
        .animation(reduceMotion ? nil : Ease.spring(0.5), value: shown)
        .onAppear { shown = true }
        .accessibilityHidden(true)
    }
}

/// 체크박스: 칸이 채워지고 체크가 그려진다. 풀 때는 더 빨리 지워진다.
struct DrawnCheckbox: View {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let box = RoundedRectangle(cornerRadius: 3, style: .continuous)
        box.fill(.white.opacity(isOn ? 0.95 : 0))
            .overlay(box.strokeBorder(.white.opacity(isOn ? 0 : 0.6), lineWidth: 1))
            .animation(reduceMotion ? nil : Ease.out(0.15), value: isOn)
            .overlay {
                CheckShape().trim(from: 0, to: isOn ? 1 : 0)
                    .stroke(.black, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .animation(reduceMotion ? nil : Ease.out(isOn ? 0.35 : 0.15), value: isOn)
            }
            .frame(width: 11, height: 11)
            .accessibilityHidden(true)
    }
}

/// 더 알아보기 화살표: 가리키면 오른쪽으로 2pt 밀리고 두 팔이 끝점을 축으로 8° 벌어진다.
struct OpeningChevron: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Arms(spread: active && !reduceMotion ? 8 : 0)
            .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .frame(width: 4, height: 7)
            .offset(x: active && !reduceMotion ? 2 : 0)
            .animation(reduceMotion ? nil : Ease.out(0.35), value: active)
            .accessibilityHidden(true)
    }

    private struct Arms: Shape {
        var spread: Double
        var animatableData: Double {
            get { spread }
            set { spread = newValue }
        }

        func path(in r: CGRect) -> Path {
            let tip = CGPoint(x: r.maxX, y: r.midY)
            let length = hypot(r.width, r.height / 2)
            let base = atan2(r.height / 2, r.width) + spread * .pi / 180
            var p = Path()
            p.move(to: CGPoint(x: tip.x - cos(base) * length, y: tip.y - sin(base) * length))
            p.addLine(to: tip)
            p.addLine(to: CGPoint(x: tip.x - cos(base) * length, y: tip.y + sin(base) * length))
            return p
        }
    }
}

/// 겹친 카드 석 장이 `fanned` 면 스프링처럼 펼쳐진다.
struct CardStack: View {
    let fanned: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            card("doc.fill", side: -1)
            card("link", side: 1)
            card("photo.fill", side: 0)
        }
        .frame(height: 34)
        .animation(reduceMotion ? nil : .timingCurve(0.34, 1.5, 0.64, 1, duration: 0.36).delay(fanned ? 0.14 : 0), value: fanned)
        .accessibilityHidden(true)
    }

    private func card(_ symbol: String, side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: 28, height: 28)
            .background(shape.fill(Color(white: side == 0 ? 0.32 : 0.22)))
            .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
            .rotationEffect(.degrees(side * (fanned ? 12 : 6)))
            .offset(x: side * (fanned ? 25 : 5), y: side == 0 ? 0 : 2)
            .opacity(side == 0 || fanned ? 1 : 0.5)
    }
}

private struct Appearing: ViewModifier {
    let transition: AnyTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View { content.transition(reduceMotion ? .opacity.animation(NotchMotion.reducedFade) : transition) }
}

extension View {
    /// 나타나고 사라지는 움직임. 동작 줄이기면 페이드만 남긴다.
    func appears(_ transition: AnyTransition) -> some View { modifier(Appearing(transition: transition)) }

    /// 3D 틸트: 포인터 쪽으로 기울고 포인터 자리에 반사광이 뜬다. 나가면 천천히 평평해진다.
    func tilts(_ enabled: Bool, cornerRadius: CGFloat) -> some View {
        modifier(TiltModifier(enabled: enabled, cornerRadius: cornerRadius))
    }

    /// 에러 쉐이크: `trigger` 가 바뀔 때마다 좌우로 한 번 흔들린다.
    func shakes(on trigger: Int) -> some View { modifier(ShakeModifier(trigger: trigger)) }

    /// 쉬머 텍스트: 밝은 띠가 글자를 훑고 지나간다. `active` 일 때만 돈다.
    func shimmers(_ active: Bool, duration: Double = 2) -> some View {
        modifier(ShimmerModifier(active: active, duration: duration))
    }

    /// 좋아요 버튼처럼 톡 튀며 점 여덟 개가 퍼진다. `trigger` 가 커질 때마다 한 번.
    func bursts(on trigger: Int, color: Color) -> some View { modifier(BurstModifier(trigger: trigger, color: color)) }
}

private struct TiltModifier: ViewModifier {
    let enabled: Bool
    let cornerRadius: CGFloat
    @State private var size = CGSize(width: 1, height: 1)
    /// 0…1 로 나타낸 포인터 자리.
    @State private var point = UnitPoint.center
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let maxAngle = 14.0

    func body(content: Content) -> some View {
        if enabled && !reduceMotion {
            content
                .overlay {
                    RadialGradient(colors: [.white.opacity(0.32), .clear], center: point, startRadius: 0,
                                   endRadius: max(size.width, size.height) * 0.7)
                        .opacity(hovering ? 1 : 0)
                        .animation(.easeOut(duration: 0.3), value: hovering)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .allowsHitTesting(false)
                }
                .rotation3DEffect(.degrees(hovering ? (0.5 - point.y) * 2 * Self.maxAngle : 0), axis: (1, 0, 0), perspective: 0.35)
                .rotation3DEffect(.degrees(hovering ? (point.x - 0.5) * 2 * Self.maxAngle : 0), axis: (0, 1, 0), perspective: 0.35)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        withAnimation(Ease.out(0.4)) {
                            hovering = true
                            point = UnitPoint(x: min(max(p.x / max(size.width, 1), 0), 1),
                                              y: min(max(p.y / max(size.height, 1), 0), 1))
                        }
                    case .ended:
                        withAnimation(Ease.out(1)) { hovering = false }
                    }
                }
        } else {
            content
        }
    }
}

private struct ShakeModifier: ViewModifier {
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.keyframeAnimator(initialValue: CGFloat(0), trigger: trigger) { view, x in
                view.offset(x: x)
            } keyframes: { _ in
                CubicKeyframe(6, duration: 0.07)
                CubicKeyframe(-6, duration: 0.07)
                CubicKeyframe(4, duration: 0.07)
                CubicKeyframe(0, duration: 0.07)
            }
        }
    }
}

private struct BurstModifier: ViewModifier {
    let trigger: Int
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content
                .keyframeAnimator(initialValue: CGFloat(1), trigger: trigger) { view, scale in
                    view.scaleEffect(scale)
                } keyframes: { _ in
                    CubicKeyframe(0.8, duration: 0.12)
                    SpringKeyframe(1, duration: 0.23, spring: .init(response: 0.2, dampingRatio: 0.45))
                }
                .overlay {
                    Color.clear.keyframeAnimator(initialValue: CGFloat(0), trigger: trigger) { [color] _, t in
                        BurstDots(t: t, color: color)
                    } keyframes: { _ in
                        MoveKeyframe(0)
                        LinearKeyframe(1, duration: 0.6)
                    }
                    .allowsHitTesting(false)
                }
        }
    }
}

private struct BurstDots: View {
    let t: CGFloat
    let color: Color

    var body: some View {
        if t > 0, t < 1 {
            let eased = 1 - pow(1 - t, 3)
            ZStack {
                ForEach(0 ..< 8, id: \.self) { i in
                    let angle = Double(i) * .pi / 4
                    Circle().fill(color)
                        .frame(width: 2.5, height: 2.5)
                        .scaleEffect(1 - t)
                        .offset(x: cos(angle) * 11 * eased, y: sin(angle) * 11 * eased)
                }
            }
            .opacity(Double(1 - t))
        }
    }
}

private struct ShimmerModifier: ViewModifier {
    let active: Bool
    let duration: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.notchPageShown) private var pageShown

    func body(content: Content) -> some View {
        content.overlay {
            if active && pageShown && !reduceMotion {
                ShimmerBand(duration: duration).mask { content }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

/// 왼쪽에서 오른쪽으로 지나가는 밝은 띠. 화면 서버가 돌린다.
struct ShimmerBand: NSViewRepresentable {
    var duration: Double = 2

    func makeNSView(context: Context) -> BandView { BandView() }
    func updateNSView(_ view: BandView, context: Context) { view.apply(duration: duration) }

    final class BandView: NSView {
        private let band = CAGradientLayer()
        private var duration = 2.0

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            band.locations = [0.3, 0.5, 0.7]
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            band.actions = ["position": NSNull(), "bounds": NSNull(), "colors": NSNull()]
            layer?.addSublayer(band)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError(String(localized: "init(coder:) 는 쓰지 않는다")) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply(duration: Double) {
            let clear = CGColor(gray: 1, alpha: 0)
            band.colors = [clear, CGColor(gray: 1, alpha: 0.85), clear]
            guard self.duration != duration || band.animation(forKey: "sweep") == nil else { return }
            self.duration = duration
            needsLayout = true
        }

        override func layout() {
            super.layout()
            band.bounds = CGRect(x: 0, y: 0, width: max(bounds.width * 1.6, 1), height: bounds.height)
            band.position = CGPoint(x: -bounds.width, y: bounds.midY)
            restart()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { restart() }
        }

        private func restart() {
            guard bounds.width > 0 else { return }
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -bounds.width * 0.8
            sweep.toValue = bounds.width * 1.8
            sweep.duration = duration
            sweep.repeatCount = .infinity
            sweep.isRemovedOnCompletion = false
            // 작업하는 내내 돈다. 작은 글자를 훑는 흐린 빛이라 30 으로 충분하고, 120 이면 화면 서버가 코어 하나의 절반을 쓴다.
            sweep.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            band.add(sweep, forKey: "sweep")
        }
    }
}

/// 스켈레톤 막대: 나타나며 한 번 깜빡인다.
struct SkeletonBar: View {
    var width: CGFloat?
    var height: CGFloat = 9
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule().fill(.white.opacity(0.14))
            .frame(width: width, height: height)
            .keyframeAnimator(initialValue: 1.0, trigger: appeared) { $0.opacity($1) } keyframes: { _ in
                CubicKeyframe(0.5, duration: 0.5)
                CubicKeyframe(1, duration: 0.5)
            }
            .onAppear { if !reduceMotion { appeared = true } }
            .accessibilityHidden(true)
    }
}

/// 컨페티: 나타날 때 아래 가운데에서 위쪽 원뿔로 한 번 터진다. 입자는 화면 서버가 움직인다.
struct ConfettiBurst: NSViewRepresentable {
    func makeNSView(context: Context) -> BurstView { BurstView() }
    func updateNSView(_ view: BurstView, context: Context) {}

    final class BurstView: NSView {
        private let emitter = CAEmitterLayer()
        private var fired = false

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(emitter)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError(String(localized: "init(coder:) 는 쓰지 않는다")) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            emitter.frame = bounds
            emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY + 14)
            guard !fired, bounds.width > 0, window != nil else { return }
            fired = true
            fire()
        }

        private func fire() {
            let chip = CGContext(data: nil, width: 8, height: 5, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            chip?.setFillColor(.white)
            chip?.fill(CGRect(x: 0, y: 0, width: 8, height: 5))
            let image = chip?.makeImage()
            emitter.emitterShape = .point
            emitter.beginTime = CACurrentMediaTime()
            emitter.emitterCells = [NSColor.systemMint, .systemOrange, .systemPink, .systemYellow, .systemBlue].map { color in
                let cell = CAEmitterCell()
                cell.contents = image
                cell.color = color.cgColor
                cell.birthRate = 60
                cell.lifetime = 0.9
                cell.velocity = 190
                cell.velocityRange = 90
                cell.emissionLongitude = .pi / 2
                cell.emissionRange = 1.1
                cell.yAcceleration = -330
                cell.spin = 4
                cell.spinRange = 10
                cell.scale = 0.7
                cell.scaleRange = 0.3
                cell.alphaSpeed = -1.1
                return cell
            }
            // 0.1초만 내보낸다(약 30개).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak emitter] in emitter?.birthRate = 0 }
        }
    }
}

/// 위성 거품이 나타나고 사라지는 모습. `progress` 0 = 없음, 1 = 제자리. 사라질 때는 같은 길을 거꾸로 간다.
/// 검은 모양이 먼저 자리를 잡고 내용은 뒤이어 선명해진다. 그래서 사라질 때는 내용이 먼저 꺼지고 모양이 뒤따른다.
struct BubbleEmerge: ViewModifier, Animatable {
    enum Origin: Equatable {
        /// 노치 옆 거품: 노치 끝이 부풀어 목이 이어졌다가 물방울처럼 끊어진다(2026-12-28 사용자 선택).
        case notch(bottomRadius: CGFloat)
        /// 겹쳐 서는 거품: 이웃 뒤에서 갈라져 나온다. 값 = 이웃 가운데까지 거리.
        case neighbor(CGFloat)
        /// 노치에서 먼 거품: 제자리에서 초점이 맞는다.
        case place
    }

    var progress: CGFloat
    let origin: Origin
    /// 거품 폭과, 그 오른쪽에 붙은 간격(겹치면 음수). 전환은 둘을 합친 크기에 걸린다.
    let width: CGFloat
    let gap: CGFloat
    let notchHeight: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    /// `progress` 가 a → b 로 가는 동안 0 → 1.
    private func ramp(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let x = min(max((progress - a) / (b - a), 0), 1)
        return x * x * (3 - 2 * x)
    }

    func body(content: Content) -> some View {
        // 자리가 바뀌면 `origin` 도 바뀐다. 갈래마다 다른 뷰로 그리면 그때 거품이 새로 만들어져 미끄러지지 않고 겹쳐 보인다.
        var scale: CGFloat = 1, blur: CGFloat = 0, opacity: CGFloat = 1, x: CGFloat = 0
        var drop: DropletShape?
        if progress != 1 {
            switch origin {
            case .notch(let bottomRadius):
                let d = Droplet(progress: progress, width: width, notchHeight: notchHeight)
                let shown = ramp(0.45, 0.95)
                (scale, blur, opacity, x) = (0.6 + 0.4 * shown, 5 * (1 - shown), shown, d.shift)
                drop = DropletShape(droplet: d, bottomRadius: bottomRadius, melt: ramp(0, 0.1) * (1 - ramp(0.55, 0.97)))
            case .neighbor(let distance):
                // 이웃이 노치에서 나온 뒤에 따라 나온다. 노치를 접으면 둘이 함께 돌아오는데, 먼저 나오면 허공에 혼자 뜬다.
                let out = max(0, (progress - 0.5) / 0.5)
                (opacity, x) = (ramp(0.48, 0.66), distance * (1 - out))
            case .place:
                let clear = ramp(0, 1)
                (scale, blur, opacity) = (0.72 + 0.28 * progress, 9 * (1 - clear), clear)
            }
        }
        return content
            .scaleEffect(scale, anchor: UnitPoint(x: width / 2 / (width + gap), y: 0.5))
            .blur(radius: blur)
            .opacity(opacity)
            .offset(x: x)
            .background(alignment: .leading) {
                // 사라지다 다시 뜰 때 기본 전환(흐려짐)이 걸리거나 따로 보간되면 검은 모양이 반투명한 둘로 갈라진다.
                if let drop { drop.transition(.identity).transaction { $0.animation = nil } }
            }
    }

    /// 물방울의 자리와 크기. 좌표는 제자리 거품의 왼쪽 끝이 0.
    struct Droplet {
        let progress: CGFloat
        let width: CGFloat
        let notchHeight: CGFloat

        var body: CGFloat { width + SatelliteLayout.gap }
        var height: CGFloat { SatelliteLayout.diameter * (0.72 + 0.28 * min(progress, 1)) }
        /// 몸통 안에서는 작은 원, 나오면서 제 폭(이름 캡슐이면 길쭉하게).
        var spread: CGFloat { height + (width - SatelliteLayout.diameter) * min(max(progress, 0), 1) }
        var trailing: CGFloat { body + 24 - (24 + SatelliteLayout.gap) * progress }
        var rect: CGRect { CGRect(x: trailing - spread, y: (SatelliteLayout.diameter - height) / 2, width: spread, height: height) }
        /// 내용 가운데를 물방울 가운데로 옮기는 양.
        var shift: CGFloat { rect.midX - width / 2 }
    }

    /// 노치 끝과 물방울을 함께 흐리고 다시 또렷하게 잘라, 가까울 때만 목이 이어진다. `melt` 0 이면 흐림이 없어 온전한 거품이다.
    private struct DropletShape: View {
        let droplet: Droplet
        let bottomRadius: CGFloat
        let melt: CGFloat
        private static let margin: CGFloat = 14
        private static let inside: CGFloat = 40

        var body: some View {
            let p = min(max(droplet.progress, 0), 1)
            Canvas { g, size in
                g.addFilter(.alphaThreshold(min: 0.5, color: .black))
                g.addFilter(.blur(radius: 4.4 * melt))
                g.drawLayer { l in
                    l.translateBy(x: Self.margin, y: Self.margin)
                    // 떨어져 나가는 동안 노치 끝이 따라 부풀었다 돌아온다.
                    let edge = droplet.body - 2.6 * sin(.pi * p)
                    let lift = (droplet.notchHeight - SatelliteLayout.diameter) / 2
                    let strip = CGRect(x: edge, y: -lift - 20, width: Self.inside + Self.margin, height: droplet.notchHeight + 20)
                    l.fill(UnevenRoundedRectangle(bottomLeadingRadius: bottomRadius).path(in: strip), with: .color(.black))
                    l.fill(Capsule().path(in: droplet.rect), with: .color(.black))
                }
            }
            .frame(width: droplet.body + Self.inside + Self.margin, height: SatelliteLayout.diameter + 2 * Self.margin)
            .offset(x: -Self.margin)
            .allowsHitTesting(false)
        }
    }
}

/// 거품 카드가 거품에서 펼쳐진다: 위쪽 가운데의 작은 덩어리에서 커진다.
/// 움직임은 화면 서버(Core Animation)가 그린다. SwiftUI 로 움직이면 프레임마다 메인 스레드가 글자·유리를 다시 그려(6~20ms) 버벅거렸다.
struct UnfoldingCard: NSViewRepresentable {
    static let width: CGFloat = 236
    let card: AnyView
    /// 처음 뜰 때만 펼친다. 거품을 오가며 볼 때는 바로 보인다.
    var unfolds = true
    @Environment(\.notchGlass) private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> Container { Container(root: root, unfolds: unfolds && !reduceMotion) }
    func updateNSView(_ view: Container, context: Context) { view.host.rootView = root }
    /// 높이는 카드가 자랄 자리까지 넉넉히 잡아 둔다. 세션이 늘어도 창 안 배치는 그대로고 카드만 자란다.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Container, context: Context) -> CGSize? { CGSize(width: Self.width, height: 300) }

    private var root: AnyView {
        AnyView(card
            .padding(Container.shadowRoom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.notchGlass, glass)
            .environment(\.colorScheme, .dark))
    }

    final class Container: NSView {
        /// 카드 둘레 그림자가 잘리지 않게 남기는 여유.
        static let shadowRoom: CGFloat = 24
        let host: NSHostingView<AnyView>
        private var unfolds: Bool

        init(root: AnyView, unfolds: Bool) {
            host = NSHostingView(rootView: root)
            host.sizingOptions = []
            self.unfolds = unfolds
            super.init(frame: .zero)
            wantsLayer = true
            addSubview(host)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:)") }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            host.frame = bounds.insetBy(dx: -Self.shadowRoom, dy: -Self.shadowRoom)
            guard unfolds, window != nil, bounds.width > 0, let layer = host.layer else { return }
            unfolds = false
            unfold(layer)
        }

        /// 닻점을 옮기면 AppKit 이 되돌리므로, 위쪽 가운데를 기준으로 한 이동을 행렬에 함께 넣는다.
        private func unfold(_ layer: CALayer) {
            // 레이어가 뒤집혔는지는 AppKit 이 정하므로 뷰 좌표를 바꿔서 얻는다.
            let top = host.convertToLayer(NSPoint(x: host.bounds.midX, y: Self.shadowRoom))
            let above = host.convertToLayer(NSPoint(x: host.bounds.midX, y: Self.shadowRoom - 10))
            let pivot = CGPoint(x: top.x - layer.anchorPoint.x * layer.bounds.width, y: top.y - layer.anchorPoint.y * layer.bounds.height)
            var from = CATransform3DMakeTranslation(pivot.x, pivot.y + above.y - top.y, 0)
            from = CATransform3DScale(from, 0.3, 0.2, 1)
            from = CATransform3DTranslate(from, -pivot.x, -pivot.y, 0)
            let grow = CASpringAnimation(perceptualDuration: NotchMotion.cardInDuration, bounce: NotchMotion.cardInBounce)
            grow.keyPath = "transform"
            grow.fromValue = from
            grow.duration = grow.settlingDuration
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = 0.12
            for animation in [grow, fade] as [CAAnimation] {
                animation.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            }
            layer.add(grow, forKey: "unfold")
            layer.add(fade, forKey: "fade")
        }
    }
}

/// 누르는 동안 살짝 작아지는 단추. 글자가 긴 줄은 `scale` 을 1 에 가깝게 준다.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 줄 끝에 놓는 작은 글자 단추. 옅은 바탕이 있어 옆 제목과 헷갈리지 않는다.
struct NotchChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Chip(configuration: configuration) }

    private struct Chip: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: NotchTheme.chipCornerRadius, style: .continuous)
            configuration.label
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(.white.opacity(isEnabled ? (hovering ? 1 : 0.88) : 0.5))
                .padding(.horizontal, 8)
                .frame(height: 18)
                .background(shape.fill(.white.opacity(!isEnabled ? 0.05 : configuration.isPressed ? 0.24 : hovering ? 0.18 : 0.11)))
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
                .animation(reduceMotion ? nil : Ease.out(0.12), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

extension ButtonStyle where Self == NotchChipStyle {
    static var notchChip: NotchChipStyle { NotchChipStyle() }
}

extension View {
    /// 가리킨 줄 뒤에 켜지는 둥근 바탕. 글자보다 `outset` 만큼 넓다.
    func rowHighlight(_ active: Bool, outset: CGFloat = 0) -> some View {
        modifier(RowHighlight(active: active, outset: outset))
    }

    /// 상태 이름이 바뀌면 옛 칩이 빠지고 새 칩이 올라온다.
    func swapsStatus(_ label: String) -> some View { modifier(StatusSwap(label: label)) }
}

private struct RowHighlight: ViewModifier {
    let active: Bool
    let outset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: NotchTheme.innerCornerRadius, style: .continuous)
                .fill(NotchTheme.hoverFill)
                .padding(.horizontal, -outset)
                .opacity(active ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: active ? 0.1 : 0.25), value: active)
        }
    }
}

private struct StatusSwap: ViewModifier {
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ZStack(alignment: .leading) { content.id(label).transition(reduceMotion ? .identity : .textReveal()) }
            .animation(reduceMotion ? nil : Ease.out(0.3), value: label)
    }
}
