import Foundation
import Observation

/// 빠른 선택 창의 상태. 선택 이동과 항목 선택 규칙은 여기 한 곳에만 있다.
@MainActor @Observable
public final class ClipboardPickerModel {
    public enum ImageText: Equatable, Sendable {
        case recognizing, recognized(String), empty, failed
    }
    /// 검색어를 입력하지 않았을 때 고정 항목 아래에 표시할 최근 항목 수.
    public static let maxItems = 20

    public private(set) var items: [ClipboardItem]
    public private(set) var previewItem: ClipboardItem?
    public private(set) var previewMatchRange: NSRange?
    public private(set) var imageText: ImageText?
    public private(set) var isSearching = false
    public var query = "" {
        didSet { if oldValue != query { refresh(keeping: nil) } }
    }
    public var selected = 0
    @ObservationIgnored private var history: [ClipboardItem]
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var recognitionTask: Task<Void, Never>?
    @ObservationIgnored private let recognizeImage: @MainActor (Data) async throws -> String
    @ObservationIgnored private var selectionToRestore: UUID?
    @ObservationIgnored private var previewTerm = ""
    private var previews: [UUID: String] = [:]
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    @ObservationIgnored public let autoPaste: Bool
    @ObservationIgnored public var onChoose: (ClipboardItem) -> Void = { _ in }
    /// 붙여넣지 않고 복사만 한다(미리보기의 ⌘C).
    @ObservationIgnored public var onCopy: (ClipboardItem) -> Void = { _ in }
    @ObservationIgnored public var onCopyImageText: (ClipboardItem, String) -> Void = { _, _ in }
    @ObservationIgnored public var onSetPinned: (Bool, UUID) -> Void = { _, _ in }
    @ObservationIgnored public var onMovePinned: (UUID, UUID?) -> Void = { _, _ in }
    @ObservationIgnored public var onRemoveItem: (UUID) -> Void = { _ in }
    @ObservationIgnored public var onClose: () -> Void = {}

    public init(items: [ClipboardItem], autoPaste: Bool,
                recognizeImage: @escaping @MainActor (Data) async throws -> String = {
                    try await TextRecognizer.recognize(png: $0, languages: AppSettings().ocrLanguages)
                }) {
        let history = Self.orderedHistory(items)
        self.history = history
        self.items = Self.recentItems(in: history)
        self.autoPaste = autoPaste
        self.recognizeImage = recognizeImage
    }

    deinit { searchTask?.cancel(); recognitionTask?.cancel() }

    public func updateHistory(_ items: [ClipboardItem]) {
        let selectedID = self.items.indices.contains(selected) ? self.items[selected].id : selectionToRestore
        history = Self.orderedHistory(items)
        if let previewItem {
            if imageText != nil {
                // 다른 항목은 계속 갱신하되 원본 이미지가 바뀌거나 지워지면 결과도 폐기한다.
                if !history.contains(where: { $0.id == previewItem.id && $0.content == previewItem.content }) {
                    closePreview()
                }
            } else {
                setPreview(Self.textItem(id: previewItem.id, in: history))
            }
        }
        refresh(keeping: selectedID)
    }

    public func previewTextItem(id: UUID) {
        guard let item = Self.textItem(id: id, in: items) else { return }
        closePreview()
        previewTerm = searchTerm
        setPreview(item)
    }

    public func extractImageText(id: UUID) {
        guard let item = items.first(where: { $0.id == id }), case .image(let png) = item.content else { return }
        closePreview()
        previewItem = item
        imageText = .recognizing
        recognitionTask = Task { [weak self, recognizeImage] in
            do {
                try Task.checkCancellation()
                let text = try await recognizeImage(png)
                try Task.checkCancellation()
                self?.imageText = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .empty : .recognized(text)
            } catch {
                if !Task.isCancelled { self?.imageText = .failed }
            }
        }
    }

    public func copyImageText() {
        guard let item = previewItem, case .recognized(let text) = imageText else { return }
        onCopyImageText(item, text)
    }

    public func closePreview() {
        recognitionTask?.cancel()
        recognitionTask = nil
        imageText = nil
        setPreview(nil)
    }

    private func setPreview(_ item: ClipboardItem?) {
        previewItem = item
        if case let .text(text)? = item?.content, let match = firstTextMatch(in: text, term: previewTerm) {
            previewMatchRange = NSRange(match, in: text)
        } else {
            previewMatchRange = nil
            if item == nil { previewTerm = "" }
        }
    }

    private static func textItem(id: UUID, in items: [ClipboardItem]) -> ClipboardItem? {
        guard let item = items.first(where: { $0.id == id }), case .text = item.content else { return nil }
        return item
    }

    private static func orderedHistory(_ items: [ClipboardItem]) -> [ClipboardItem] {
        var seen = Set<UUID>()
        let pins = ClipboardItem.orderedPins(in: items).filter { seen.insert($0.id).inserted }
        let unpinned = items.filter { !$0.isPinned && seen.insert($0.id).inserted }
        return pins + unpinned
    }

    private static func recentItems(in history: [ClipboardItem]) -> [ClipboardItem] {
        let pinCount = history.firstIndex { !$0.isPinned } ?? history.count
        return Array(history.prefix(pinCount + maxItems))
    }

