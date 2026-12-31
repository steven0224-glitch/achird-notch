import AchirdCore
import AppKit
import SwiftUI

/// 노치 위에 뜨는 투명 패널. 앱을 활성화하지 않고, 모든 Space·전체 화면 위에 그려진다.
final class NotchPanel: NSPanel {
    /// 입력기가 이 Return으로 한글 조합을 확정하면 같은 키로 답장까지 보내지 않는다.
    var composingReturnTimestamp: TimeInterval?
    /// 채팅 화면이 쓰지 않은 Esc. 응답 고리의 끝인 여기까지 온다.
    var onUnusedEscape: (@MainActor () -> Void)?
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        // 패널 안 `.help`(핀 단추): 이 앱은 거의 늘 뒤에 있다(UIElement·nonactivating). 위성 거품 도움말은 앱이 직접 그린다.
        allowsToolTipsWhenApplicationIsInactive = true
    }

    // 클릭하면 키 창이 되어 Esc 를 받는다. nonactivatingPanel 이라 앱 자체는 활성화되지 않는다.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onUnusedEscape?() }

    /// 스크롤 영역의 빈 곳은 키 창이 아닐 때 첫 클릭을 버린다. 누르면 어차피 키 창이 되므로 그 클릭을 넘기기 전에 된다.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }
}

/// 키 창이 아닐 때 받은 첫 클릭도 SwiftUI 에 넘긴다. 접힐 때·실행 직후 키를 돌려주므로 펼친 뒤 첫 클릭은 대개 이 경우다.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 패널의 콘텐츠 뷰: SwiftUI 를 품고 포인터 추적과 드래그 대상(파일·URL·텍스트)을 맡는다.
final class NotchContentView: NSView {
    /// 드래그를 받는 영역(뷰 좌표). 컨트롤러가 상태에 맞춰 갱신한다.
    var dropArea: NSRect = .zero
    var onPointerMoved: (@MainActor () -> Void)?
    var onDrag: (@MainActor (DragPhase) -> Void)?
    /// 드롭 존에 놓인 항목. 드롭 존 종료(`onDrag(.dropped)`)보다 먼저 불린다.
    var onDrop: (@MainActor (NSPasteboard) -> Void)?
    private var drag = DragTracker()

    init(hosting: NSView) {
        super.init(frame: .zero)
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        // 드래그 대상은 이 뷰 하나로 둔다. 파일 약속(사진·메일·브라우저 그림)도 함께 받는다.
        hosting.unregisterDraggedTypes()
        registerForDraggedTypes(
            [.fileURL, .URL, .string]
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        )
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseMoved(with event: NSEvent) { onPointerMoved?() }
    override func mouseEntered(with event: NSEvent) { onPointerMoved?() }
    override func mouseExited(with event: NSEvent) { onPointerMoved?() }

    private func track(_ sender: NSDraggingInfo) -> NSDragOperation {
        // 선반에서 끌어낸 항목(같은 앱이 출처)은 노치를 지나가도 드롭 존을 열지 않는다.
        guard sender.draggingSource == nil else { return [] }
        let inside = dropArea.contains(convert(sender.draggingLocation, from: nil))
        if let phase = drag.move(inside: inside) { onDrag?(phase) }
        return inside ? .copy : []
    }

    private func finish(_ phase: DragPhase) {
        if let phase = drag.finish(phase) { onDrag?(phase) }
    }

    /// 컨트롤러가 드롭 존을 직접 빠져나갔을 때 부른다.
    func resetDrag() { drag.reset() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { finish(.exited) }
    override func draggingEnded(_ sender: NSDraggingInfo) { finish(.exited) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard drag.inside else { return false }
        onDrop?(sender.draggingPasteboard)
        finish(.dropped)
        return true
    }
}
