import AchirdCore
import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/components/Clipboard/ClipboardPanel.swift (GPL-3.0):
//   키 창이 될 수 있는 비활성 `NSPanel`(`.nonactivatingPanel` + `canBecomeKey`)과 화면 안으로 원점을 밀어 넣는 `clampedOrigin`.
//   창 모양·목록 뷰·키 처리는 새로 썼다. 자동 붙여넣기의 ⌘V 합성은 Sapphire PlainTextPasteManager(AGPL-3.0)의
//   `postCommandV`(CGEvent ⌘V + 합성 표식) 구조를 참고했다(`SyntheticKeys`).

private let historyActionsHeight: CGFloat = 26

struct PinnedClipboardDrag: Codable, Transferable {
    let itemID: UUID
    let pickerID: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "local.achird.notch.clipboard-pin", conformingTo: .data))
            .visibility(.ownProcess)
    }
}

final class PickerPanel: NSPanel {
    var model: ClipboardPickerModel?
    let reorderID = UUID()
    private let footerHeight: CGFloat
    private var listAnchor: NSPoint?

    init(model: ClipboardPickerModel, monitor: ClipboardMonitor? = nil) {
        self.model = model
        footerHeight = monitor == nil ? 0 : historyActionsHeight
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        allowsToolTipsWhenApplicationIsInactive = true
        isReleasedWhenClosed = false
        contentView = NotchHostingView(rootView: ClipboardPickerView(model: model, monitor: monitor, pickerID: reorderID))
        observeContinuously({ [weak model] in
            _ = model?.items.count
            _ = model?.isSearching
            _ = model?.previewItem?.id
        }, onChange: { [weak self] in
            guard let self, self.isVisible, let bounds = self.screen?.visibleFrame else { return }
            self.fitResults(in: bounds)
        })
    }

    /// 결과 수가 달라져도 검색 칸의 위쪽 위치는 유지한다. 긴 결과는 창 안에서 스크롤한다.
    func fitResults(in bounds: NSRect) {
        guard let model else { return }
        let anchor = listAnchor ?? NSPoint(x: frame.minX, y: frame.maxY)
        let size: NSSize
        if model.previewItem != nil {
            listAnchor = anchor
            size = NSSize(width: min(520, bounds.width), height: min(360, bounds.height))
        } else {
            guard !model.isSearching else { return }
            listAnchor = nil
            let rows = min(max(model.items.count, 1), ClipboardPickerModel.maxItems)
            size = NSSize(width: min(360, bounds.width), height: min(71 + CGFloat(rows) * 26 + footerHeight, bounds.height))
        }
        let origin = NSPoint(x: anchor.x, y: anchor.y - size.height)
        let target = NSRect(origin: ClipboardPickerController.clampedOrigin(origin, size: size, within: bounds), size: size)
        if frame != target { setFrame(target, display: true) }
    }

    // 앱을 활성화하지 않고도 키 입력을 받는다(이전 앱이 계속 앞에 있어 붙여넣기 대상이 바뀌지 않는다).
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, routeKey(event) {
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.contains(.command), routeKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func routeKey(_ event: NSEvent) -> Bool {
        guard let model else { return false }
        let editor = firstResponder as? NSTextView
        let reading = model.previewItem != nil
        guard reading || editor?.hasMarkedText() != true else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty || modifiers == .command else { return false }
        if modifiers == .command {
            // 읽기 화면으로 전환 중에는 이전 검색 칸이 편집 명령을 받지 않게 한다.
            let target = reading && editor?.isEditable == true ? nil : editor
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": target?.selectAll(nil); return reading || target != nil
            case "c":
                if reading {
                    if let target, target.selectedRange().length > 0 {
                        target.copy(nil)
                    } else if case .recognized = model.imageText {
                        model.copyImageText()
                    } else if let item = model.previewItem, case .text = item.content {
                        model.onCopy(item)
                    }
                    return true
                }
                target?.copy(nil); return target != nil
            case "x": if !reading { target?.cut(nil) }; return reading || target != nil
            case "v": if !reading { target?.pasteAsPlainText(nil) }; return reading || target != nil
            default: break
            }
        }
        return model.handle(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, command: modifiers == .command,
                            isRepeat: event.isARepeat)
    }