    public func matchPreview(for item: ClipboardItem) -> String? { previews[item.id] }

    private func refresh(keeping selectedID: UUID?) {
        searchTask?.cancel()
        searchTask = nil
        selectionToRestore = nil
        previews = [:]
        let term = searchTerm
        if term.isEmpty || history.isEmpty {
            items = Self.recentItems(in: history)
            selected = items.firstIndex { $0.id == selectedID } ?? 0
            isSearching = false
            return
        }

        // 입력이 바뀐 직후 Enter를 눌러도 이전 검색의 항목을 고르지 않는다.
        items = []
        selected = 0
        isSearching = true
        selectionToRestore = selectedID
        searchTask = Task { [weak self, history] in
            let result = await searchHistory(history, term: term)
            guard !Task.isCancelled, let self else { return }
            self.previews = result.previews
            self.items = result.items
            self.selected = result.items.firstIndex { $0.id == selectedID } ?? 0
            self.selectionToRestore = nil
            self.isSearching = false
        }
    }

    public func move(_ delta: Int) {
        guard previewItem == nil, !items.isEmpty else { return }
        selected = min(max(selected + delta, 0), items.count - 1)
    }

    public func chooseSelected() { choose(at: selected) }

    public func choose(at index: Int) {
        guard previewItem == nil, items.indices.contains(index) else { return }
        onChoose(items[index])
    }

    /// 검색 결과 사이로 끌어도 보이지 않는 고정 항목의 순서는 유지한다.
    @discardableResult
    public func movePinned(_ source: UUID, onto target: UUID) -> Bool {
        guard previewItem == nil, source != target,
              items.contains(where: { $0.id == source && $0.isPinned }),
              items.contains(where: { $0.id == target && $0.isPinned }),
              let from = history.firstIndex(where: { $0.id == source }),
              let to = history.firstIndex(where: { $0.id == target }) else { return false }
        let offset = dropMoveOffset(from: from, onto: to)
        let next = history.indices.contains(offset) && history[offset].isPinned ? history[offset].id : nil
        onMovePinned(source, next)
        return true
    }

    /// 숫자는 검색어로 입력하고 ⌘1–9로 고른다. ⌘P는 선택한 항목의 고정 상태를 바꾼다.
    public func handle(keyCode: UInt16, characters: String?, command: Bool = false, isRepeat: Bool = false) -> Bool {
        if previewItem != nil && !command {
            switch keyCode {
            case 53: closePreview(); return true
            case 36, 76: return true
            default: return false // 화살표와 페이지 이동은 본문 뷰에서 처리한다.
            }
        }
        if command {
            if characters?.lowercased() == "p" {
                if previewItem == nil, items.indices.contains(selected), items[selected].canPin {
                    let item = items[selected]
                    onSetPinned(!item.isPinned, item.id)
                }
                return true
            }
            if keyCode == 16 { // ⌘Y: 고른 항목 읽기, 읽는 중이면 목록으로
                if isRepeat { return true } // 누르고 있으면 열고 닫기가 되풀이되지 않게 한다.
                if previewItem != nil { closePreview() } else if items.indices.contains(selected) {
                    let id = items[selected].id
                    previewTextItem(id: id)
                    extractImageText(id: id)
                }
                return true
            }
            // ⌘⌫: 고른 항목 지우기(5초 동안 되돌릴 수 있다). 검색어가 있으면 검색 칸이 글을 지운다.
            if keyCode == 51, previewItem == nil, query.isEmpty, items.indices.contains(selected) {
                if !isRepeat { onRemoveItem(items[selected].id) } // 누르고 있어도 한 건만 지운다.
                return true
            }
            guard let characters, characters.count == 1, let digit = Int(characters), (1...9).contains(digit) else { return false }
            choose(at: digit - 1)
            return true
        }
        switch keyCode {
        case 126: move(-1)
        case 125: move(1)
        case 36, 76: chooseSelected()
        case 53: onClose()
        default: return false
        }
        return true
    }
}

@concurrent
private func searchHistory(_ history: [ClipboardItem], term: String) async -> (items: [ClipboardItem], previews: [UUID: String]) {
    var items: [ClipboardItem] = []
    var previews: [UUID: String] = [:]
    for item in history {
        if Task.isCancelled { break }
        let preview: String
        switch item.content {
        case .text(let text):
            guard let match = firstTextMatch(in: text, term: term) else { continue }
            let start = text.index(match.lowerBound, offsetBy: -10, limitedBy: text.startIndex) ?? text.startIndex
            let excerpt = text[start...].prefix(120).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            preview = start == text.startIndex ? excerpt : "…" + excerpt
        case .files(let urls):
            guard let file = urls.first(where: { $0.lastPathComponent.localizedStandardContains(term) }) else { continue }
            preview = file.lastPathComponent
        case .image: continue
        }
        items.append(item)
        previews[item.id] = preview
    }
    return (items, previews)
}

private func firstTextMatch(in text: String, term: String) -> Range<String.Index>? {
    term.isEmpty ? nil : text.localizedStandardRange(of: term)
}
