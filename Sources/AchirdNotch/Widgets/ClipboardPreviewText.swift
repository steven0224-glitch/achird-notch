import AppKit
import SwiftUI

struct ClipboardPreviewText: NSViewRepresentable {
    let text: String
    let matchRange: NSRange?

    final class Coordinator {
        var highlighted: NSRange?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        let body = scroll.documentView as! NSTextView
        body.isEditable = false
        body.isSelectable = true
        body.isRichText = false
        body.drawsBackground = false
        body.textColor = .labelColor
        body.textContainerInset = NSSize(width: 12, height: 8)
        body.textContainer?.widthTracksTextView = true
        body.isHorizontallyResizable = false
        body.isContinuousSpellCheckingEnabled = false
        body.isAutomaticLinkDetectionEnabled = false
        body.setAccessibilityLabel(String(localized: "원문"))
        body.setAccessibilityIdentifier("clipboard-preview-body")

        DispatchQueue.main.async { [weak body] in
            if let body { body.window?.makeFirstResponder(body) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let body = scroll.documentView as! NSTextView
        let changed = !body.string.utf8.elementsEqual(text.utf8)
        guard changed || matchRange != context.coordinator.highlighted else { return }
        if let old = context.coordinator.highlighted {
            body.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old)
        }
        if changed {
            body.string = text
            // 고정폭 글꼴은 한글 옆 띄어쓰기를 두 칸처럼 벌린다. 한글이 있으면 보통 글꼴로 읽는다.
            let hangul = text.unicodeScalars.contains { (0xAC00 ... 0xD7A3).contains($0.value) }
            body.font = hangul ? .systemFont(ofSize: 13) : .monospacedSystemFont(ofSize: 13, weight: .regular)
        }
        if let matchRange {
            body.layoutManager?.addTemporaryAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.4),
                                                      forCharacterRange: matchRange)
        }
        context.coordinator.highlighted = matchRange
        let target = matchRange ?? NSRange(location: 0, length: 0)
        body.setSelectedRange(NSRange(location: target.location, length: 0))
        // SwiftUI가 읽기 영역의 너비와 높이를 정한 뒤에 원문의 위치를 맞춘다.
        let coordinator = context.coordinator
        DispatchQueue.main.async { [weak body] in
            guard coordinator.highlighted == matchRange else { return }
            body?.scrollRangeToVisible(target)
        }
    }
}
