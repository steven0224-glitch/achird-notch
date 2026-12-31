import AppKit
import SwiftUI

/// 카드의 빈 곳을 눌렀을 때 여는 것. 카드 안의 단추·줄·끌기는 제 동작이 먼저다.
struct NotchCardAction {
    let title: String
    /// 안에 따로 누를 것이 없는 카드. 올리면 카드가 밝아지고 도움말이 나온다(다른 카드는 줄의 동작과 헷갈려 보이지 않는다).
    var wholeCard = false
    let perform: @MainActor () -> Void

    @MainActor static func openApp(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return NSSound.beep() }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }
}

extension View {
    func opensOnCardClick(_ widget: any NotchWidget) -> some View { modifier(CardClick(widget: widget)) }
}

private struct CardClick: ViewModifier {
    let widget: any NotchWidget
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // 여기서 읽어야 곡이나 세션이 바뀔 때 페이저 전체가 아니라 이 카드만 다시 그린다.
        let action = widget.cardAction
        if let action, action.wholeCard {
            let shape = RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
            Button(action: action.perform) {
                content
                    .overlay {
                        shape.fill(.white.opacity(hovering ? 0.05 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
                            .allowsHitTesting(false)
                    }
                    .contentShape(shape)
            }
            .buttonStyle(PressStyle(scale: 0.975))
            .focusable(false)
            .onHover { hovering = $0 }
            .help(action.title)
            .accessibilityHint(action.title)
        } else {
            content
                .contentShape(Rectangle())
                // 동작이 없는 화면에서도 뷰 구조를 그대로 둔다. 구조가 바뀌면 쓰던 답장의 입력칸이 새로 만들어진다.
                .gesture(TapGesture().onEnded { action?.perform() }, including: action == nil ? .subviews : .all)
                .accessibilityActions {
                    if let action { Button(action.title) { action.perform() } }
                }
        }
    }
}
