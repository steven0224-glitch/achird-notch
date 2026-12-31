// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Live activities/MarqueeTextView.swift (GPL-3.0)
//   — 넘칠 때만 본문 두 벌을 이어 흘리는 구성. 계산은 `AchirdCore/Notch/Marquee.swift`.

import AchirdCore
import SwiftUI

/// 한 줄 글자. 칸보다 길고 `isActive` 이면 `delay` 뒤 두 벌을 이어 왼쪽으로 흘린다(`Marquee`).
/// 짧거나, 동작 줄이기거나, 비활성이면 끝을 말줄임한 한 줄이다.
/// 높이는 같은 글꼴의 `Text` 한 줄과 같다: 그 `Text` 를 깔고 흐르는 글자는 위에 겹치기만 한다(카드 높이 `WidgetHeights` 유지).
/// 글꼴·색은 부르는 쪽이 `.font`·`.foregroundStyle` 로 준다. 제스처를 갖지 않아 페이지 끌기와 겹치지 않는다.
struct MarqueeText: View {
    let text: String
    /// false 면 흐르지 않는다. 보이지 않는 동안 돌지 않게 부르는 쪽이 끈다(예: 접힌 동안).
    var isActive = true
    var delay: TimeInterval = Marquee.cardDelay
    /// 넘치지 않을 때 글자 자리(흐를 때는 늘 왼쪽에서 시작).
    var alignment: Alignment = .leading

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var available: CGFloat = 0
    @State private var textWidth: CGFloat = 0

    private var scrolls: Bool {
        isActive && !reduceMotion && Marquee.overflows(textWidth: textWidth, available: available)
    }

