import AchirdCore
import AppKit
import QuartzCore
import SwiftUI

/// 노치 테두리를 한 번 지나가는 빛. `id` 가 바뀔 때마다 한 번 그린다.
struct EdgePulse: Equatable {
    enum Kind: Equatable {
        /// 테두리를 왼쪽에서 오른쪽으로 훑는다(펼침).
        case sweep
        /// 테두리 전체가 켜졌다 꺼진다(승인·질문에 답함).
        case flash(Color)
    }

    var id = 0
    var kind: Kind = .sweep

    mutating func fire(_ kind: Kind) {
        self.kind = kind
        id += 1
    }
}

/// `EdgePulse` 를 그린다. 움직이는 동안만 프레임을 쓰고 끝나면 아무것도 그리지 않는다.
/// 모양을 프레임마다 받아야 몸통이 커지거나 줄어드는 동안에도 빛이 테두리에 붙어 있다.
struct NotchEdgePulseView: View, Animatable {
    var shape: NotchMorphShape
    let pulse: EdgePulse

    nonisolated var animatableData: NotchMorphShape.AnimatableData {
        get { shape.animatableData }
        set { shape.animatableData = newValue }
    }

    var body: some View {
        let metrics = shape.metrics, kind = pulse.kind, duration = duration
        Color.clear.keyframeAnimator(initialValue: CGFloat(0), trigger: pulse.id) { _, t in
            PulseFrame(t: t, metrics: metrics, kind: kind)
        } keyframes: { _ in
            MoveKeyframe(0)
            LinearKeyframe(1, duration: duration)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var duration: Double {
        pulse.kind == .sweep ? 0.5 : 0.55
    }
}

private struct PulseFrame: View {
    let t: CGFloat
    let metrics: NotchShapeMetrics
    let kind: EdgePulse.Kind

    var body: some View {
        if t > 0, t < 1 {
            switch kind {
            case .sweep: sweep(t)
            case .flash(let color): flash(t, color)
            }
        }
    }

    /// 머리가 밝고 꼬리가 옅은 빛. 길이가 다른 획을 겹쳐 꼬리를 만든다.
    private func sweep(_ t: CGFloat) -> some View {
        let length: CGFloat = 0.34
        let eased = t * t * (3 - 2 * t)
        let head = eased * (1 + length)
        return ZStack {
            ForEach(0 ..< 4, id: \.self) { i in
                let tail = head - length * (1 - CGFloat(i) * 0.24)
                stroke(from: min(max(tail, 0), 1), to: min(max(head, 0), 1), width: 1.5)
                    .opacity(0.2)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .white.opacity(0.7), radius: 4)
        .opacity(Double(min(1, 5 * (1 - t))))
    }

    private func flash(_ t: CGFloat, _ color: Color) -> some View {
        stroke(from: 0, to: 1, width: 2)
            .foregroundStyle(color)
            .shadow(color: color.opacity(0.9), radius: 7)
            .opacity(Double((1 - t) * (1 - t)))
    }

    private func stroke(from: CGFloat, to: CGFloat, width: CGFloat) -> some View {
        NotchMorphShape(metrics: metrics, closed: false)
            .trim(from: from, to: to)
            .stroke(style: StrokeStyle(lineWidth: width, lineCap: .round))
    }
}

/// 펼친 동안 테두리에 은은하게 흐르는 빛(Claude·Gemini 작업, 음악 재생). 색 띠가 좌우로 천천히 오간다.
/// Core Animation 에 맡겨 앱은 프레임을 그리지 않는다.
struct NotchEdgeFlow: NSViewRepresentable {
    let metrics: NotchShapeMetrics
    let colors: [Color]

    func makeNSView(context: Context) -> NotchEdgeFlowView { NotchEdgeFlowView() }

    func updateNSView(_ view: NotchEdgeFlowView, context: Context) {
        view.apply(metrics: metrics, colors: colors.map { NSColor($0) })
    }
}

final class NotchEdgeFlowView: NSView {
    private static let key = "flow"
    private let edge = CAShapeLayer()
    private let band = CAGradientLayer()
    private var metrics: NotchShapeMetrics?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        edge.fillColor = nil
        edge.strokeColor = .white
        edge.lineWidth = 2.5
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        let still: [String: any CAAction] = ["position": NSNull(), "bounds": NSNull(), "colors": NSNull(), "path": NSNull()]
        edge.actions = still
        band.actions = still
        layer?.mask = edge
        layer?.addSublayer(band)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError(String(localized: "init(coder:) 는 쓰지 않는다")) }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func apply(metrics: NotchShapeMetrics, colors: [NSColor]) {
        // 양 끝은 투명해 띠가 어디서 시작하는지 보이지 않는다. 색이 둘이면 둘 사이가 섞인다.
        let ends = colors.first.map { [$0.withAlphaComponent(0)] + colors + [colors[colors.count - 1].withAlphaComponent(0)] } ?? []
        band.colors = ends.map(\.cgColor)
        guard metrics != self.metrics else { return }
        self.metrics = metrics
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let metrics, bounds.width > 0 else { return }
        edge.frame = bounds
        edge.path = NotchShapeGeometry.path(metrics, in: bounds, closed: false)
        band.bounds = CGRect(x: 0, y: 0, width: metrics.width * 0.7, height: bounds.height)
        band.position = CGPoint(x: bounds.midX, y: bounds.midY)
        restart()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { restart() }
    }

    private func restart() {
        guard let metrics else { return }
        let reach = metrics.width * 0.45
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = bounds.midX - reach
        move.toValue = bounds.midX + reach
        move.duration = 4.5
        move.autoreverses = true
        move.repeatCount = .infinity
        move.isRemovedOnCompletion = false
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // 오래 켜 두는 느리고 흐린 빛이라 30fps 까지만 쓴다. 유리 위에서 화면 서버가 매 프레임 합성하지 않게 한다.
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        band.add(move, forKey: Self.key)
    }
}