    // 다른 곳을 누르면 닫는다.
    override func resignKey() {
        super.resignKey()
        MainActor.assumeIsolated { model?.onClose() }
    }
}

/// ⌃⌥V 로 마우스 커서 근처에 뜨는 클립보드 기록 선택 창.
@MainActor
final class ClipboardPickerController {
    private let monitor: ClipboardMonitor
    private let settings: SettingsStore
    private let eventLog: EventLog
    private let permissions: PermissionCenter
    private let progress: TaskProgressCenter
    private var panel: PickerPanel?
    private var previousApp: NSRunningApplication?

    init(monitor: ClipboardMonitor, settings: SettingsStore, eventLog: EventLog, permissions: PermissionCenter,
         progress: TaskProgressCenter) {
        self.monitor = monitor
        self.settings = settings
        self.eventLog = eventLog
        self.permissions = permissions
        self.progress = progress
        observeContinuously({ [weak monitor] in _ = monitor?.history }, onChange: { [weak self] in
            guard let self, let model = self.panel?.model else { return }
            model.updateHistory(self.monitor.history)
        })
    }

    var isVisible: Bool { panel != nil }

    func toggle() {
        isVisible ? close() : show()
    }

    func show() {
        guard panel == nil else { return }
        let model = ClipboardPickerModel(items: monitor.history, autoPaste: settings.settings.pickerAutoPaste) { [settings] png in
            try await TextRecognizer.recognize(png: png, languages: settings.settings.ocrLanguages)
        }
        model.onClose = { [weak self] in self?.close() }
        model.onChoose = { [weak self] in self?.choose($0) }
        model.onCopy = { [weak self] in self?.copyOnly($0) }
        model.onCopyImageText = { [weak self] source, text in
            guard let self, self.monitor.history.contains(where: { $0.id == source.id && $0.content == source.content }) else { return }
            self.monitor.recordAndCopy(.text(text))
            self.close()
        }
        model.onSetPinned = { [weak monitor] pinned, id in monitor?.setPinned(pinned, for: id) }
        model.onMovePinned = { [weak monitor] id, next in monitor?.movePinned(id, before: next) }
        model.onRemoveItem = { [weak monitor] id in monitor?.removeItem(id: id) }

        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front

        let panel = PickerPanel(model: model, monitor: monitor)
        // 창은 열 때마다 새로 만들므로 설정을 바꾸면 다음에 열 때부터 적용된다(열려 있으면 설정 창을 누르는 순간 닫힌다).
        panel.sharingType = settings.settings.hideFromCapture ? .none : .readOnly
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        panel.fitResults(in: screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 360, height: 590))
        panel.setFrameOrigin(Self.origin(near: mouse, size: panel.frame.size))
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        eventLog.log("picker", "open", ["count": String(model.items.count)])
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        panel.model?.closePreview()
        panel.model = nil
        panel.orderOut(nil)
    }

    private func copyOnly(_ item: ClipboardItem) {
        guard monitor.history.contains(where: { $0.id == item.id }) else { return }
        monitor.copyToPasteboard(item)
        eventLog.log("picker", "choose", ["kind": item.kindName, "paste": "no"])
        close()
    }

    private func choose(_ item: ClipboardItem) {
        // 기록 비우기와 화면 갱신 사이에 누른 경우에는 지워진 내용을 복사하지 않는다.
        guard monitor.history.contains(where: { $0.id == item.id }) else { return }
        monitor.copyToPasteboard(item)
        let wantsPaste = settings.settings.pickerAutoPaste
        // 손쉬운 사용이 없으면 이번 실행에 한 번 시스템 요청 창을 띄우고, 이번 회는 복사만 한다.
        let paste = wantsPaste && permissions.need(.accessibility, trigger: .featureUse) == .proceed
        eventLog.log("picker", "choose", ["kind": item.kindName, "paste": paste ? "yes" : "no"])
        let target = previousApp
        close()
        if wantsPaste, !paste { progress.finish("picker-paste", title: String(localized: "복사만 함 · 권한 필요"), outcome: .failure, seconds: 3) }
        guard paste else { return }
        // 이전 앱이 앞에 있는지 확인한 뒤에 ⌘V 를 보낸다.
        if let target, !target.isActive { target.activate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { SyntheticKeys.postCommandV() }
    }

    /// 커서 오른쪽 아래에 두고, 커서가 있는 화면의 보이는 영역 안으로 밀어 넣는다.
    static func origin(near mouse: NSPoint, size: NSSize) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
        return clampedOrigin(NSPoint(x: mouse.x + 8, y: mouse.y - size.height - 8), size: size, within: bounds)
    }

    static func clampedOrigin(_ origin: NSPoint, size: NSSize, within bounds: NSRect) -> NSPoint {
        NSPoint(x: min(max(origin.x, bounds.minX), max(bounds.minX, bounds.maxX - size.width)),
                y: min(max(origin.y, bounds.minY), max(bounds.minY, bounds.maxY - size.height)))
    }
}