    var body: some View {
        let scrolls = scrolls
        Text(text)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: alignment)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { available = $0 }
            .opacity(scrolls ? 0 : 1)
            .background(alignment: .leading) {
                // 한 벌의 제 폭. 두 벌 묶음을 재면 짧은 글도 넘친다고 잘못 본다.
                Text(text).lineLimit(1).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { textWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if scrolls {
                    MarqueeTrack(text: text, textWidth: textWidth, delay: delay)
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }
}

/// 글자 두 벌을 이어 되풀이해 민다. 움직임은 `Marquee.offset` 과 같다: `delay` 동안 멈춤 → 한 바퀴를 같은 속도로 → 되풀이.
private struct MarqueeTrack: NSViewRepresentable {
    let text: String
    let textWidth: CGFloat
    let delay: TimeInterval

    private struct Key: Hashable {
        let text: String
        let loop: CGFloat
        let delay: TimeInterval
    }

    func makeNSView(context: Context) -> SlidingTextView { SlidingTextView() }

    func updateNSView(_ view: SlidingTextView, context: Context) {
        let copies = HStack(spacing: Marquee.gap) {
            Text(text)
            Text(text)
        }
        view.host.rootView = AnyView(copies.lineLimit(1).fixedSize().environment(\.self, context.environment))
        let loop = textWidth + Marquee.gap, delay = delay
        // 글자·폭이 바뀔 때만 처음부터(기다림 포함) 다시 흐른다.
        view.run(Key(text: text, loop: loop, delay: delay)) { width in Self.motion(loop: loop, delay: delay, width: width) }
    }

    private static let fadeWidth: CGFloat = 14

    private static func motion(loop: CGFloat, delay: TimeInterval, width: CGFloat) -> SlidingTextView.Motion? {
        guard loop > 0, width > 2 * fadeWidth else { return nil }
        let travel = TimeInterval(loop / Marquee.speed)
        let slide = CAKeyframeAnimation()
        slide.values = [0, 0, -loop]
        slide.keyTimes = [0, NSNumber(value: delay / (delay + travel)), 1]

        // 멈춰 있는 동안은 첫 글자가 온전히 보인다. 움직이기 시작하면 왼쪽도 흐려진다.
        let edge = fadeWidth / width
        let rest: [NSNumber] = [0, 0, NSNumber(value: 1 - edge), 1]
        let moving: [NSNumber] = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        let ramp = min(0.4, travel / 4)
        let soften = CAKeyframeAnimation()
        soften.values = [rest, rest, moving, moving, rest]
        soften.keyTimes = [0, delay, delay + ramp, delay + travel - ramp, delay + travel]
            .map { NSNumber(value: $0 / (delay + travel)) }
        for animation in [slide, soften] {
            animation.duration = delay + travel
            animation.repeatCount = .infinity
        }
        return .init(slide: slide, soften: soften)
    }
}

/// 글자를 한 번 그려 두고 Core Animation 이 민다(앱은 프레임을 그리지 않는다). 긴 제목(`MarqueeText`)과 긴 가사가 쓴다.
final class SlidingTextView: NSView {
    /// `slide` 는 왼쪽으로 민 거리(음수), `soften` 은 양 끝을 지우는 마스크의 네 자리(투명·글자·글자·투명)다.
    /// `beginOffset` 이 있으면 레이어의 현재 미디어 시각에 더해 시작 시각을 잡는다.
    struct Motion {
        let slide: CAKeyframeAnimation
        let soften: CAKeyframeAnimation
        var beginOffset: TimeInterval? = nil
    }

    let host = NSHostingView(rootView: AnyView(EmptyView()))
    /// 미는 층. 마스크와 같은 층을 밀면 마스크까지 함께 밀린다.
    private let mover = NSView()
    /// 양 끝에서 글자가 뚝 잘리지 않게 지우는 마스크.
    private let fade = CAGradientLayer()
    private var key: AnyHashable?
    private var motion: ((CGFloat) -> Motion?)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        fade.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
        fade.locations = [0, 0, 1, 1]
        (fade.startPoint, fade.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        layer?.mask = fade
        mover.wantsLayer = true
        mover.addSubview(host)
        addSubview(mover)
        // 잠자는 동안 Core Animation 시계가 멈춰, 깨어나면 절대 시각에 맞춘 가사가 잠잔 시간만큼 밀린다.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    @objc private func didWake() {
        if window != nil { restart() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError(String(localized: "init(coder:) 는 쓰지 않는다")) }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `key` 가 바뀔 때만 움직임을 새로 건다. `motion` 은 칸 폭을 받는다.
    func run(_ key: AnyHashable, motion: @escaping (CGFloat) -> Motion?) {
        guard key != self.key else { return }
        (self.key, self.motion) = (key, motion)
        needsLayout = true
        restart()
    }

    override func layout() {
        super.layout()
        let size = host.fittingSize
        mover.frame = bounds
        host.frame = CGRect(x: 0, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        guard fade.frame != bounds else { return }
        let widthChanged = fade.frame.width != bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        CATransaction.commit()
        if widthChanged { restart() }
    }

    /// 창에서 빠지면 레이어 애니메이션을 정리하고, 다시 붙을 때 현재 시각 기준으로 새로 건다.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { restart() } else { clearAnimations() }
    }

    private func clearAnimations() {
        mover.layer?.removeAnimation(forKey: "slide")
        fade.removeAnimation(forKey: "soften")
    }

    private func restart() {
        clearAnimations()
        guard window != nil, let motion = motion?(bounds.width) else { return }
        motion.slide.keyPath = "sublayerTransform.translation.x"
        motion.soften.keyPath = "locations"
        let now = CACurrentMediaTime()
        let moverNow = mover.layer?.convertTime(now, from: nil) ?? now
        let fadeNow = fade.convertTime(now, from: nil)
        for (animation, base) in [(motion.slide, moverNow), (motion.soften, fadeNow)] {
            if let offset = motion.beginOffset {
                // 0 이하는 Core Animation 이 "지금 시작"으로 읽으므로 양수로 묶는다.
                animation.beginTime = max(0.001, base + offset)
            }
            animation.isRemovedOnCompletion = false
            // 초당 30 pt 안팎이라 60fps 면 레티나에서 프레임마다 딱 한 픽셀이다. 더 올려도 보이는 차이 없이 화면 서버만 바쁘다.
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }
        mover.layer?.add(motion.slide, forKey: "slide")
        fade.add(motion.soften, forKey: "soften")
    }
}
