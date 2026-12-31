import Foundation

public enum ClipboardContent: Codable, Equatable, Sendable {
    case text(String)
    case image(png: Data)
    case files([URL])
}

/// 삭제한 내용 한 건과 원래 자리를 식별하는 메타데이터만 되돌리기 동안 보관한다.
struct ClipboardRemoval: Sendable {
    let item: ClipboardItem
    private let olderDates: [UUID: Date]
    private let pinIDs: [UUID]

    init?(id: UUID, in history: [ClipboardItem]) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return nil }
        item = history[index]
        olderDates = Dictionary(history.dropFirst(index + 1).map { ($0.id, $0.date) }, uniquingKeysWith: { first, _ in first })
        pinIDs = item.isPinned ? ClipboardItem.orderedPins(in: history).map(\.id) : []
    }

    enum Failure: Error { case noSpace, idInUse }

    func restoring(in current: [ClipboardItem], maxItems: Int, maxBytes: Int) throws -> [ClipboardItem] {
        guard !current.contains(where: { $0.id == item.id }) else { throw Failure.idInUse }
        guard current.count < max(1, maxItems),
              current.isEmpty || current.reduce(item.byteSize, { $0 + $1.byteSize }) <= maxBytes else { throw Failure.noSpace }
        var result = current
        // 다시 복사된 핀은 ID가 그대로여도 옛 이웃이 아니다. 새 복사 뒤, 남아 있는 옛 기록 앞에 넣는다.
        let row = current.firstIndex { olderDates[$0.id] == $0.date } ?? current.endIndex
        result.insert(item, at: row)
        if let oldIndex = pinIDs.firstIndex(of: item.id) {
            // 삭제 중 새 핀이 원래 순번을 썼을 수 있다. 고유한 순번을 받은 뒤 이웃 사이로 옮긴다.
            result[row].isPinned = false
            ClipboardItem.setPinned(true, at: row, in: &result)
            let live = ClipboardItem.orderedPins(in: current).map(\.id)
            let liveIDs = Set(live)
            let next: UUID?
            if let successor = pinIDs.dropFirst(oldIndex + 1).first(where: liveIDs.contains) {
                next = successor
            } else if let previous = pinIDs.prefix(oldIndex).last(where: liveIDs.contains), let i = live.firstIndex(of: previous) {
                next = live.dropFirst(i + 1).first
            } else {
                next = live.first
            }
            ClipboardItem.movePinned(item.id, before: next, in: &result)
        }
        return result
    }
}

public struct ClipboardItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var content: ClipboardContent
    public var date: Date
    public var sourceBundleID: String?
    // 이전 암호화 기록에는 이 키가 없으므로 고정한 경우에만 저장한다.
    private var pinned: Bool?
    var pinOrder: Int?

    public init(id: UUID = UUID(), content: ClipboardContent, date: Date, sourceBundleID: String? = nil, isPinned: Bool = false) {
        self.id = id
        self.content = content
        self.date = date
        self.sourceBundleID = sourceBundleID
        self.isPinned = isPinned
    }

    public var canPin: Bool {
        switch content {
        case .text, .files: true
        case .image: false
        }
    }

    public var isPinned: Bool {
        get { pinned == true && canPin }
        set {
            pinned = newValue && canPin ? true : nil
            if pinned == nil { pinOrder = nil }
        }
    }

    public static func orderedPins(in items: [Self]) -> [Self] {
        orderedPinIndices(in: items).map { items[$0] }
    }

    private static func orderedPinIndices(in items: [Self]) -> [Int] {
        // 정렬은 안정적이므로 이전 버전에서 순번 없이 저장한 핀끼리는 원래 표시 순서를 따른다.
        items.indices.filter { items[$0].isPinned }.sorted {
            (items[$0].pinOrder ?? .max) < (items[$1].pinOrder ?? .max)
        }
    }

    static func assignMissingPinOrder(in items: inout [Self]) {
        guard items.contains(where: { $0.isPinned && ($0.pinOrder == nil || $0.pinOrder == .max) }) else { return }
        for (rank, index) in orderedPinIndices(in: items).enumerated() { items[index].pinOrder = rank }
    }

    static func setPinned(_ pinned: Bool, at index: Int, in items: inout [Self]) {
        guard items[index].canPin, items[index].isPinned != pinned else { return }
        if pinned {
            assignMissingPinOrder(in: &items)
            items[index].pinOrder = (items.lazy.filter(\.isPinned).compactMap(\.pinOrder).max() ?? -1) + 1
        }
        items[index].isPinned = pinned
    }

    @discardableResult
    static func movePinned(_ id: UUID, before nextID: UUID?, in items: inout [Self]) -> Bool {
        var order = orderedPinIndices(in: items)
        guard let source = order.firstIndex(where: { items[$0].id == id }), id != nextID else { return false }
        let row = order.remove(at: source)
        let destination: Int
        if let nextID {
            guard let target = order.firstIndex(where: { items[$0].id == nextID }) else { return false }
            destination = target
        } else {
            destination = order.count
        }
        guard source != destination else { return false }
        order.insert(row, at: destination)
        for (rank, index) in order.enumerated() { items[index].pinOrder = rank }
        return true
    }

    mutating func copyPinState(from saved: Self?) {
        isPinned = saved?.isPinned == true
        pinOrder = saved?.pinOrder
    }

    /// 로그에 남기는 종류 이름. 내용은 들어 있지 않다.
    public var kindName: String {
        switch content {
        case .text: "text"
        case .image: "image"
        case .files: "files"
        }
    }

    /// 로그에 남기는 길이: 글자 수 · PNG 바이트 수 · 파일 개수.
    public var logLength: Int {
        switch content {
        case .text(let s): s.count
        case .image(let png): png.count
        case .files(let urls): urls.count
        }
    }

    /// 저장 크기 상한 계산에 쓰는 대략적인 바이트 수.
    var byteSize: Int {
        switch content {
        case .text(let s): s.utf8.count
        case .image(let png): png.count
        case .files(let urls): urls.reduce(0) { $0 + $1.path.utf8.count }
        }
    }
}