private struct ClipboardPickerView: View {
    @Bindable var model: ClipboardPickerModel
    let monitor: ClipboardMonitor?
    let pickerID: UUID
    @FocusState private var searchFocused: Bool
    private var showsRecent: Bool { model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let preview = model.previewItem
        ZStack {
            list
                .opacity(preview == nil ? 1 : 0)
                .disabled(preview != nil)
                .allowsHitTesting(preview == nil)
                .accessibilityHidden(preview != nil)
            if let item = preview {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button { model.closePreview() } label: {
                            Label("목록", systemImage: "chevron.backward")
                        }
                        .help("목록으로 돌아가기 (Esc)")
                        .accessibilityIdentifier("clipboard-preview-back")
                        Spacer()
                        Text(model.imageText == nil ? "내용 미리보기" : "글자 추출").fontWeight(.semibold)
                        Spacer()
                        if let state = model.imageText {
                            if case .recognized = state {
                                Button("텍스트 복사") { model.copyImageText() }
                                    .accessibilityIdentifier("clipboard-ocr-copy")
                            }
                        } else {
                            Button(model.autoPaste ? "붙여넣기" : "복사") { model.onChoose(item) }
                                .accessibilityIdentifier("clipboard-preview-choose")
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    Divider()
                    if let state = model.imageText {
                        switch state {
                        case .recognizing:
                            ProgressView("이미지에서 글자 읽는 중…")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        case .recognized(let text):
                            ClipboardPreviewText(text: text, matchRange: nil)
                                .id(item.id)
                                .padding(8)
                        case .empty, .failed:
                            Text(state == .empty ? "인식된 글자가 없습니다" : "이미지에서 글자를 읽지 못했습니다")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else if case .text(let original) = item.content {
                        ClipboardPreviewText(text: original, matchRange: model.previewMatchRange)
                            .id(item.id)
                            .padding(8)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(.black.opacity(0.62))
            }
            .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, .dark)
        .onAppear { searchFocused = preview == nil }
        .onChange(of: preview?.id) { _, id in searchFocused = id == nil }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("본문 또는 파일명 검색", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityLabel("클립보드 기록 검색")
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                        searchFocused = true
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .accessibilityLabel("검색어 지우기")
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 36)
            Divider().overlay(.white.opacity(0.1))
            HStack {
                if showsRecent {
                    Text(model.items.first?.isPinned == true ? "고정 · 최근 항목" : "최근 항목")
                } else if model.isSearching {
                    Text("검색 중…")
                } else {
                    Text("검색 결과 \(model.items.count)개")
                }
                Spacer()
                if let message = monitor?.persistenceError {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                        .help(message)
                } else {
                    let act = model.autoPaste ? String(localized: "붙여넣기") : String(localized: "복사")
                    Text(model.items.isEmpty ? "Esc 닫기" : "↩·⌘1–9 \(act) · ⌘Y 보기\(showsRecent ? String(localized: " · ⌘⌫ 지우기") : "") · Esc 닫기")
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white.opacity(0.65))
            .padding(.horizontal, 14)
            .frame(height: 24)

            if model.items.isEmpty {
                if !model.isSearching {
                    Text(showsRecent ? "복사한 항목이 없습니다" : "검색 결과가 없습니다")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(maxWidth: .infinity, minHeight: 26)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                                PickerRow(item: item, index: index, model: model, pickerID: pickerID)
                                    .id(item.id)
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                    .scrollIndicators(.automatic)
                    .onChange(of: model.selected) { _, index in
                        if model.items.indices.contains(index) { proxy.scrollTo(model.items[index].id) }
                    }
                }
            }
            if let monitor {
                if model.items.isEmpty { Spacer(minLength: 0) }
                HStack(spacing: 4) {
                    if let token = monitor.removalUndoID {
                        Text("항목을 지웠습니다 ·")
                            .foregroundStyle(.secondary)
                        Button {
                            monitor.undoRemoval(token)
                            searchFocused = true
                        } label: {
                            Text("되돌리기").underline().padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("방금 지운 항목을 원래 위치로 복원합니다")
                        .accessibilityIdentifier("clipboard-undo-removal")
                    }
                    Spacer(minLength: 4)
                    // 검색 중에는 검색 결과만 지우는 것으로 보이고, 비었을 때는 지울 것이 없어 숨긴다.
                    if model.query.isEmpty, !monitor.history.isEmpty { ClipboardHistoryActions(monitor: monitor) }
                }
                .font(.system(size: 11))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: historyActionsHeight)
            }
        }
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct PickerRow: View {
    let item: ClipboardItem
    let index: Int
    let model: ClipboardPickerModel
    let pickerID: UUID
    @State private var isDropTarget = false
    private var label: String { model.matchPreview(for: item) ?? item.rowLabel }
    private var isSelected: Bool { model.selected == index }
    private var canReorder: Bool { item.isPinned && model.items.dropFirst().first?.isPinned == true }

    var body: some View {
        if canReorder {
            row.dropDestination(for: PinnedClipboardDrag.self) { drags, _ in
                guard let drag = drags.first, drag.pickerID == pickerID else { return false }
                return model.movePinned(drag.itemID, onto: item.id)
            } isTargeted: { isDropTarget = $0 }
        } else {
            row
        }
    }

    private var row: some View {
        HStack(spacing: 0) {
            Button { model.onChoose(item) } label: {
                HStack(spacing: 8) {
                    Text(index < 9 ? String(index + 1) : "")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(width: 12)
                    ClipboardItemIcon(item: item).frame(width: 14, height: 14)
                    Text(verbatim: label).lineLimit(1).truncationMode(item.isFiles ? .middle : .tail).foregroundStyle(.white)
                    Spacer(minLength: 0)
                }
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .focusable(false)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityActions {
                if case .text = item.content {
                    Button("내용 미리보기") { model.previewTextItem(id: item.id) }
                } else if case .image = item.content {
                    Button("글자 추출") { model.extractImageText(id: item.id) }
                }
                Button("이 항목만 지우기") { model.onRemoveItem(item.id) }
            }
            if canReorder {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 20, height: 26)
                    .contentShape(Rectangle())
                    .draggable(PinnedClipboardDrag(itemID: item.id, pickerID: pickerID)) {
                        Text(verbatim: label).lineLimit(1).padding(6).frame(maxWidth: 260)
                    }
                    .help("끌어서 고정 항목 순서 바꾸기")
                    .accessibilityLabel("\(label) 순서")
                    .accessibilityIdentifier("clipboard-drag-\(item.id.uuidString)")
                    .accessibilityAdjustableAction { direction in
                        let neighbor = direction == .increment ? index + 1 : index - 1
                        guard model.items.indices.contains(neighbor) else { return }
                        model.movePinned(item.id, onto: model.items[neighbor].id)
                    }
            }
            if item.canPin {
                Button { model.onSetPinned(!item.isPinned, item.id) } label: {
                    SwapIcon(symbol: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(item.isPinned ? 0.95 : 0.5))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .focusable(false)
                .accessibilityLabel(item.isPinned ? "고정 해제" : "고정")
                .accessibilityHint(label)
                .accessibilityIdentifier("clipboard-pin-\(item.id.uuidString)")
                .help(item.isPinned ? "고정 해제 (⌘P)" : "고정 (⌘P)")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(isSelected ? 0.18 : 0)))
        .overlay {
            if canReorder && isDropTarget {
                RoundedRectangle(cornerRadius: 7).strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if case .text = item.content {
                Button("내용 미리보기") { model.previewTextItem(id: item.id) }
            } else if case .image = item.content {
                Button("글자 추출") { model.extractImageText(id: item.id) }
            }
            Button("이 항목만 지우기", role: .destructive) { model.onRemoveItem(item.id) }
        }
    }
}
