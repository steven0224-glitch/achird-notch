import AchirdCore
import AppKit
import SwiftUI

private typealias H = WidgetHeights

struct ClaudeScrollView<Content: View>: View {
    /// 목록은 줄 바탕이 넓어진 자리(`claudeRowOutset`)에 손잡이가 들어가 따로 비우지 않는다.
    var reservesScrollbar: Bool = true
    /// 이 높이만큼 다음 줄을 흐리게 내비쳐 더 있음을 알린다. 부모의 아래 여백을 빌려 쓴다.
    var peek: CGFloat = 0
    /// `peek` 자리에 쓸 글. 아래에 가려진 높이를 받는다.
    var more: ((CGFloat) -> String)?
    /// 한 줄 높이를 주면 아래에 가려진 줄 수를 칸 바로 아래(`cardMoreHeight`) 단추로 알린다(누르면 다음 화면). 승인할 명령의 뒷부분을 못 보고 지나치지 않게 한다.
    var countedLine: CGFloat?
    @ViewBuilder let content: Content
    @State private var position = ScrollPosition()
    @State private var shown = CGRect.zero
    @State private var hidden: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            content
                .padding(.trailing, reservesScrollbar ? ClaudeCardFit.answerScrollbar : 0)
                .padding(.bottom, peek)
                .background { ScrollerInstaller().frame(width: 0, height: 0) }
        }
        .scrollPosition($position)
        .fadesScrolledEdges(more: more) { visible, below in
            // 목록·답 읽기는 스크롤할 때마다 다시 그리지 않게 값을 두지 않는다.
            if countedLine != nil { (shown, hidden) = (visible, below) }
        }
        .overlay(alignment: .bottomLeading) {
            if let countedLine, hidden > 4 {
                Button { withAnimation(reduceMotion ? nil : Ease.out(0.25)) { position.scrollTo(y: shown.minY + shown.height - countedLine) } } label: {
                    HStack(spacing: 3) {
                        Text("\(max(1, Int((hidden / countedLine).rounded())))줄 더 보기")
                        Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).accessibilityHidden(true)
                    }
                    .font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.9)) // 안 읽은 명령이 남았다는 말이라 옅게 두지 않는다.
                    .frame(height: Self.countHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.94))
                .focusable(false)
                .offset(x: 10, y: Self.countHeight)
                .help("아래에 내용이 더 있습니다")
                .appears(.dissolve())
            }
        }
        .padding(.bottom, -peek)
    }

    private static var countHeight: CGFloat { 14 }
}

extension View {
    /// 더 있는 쪽 끝을 흐려, 반쯤 잘린 줄이 깨진 글자로 보이지 않게 한다. `more` 는 아래에 가려진 높이를 받아 맨 아래에 띄울 글을 준다(빈 글이면 꺾쇠만). `changed` 는 보이는 영역과 아래에 가려진 높이.
    func fadesScrolledEdges(more: ((CGFloat) -> String)? = nil, changed: @escaping (CGRect, CGFloat) -> Void = { _, _ in }) -> some View {
        modifier(ScrolledEdgeFade(more: more, changed: changed))
    }
}

private struct ScrolledEdgeFade: ViewModifier {
    let more: ((CGFloat) -> String)?
    let changed: (CGRect, CGFloat) -> Void
    @State private var above = false
    @State private var below = false
    @State private var label = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: [CGFloat].self) { g in
                let top = g.contentOffset.y + g.contentInsets.top
                return [top, g.containerSize.width, g.containerSize.height, g.contentSize.height - top - g.containerSize.height]
            } action: { _, g in
                (above, below) = (g[0] > 4, g[3] > 4) // 카드가 들어오며 늘어나는 동안 1~2pt 흔들린다.
                // 글이 바뀔 때만 다시 그린다. 사라지는 동안에는 마지막 글을 둔다.
                if below, let more { label = more(g[3]) }
                changed(CGRect(x: 0, y: g[0], width: g[1], height: g[2]), g[3])
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [above ? .clear : .black, .black], startPoint: .top, endPoint: .bottom).frame(height: 12)
                    Color.black
                    // 글이 있으면 그 자리(11)만 비우고 바로 위 4pt 에서 흐린다. 더 올라가면 다 보이는 줄의 상태 글자가 반쯤 지워진다.
                    LinearGradient(stops: [.init(color: .black, location: 0),
                                           .init(color: below ? .clear : .black, location: label.isEmpty ? 0.5 : 0.27)],
                                   startPoint: .top, endPoint: .bottom).frame(height: label.isEmpty ? 12 : 15)
                }
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: 3) {
                    if !label.isEmpty { Text(label) }
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                }
                    .font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.notchSecondary)
                    .frame(height: 11)
                    .offset(y: -3)
                    .opacity(more != nil && below ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: below)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

private struct ScrollerInstaller: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            install()
        }

        func install() {
            guard let scroll = enclosingScrollView, let original = scroll.verticalScroller,
                  !(original is ClaudeScroller) else { return }
            scroll.verticalScroller = ClaudeScroller(frame: original.frame)
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.install() }
}

/// 손잡이만 그린다. 페이드, 드래그 판정, VoiceOver와 ‘스크롤 막대 보기’ 설정은 AppKit이 처리한다.
private final class ClaudeScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override var isOpaque: Bool { false }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard knob.height > 2, knobProportion < 1 else { return }
        let width: CGFloat = hitPart == .knob ? 5 : 4
        let thumb = NSRect(x: round(knob.maxX - width - 1), y: knob.minY + 1, width: width, height: knob.height - 2)
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        NSColor(white: contrast || hitPart == .knob ? 0.76 : 0.5, alpha: 1).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: width / 2, yRadius: width / 2).fill()
    }
}
