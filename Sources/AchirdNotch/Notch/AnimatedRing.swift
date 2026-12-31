import AppKit
import QuartzCore
import SwiftUI

/// 거품 둘레에서 계속 움직이는 테두리(도는 고리·깜빡이는 테두리).
/// SwiftUI `repeatForever` 는 도는 동안 앱이 매 프레임 레이아웃을 다시 해 CPU 를 쓴다. Core Animation 에 한 번 맡기면 화면 서버가 돌린다.
/// 모양은 뷰 크기에 맞춘 캡슐이다(정사각형이면 원). `animated` 가 거짓이면 멈춘 닫힌 테두리.
struct AnimatedRing: NSViewRepresentable {
    enum Motion: Equatable {
        /// 머리가 밝고 꼬리가 서서히 사라지는 고리가 1.4초에 한 바퀴 돈다. 원에만 쓴다.
        case spin
        /// 1 ↔ `minOpacity` 를 `duration` 초마다 오간다.
        case blink(duration: Double = 0.8, minOpacity: Double = 0.25)
        /// 가득 찬 고리가 `to` 까지 12시부터 시계 방향으로 비워진다. 원에만 쓴다.
        case drain(from: Date, to: Date)
    }

    let color: Color
    let lineWidth: CGFloat
    let motion: Motion
    let animated: Bool

    func makeNSView(context: Context) -> AnimatedRingView { AnimatedRingView() }

    func updateNSView(_ view: AnimatedRingView, context: Context) {
        view.apply(color: NSColor(color).cgColor, lineWidth: lineWidth, motion: animated ? motion : nil)
    }
}

final class AnimatedRingView: NSView {
    private static let key = "ring"
    private let ring = CAShapeLayer()
    /// 도는 빛꼬리: 원뿔 그라디언트를 고리 모양으로 오려 낸다.
    private let comet = CAGradientLayer()
    private let cometMask = CAShapeLayer()
    /// 꼬리 끝에서 머리까지(한 바퀴에 대한 비율). 나머지는 빈틈.
    private static let cometLength: CGFloat = 0.86
    private var motion: AnimatedRing.Motion?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        ring.fillColor = nil
        ring.lineCap = .round
        ring.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "strokeColor": NSNull(),
                        "strokeEnd": NSNull(), "lineWidth": NSNull(), "opacity": NSNull()]
        layer?.addSublayer(ring)
        comet.type = .conic
        comet.startPoint = CGPoint(x: 0.5, y: 0.5)
        comet.endPoint = CGPoint(x: 0.5, y: 1)
        // 원뿔 그라디언트는 반시계 방향으로 칠해진다. 고리는 시계 방향으로 도니 머리(0.14)에서 꼬리(1)로 거꾸로 적는다.
        // 0~0.07 은 빈틈: 꼬리의 둥근 끝이 머리 색으로 물들지 않게 비운다.
        comet.locations = [0, 0.07, 0.07, 0.14, 0.2, 0.6, 1]
        cometMask.fillColor = nil
        cometMask.strokeColor = .black
        cometMask.lineCap = .round
        cometMask.strokeEnd = Self.cometLength
        comet.mask = cometMask
        comet.isHidden = true
        for l in [comet, cometMask] {
            l.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "colors": NSNull(), "hidden": NSNull(), "lineWidth": NSNull()]
        }
        layer?.addSublayer(comet)
        for l in [ring, comet] { (l.shouldRasterize, l.rasterizationScale) = (true, 4) }
        // 잠자는 동안 Core Animation 시계가 멈춰, 깨어나면 남은 시간 고리가 실제보다 많이 남아 있다.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func didWake() {
        if case .drain = motion, window != nil { restart() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError(String(localized: "init(coder:) 는 쓰지 않는다")) }

    /// 그리기 전용: 클릭은 아래 거품이 받는다.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func apply(color: CGColor, lineWidth: CGFloat, motion: AnimatedRing.Motion?) {
        ring.strokeColor = color
        let head = NSColor(cgColor: color)?.blended(withFraction: 0.35, of: .white)?.cgColor ?? color
        let clear = color.copy(alpha: 0) ?? color
        comet.colors = [clear, clear, head, head, color, color.copy(alpha: 0.55) ?? color, clear]
        if ring.lineWidth != lineWidth {
            ring.lineWidth = lineWidth
            cometMask.lineWidth = lineWidth
            needsLayout = true
        }
        // 정지 상태(motion == nil)에서는 애니메이션이 없는 것이 정상이므로 다시 그리지 않는다.
        guard motion != self.motion || (motion != nil && (motion == .spin ? comet : ring).animation(forKey: Self.key) == nil) else { return }
        self.motion = motion
        needsLayout = true
        restart()
    }

    override func layout() {
        super.layout()
        ring.frame = bounds
        let r = bounds.insetBy(dx: ring.lineWidth / 2, dy: ring.lineWidth / 2)
        guard r.width > 0, r.height > 0 else { return ring.path = nil }
        let corner = min(r.width, r.height) / 2
        comet.frame = bounds
        cometMask.frame = bounds
        let turn = CGMutablePath()
        turn.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: corner, startAngle: .pi / 2, endAngle: -.pi * 1.5, clockwise: true)
        cometMask.path = turn
        if case .drain = motion {
            let arc = CGMutablePath()
            arc.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: corner, startAngle: .pi / 2, endAngle: .pi * 2.5, clockwise: false)
            return ring.path = arc
        }
        ring.path = CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil)
    }

    /// 창에서 떨어지면 Core Animation 이 움직임을 지우므로 다시 붙을 때 건다.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { restart() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for l in [ring, comet, cometMask] { l.contentsScale = scale }
        // Core Animation 이 곡선 가장자리를 거칠게 그려 작은 원에 계단이 보인다. 두 배로 그려 두고 줄여 쓴다.
        // 도는 고리는 그려 둔 그림만 돌리므로 매 프레임 오려 내지 않는다.
        for l in [ring, comet] { l.rasterizationScale = scale * 2 }
    }

    private func restart() {
        ring.removeAnimation(forKey: Self.key)
        comet.removeAnimation(forKey: Self.key)
        ring.strokeEnd = 1
        ring.isHidden = motion == .spin
        comet.isHidden = motion != .spin
        let animation: CABasicAnimation
        switch motion {
        case nil: return
        case .spin:
            animation = CABasicAnimation(keyPath: "transform.rotation.z")
            animation.fromValue = 0
            animation.toValue = -2 * Double.pi
            animation.duration = 1.4
        case .blink(let duration, let minOpacity):
            animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 1
            animation.toValue = minOpacity
            animation.duration = duration
            animation.autoreverses = true
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        case .drain(let start, let end):
            let left = max(0, end.timeIntervalSinceNow)
            ring.strokeEnd = 0
            animation = CABasicAnimation(keyPath: "strokeEnd")
            animation.fromValue = left / max(end.timeIntervalSince(start), 1)
            animation.toValue = 0
            animation.duration = max(left, 0.01)
        }
        animation.repeatCount = motion.map { if case .drain = $0 { 1 } else { .infinity } } ?? 1
        animation.isRemovedOnCompletion = false
        if case .drain = motion {
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 5, maximum: 15, preferred: 10)
            return ring.add(animation, forKey: Self.key)
        }
        // 접힌 채 하루 종일 도는 고리다. 화면 서버 비용이 주사율에 비례해(60 이면 코어 하나의 14%) 30 으로 묶는다.
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        (motion == .spin ? comet : ring).add(animation, forKey: Self.key)
    }
}
