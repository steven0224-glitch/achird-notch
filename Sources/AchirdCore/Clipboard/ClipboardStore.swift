import CryptoKit
import Foundation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Clipboard/ClipboardSecureStore.swift (AGPL-3.0):
//   기록을 디스크에 암호화해 두고 `.atomic` 으로 쓰는 구조와 기록이 없으면 파일을 지우는 방식. Sapphire 는 항목마다 파일과
//   AES 색인을 두지만 여기서는 JSON → ChaChaPoly 봉인 → 파일 하나로 단순화했다.

/// 클립보드 기록의 암호화 저장소. 항목 전체를 JSON → ChaChaPoly 로 봉인해 `history.sealed` 한 파일에 원자적으로 쓴다.
/// 키를 얻지 못하거나 파일을 열지 못하면 던질 뿐, 평문을 쓰거나 읽지 못한 기록 위에 덮어쓰지 않는다.
public actor ClipboardStore {
    /// 이미지가 쌓여 매번 통째로 다시 봉인하는 파일이 한없이 커지지 않게 하는 총량 상한.
    public static let defaultMaxBytes = 64 * 1024 * 1024
    /// `~/Library/Application Support/achird notch/Clipboard`
    public static let defaultDirectory: URL = URL.applicationSupportDirectory
        .appending(path: "achird notch/Clipboard", directoryHint: .isDirectory)

    private let fileURL: URL
    private let keys: SymmetricKeyProvider
    private var maxItems: Int
    private let maxBytes: Int
    private var cache: [ClipboardItem]?

    public init(directory: URL, keys: SymmetricKeyProvider, maxItems: Int, maxBytes: Int = ClipboardStore.defaultMaxBytes) {
        fileURL = directory.appending(path: "history.sealed")
        self.keys = keys
        self.maxItems = maxItems
        self.maxBytes = maxBytes
    }

    /// 다음 `append` 부터 적용할 최대 항목 수(설정이 바뀔 때).
    public func setMaxItems(_ n: Int) { maxItems = n }

    public func load() throws -> [ClipboardItem] {
        let items = try readFromDisk()
        cache = items
        return items
    }

    /// 가장 앞에 더하고, 고정 항목에 우선하여 보관 공간을 배정한다.
    public func append(_ item: ClipboardItem) throws -> [ClipboardItem] {
        let current = try cache ?? readFromDisk()
        let next = Self.inserting(item, into: current, maxItems: maxItems, maxBytes: maxBytes)
        try write(next)
        cache = next
        return next
    }

    @discardableResult
    func setPinned(_ pinned: Bool, for id: UUID) throws -> ClipboardItem {
        var items = try cache ?? readFromDisk()
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        guard items[index].canPin, items[index].isPinned != pinned else { return items[index] }
        ClipboardItem.setPinned(pinned, at: index, in: &items)
        try write(items)
        cache = items
        return items[index]
    }

    /// 여러 번 고정/해제한 중 일부 쓰기가 실패하면 마지막으로 저장된 상태를 화면에 돌려준다.
    func savedItem(for id: UUID) -> ClipboardItem? { cache?.first { $0.id == id } }

    @discardableResult
    func movePinned(_ id: UUID, before nextID: UUID?) throws -> Bool {
        var items = try cache ?? readFromDisk()
        guard ClipboardItem.movePinned(id, before: nextID, in: &items) else { return false }
        try write(items)
        cache = items
        return true
    }

    @discardableResult
    func removeItem(id: UUID) throws -> (remaining: [ClipboardItem], removal: ClipboardRemoval?) {
        var items = try cache ?? readFromDisk()
        guard let removal = ClipboardRemoval(id: id, in: items) else { return (items, nil) }
        items.removeAll { $0.id == id }
        if items.isEmpty {
            try clear()
        } else {
            try write(items)
            cache = items
        }
        return (items, removal)
    }

    @discardableResult
    func restore(_ removal: ClipboardRemoval, maxItems: Int) throws -> [ClipboardItem] {
        let current = try cache ?? readFromDisk()
        let restored = try removal.restoring(in: current, maxItems: maxItems, maxBytes: maxBytes)
        try write(restored)
        cache = restored
        return restored
    }

    /// 읽을 수 없는 파일에는 고정 항목이 있을 수 있으므로 그대로 두고 오류를 돌려준다.
    func clearRecent() throws -> [ClipboardItem] {
        let items = try cache ?? readFromDisk()
        let pins = items.filter(\.isPinned)
        if pins.isEmpty {
            try clear()
        } else if pins.count != items.count {
            try write(pins)
        }
        cache = pins
        return pins
    }

    /// 파일을 지운다. 키가 남아 있는 한 휴지통의 사본도 열리므로 휴지통을 거치지 않고 바로 지운다.
    public func clear() throws {
        do { try FileManager.default.removeItem(at: fileURL) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
        cache = []
    }

    /// 저장소와 메모리 기록이 같은 규칙을 쓰도록 순수 함수로 둔다.
    static func inserting(_ item: ClipboardItem, into items: [ClipboardItem], maxItems: Int, maxBytes: Int) -> [ClipboardItem] {
        var result = items
        if let index = items.firstIndex(where: { $0.isPinned && $0.content == item.content }) {
            var existing = result.remove(at: index)
            existing.date = item.date
            result.insert(existing, at: 0)
        } else if result.first?.content == item.content {
            result[0].date = item.date
        } else {
            result.insert(item, at: 0)
            if item.isPinned {
                result[0].isPinned = false
                ClipboardItem.setPinned(true, at: 0, in: &result)
            }
        }
        return retained(result, maxItems: maxItems, maxBytes: maxBytes)
    }

    static func retained(_ items: [ClipboardItem], maxItems: Int, maxBytes: Int) -> [ClipboardItem] {
        let pins = items.filter(\.isPinned)
        var slots = max(1, maxItems) - pins.count
        var remainingBytes = maxBytes - pins.reduce(0) { $0 + $1.byteSize }
        var hasKeptItem = !pins.isEmpty
        return items.filter { item in
            if item.isPinned { return true }
            guard slots > 0 else { return false }
            let bytes = item.byteSize
            guard bytes <= remainingBytes || !hasKeptItem else {
                // 고정이 없을 때는 종전대로 가장 최근의 연속된 기록을 보관한다.
                if pins.isEmpty { slots = 0 }
                return false
            }
            hasKeptItem = true
            slots -= 1
            remainingBytes -= bytes
            return true
        }
    }

    private func readFromDisk() throws -> [ClipboardItem] {
        let sealed: Data
        do { sealed = try Data(contentsOf: fileURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        let json = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: keys.key())
        var items = try JSONDecoder().decode([ClipboardItem].self, from: json)
        ClipboardItem.assignMissingPinOrder(in: &items)
        return items
    }

    private func write(_ items: [ClipboardItem]) throws {
        let json = try JSONEncoder().encode(items)
        let sealed = try ChaChaPoly.seal(json, using: keys.key()).combined
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try sealed.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
