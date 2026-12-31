import Foundation
import Observation

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Shelf/Services/ShelfPersistenceService.swift (GPL-3.0):
//   Application Support 아래 선반 폴더에 항목 배열을 JSON 하나로 `.atomic` 저장하는 구조.
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Dropbox/FileShelfManager.swift (AGPL-3.0):
//   참조로 둘지 선반 폴더에 복사할지 나누는 구조, 새 항목을 앞에 넣는 순서, 복사본만 선반이 소유한다는 규칙.

/// 파일 선반. 기본은 원본을 가리키기만 하고, 복사본 모드면 선반 폴더에 복사해 둔다. 원본은 절대 지우거나 덮어쓰지 않는다.
@MainActor @Observable
public final class ShelfStore {
    public static let defaultDirectory: URL = URL.applicationSupportDirectory
        .appending(path: "achird notch/Shelf", directoryHint: .isDirectory)

    public private(set) var items: [ShelfItem] = []
    public enum IndexError: Error { case read, write }
    public private(set) var indexError: IndexError?

    private let directory: URL
    private let keepCopies: () -> Bool
    private let retentionHours: () -> Int?
    private let trash: (URL) throws -> Void
    private var hasUnsavedChanges = false
    private var fileURL: URL { directory.appendingPathComponent("shelf.json") }
    nonisolated private var copiesDirectory: URL { directory.appendingPathComponent("Files", isDirectory: true) }
    nonisolated private var promisesDirectory: URL { directory.appendingPathComponent(".promises", isDirectory: true) }

    /// `trash` 는 휴지통 이동(기본 `FileManager.trashItem`). 시험은 임시 폴더로 옮기는 가짜를 넣어 실제 휴지통에 남기지 않는다.
    /// `retentionHours` 는 복사본 보관 시간(`sweepExpired`). nil 이면 끔.
    public init(directory: URL, keepCopies: @escaping () -> Bool, retentionHours: @escaping () -> Int? = { nil },
                trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.directory = directory
        self.keepCopies = keepCopies
        self.retentionHours = retentionHours
        self.trash = trash
        try? load()
    }

    public func retryIndex() {
        guard indexError != nil, (try? load()) != nil else { return }
        if hasUnsavedChanges { try? save() }
    }

    /// 앱 열기로 받은 로컬 일반 파일만 통과시킨다. 폴더 안의 다른 파일은 찾지 않는다.
    public static func explicitFiles(in urls: [URL]) -> [URL] {
        urls.compactMap { url in
            guard url.isFileURL, url.host == nil || url.host == "" || url.host?.lowercased() == "localhost" else { return nil }
            let local = URL(fileURLWithPath: url.path(percentEncoded: false)).standardizedFileURL
            let type = try? local.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
            return type?.isRegularFile == true ? local : nil
        }
    }

    private func load() throws {
        let saved: [ShelfItem]
        do {
            let data = try Data(contentsOf: fileURL)
            saved = try JSONDecoder().decode([ShelfItem].self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            saved = []
        } catch {
            indexError = .read
            throw error
        }
        // 실패한 쓰기를 재시도할 때는 메모리 목록을 유지하되, 기존 파일이 읽히는지는 먼저 확인한다.
        if !hasUnsavedChanges, items != saved { items = saved }
        indexError = hasUnsavedChanges ? .write : nil
    }

    /// 파일 URL 은 파일 항목, 그 밖의 URL 은 링크 항목. 이미 있는 항목은 건너뛴다.
    /// 복사에 실패한 파일은 빼고 나머지를 넣은 뒤 첫 오류를 던진다.
    // shortcut: 복사는 메인 스레드에서 동기로 한다(같은 볼륨 APFS 는 clone 이라 즉시). 다른 볼륨의 큰 파일이 잦으면 백그라운드 복사 + TaskProgressCenter 로.
    /// 새로 넣은 수를 돌려준다.
    @discardableResult
    public func add(urls: [URL]) throws -> Int {
        try load()
        var firstError: Error?
        var added = 0
        var seen: [ShelfContent] = []
        var retired: [URL] = []
        let contents: [ShelfContent] = urls.map { $0.isFileURL ? .file($0.standardizedFileURL) : .link($0) }
        // 새 복사본이 사라진 옛 복사본의 이름을 이어받을 수 있어 하나라도 복사하기 전에 모두 정한다.
        for (content, renewal) in zip(contents, contents.map(renewal)) where !seen.contains(content) {
            seen.append(content)
            guard renewal != nil || !isOnShelf(content) else { continue }
            var item = ShelfItem(content: content)
            if case .file(let source) = content, isOwnCopy(source) {
                item.copyURL = source
            } else if case .file(let source) = content, keepCopies() {
                do {
                    try FileManager.default.createDirectory(at: copiesDirectory, withIntermediateDirectories: true)
                    // 선반 폴더 자체나 그 조상(`/`·홈 …)을 복사하면 자기 안으로 끝없이 복사한다.
                    guard !contains(copiesDirectory, in: source) else { throw POSIXError(.EINVAL) }
                    let name = source.lastPathComponent as NSString
                    let dest = FileNaming.uniqueURL(in: copiesDirectory, base: name.deletingPathExtension, ext: name.pathExtension)
                    try Self.copy(source, to: dest, trash: trash)
                    item.copyURL = dest
                } catch {
                    firstError = firstError ?? error
                    continue
                }
            }
            if let renewal { retired += drop(renewal) }
            items.insert(item, at: 0)
            added += 1
        }
        try save()
        retired.forEach { try? trash($0) }
        if let firstError { throw firstError }
        return added
    }

    /// 복사본 모드에서 대용량·외장 볼륨 파일 복사를 메인 스레드 밖에서 수행한다. 참조 모드에서는 즉시 추가한다.
    @discardableResult
    public func addAsync(urls: [URL]) async throws -> Int {
        guard keepCopies(), urls.contains(where: \.isFileURL) else {
            return try add(urls: urls)
        }
        try load()
        let copiesDir = copiesDirectory
        var toAdd: [ShelfContent] = []
        var renewals: [Renewal?] = [] // `toAdd` 와 짝. 새 복사본이 같은 이름으로 생기기 전에 본다.
        for url in urls {
            let content: ShelfContent = url.isFileURL ? .file(url.standardizedFileURL) : .link(url)
            let old = renewal(of: content)
            if old != nil || !isOnShelf(content), !toAdd.contains(content) {
                toAdd.append(content)
                renewals.append(old)
            }
        }
        guard !toAdd.isEmpty else { return 0 }

        let copied: [(content: ShelfContent, copyURL: URL?, error: Error?)] = await Task.detached(priority: .utility) {
            var results: [(ShelfContent, URL?, Error?)] = []
            for content in toAdd {
                guard case .file(let source) = content else {
                    results.append((content, nil, nil))
                    continue
                }
                if Self.isDirectChild(source, of: copiesDir) {
                    results.append((content, source, nil))
                    continue
                }
                do {
                    try FileManager.default.createDirectory(at: copiesDir, withIntermediateDirectories: true)
                    guard !Self.isSubpath(copiesDir, in: source) else { throw POSIXError(.EINVAL) }
                    let name = source.lastPathComponent as NSString
                    let dest = FileNaming.uniqueURL(in: copiesDir, base: name.deletingPathExtension, ext: name.pathExtension)
                    try Self.copy(source, to: dest) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
                    results.append((content, dest, nil))
                } catch {
                    results.append((content, nil, error))
                }
            }
            return results
        }.value

        var firstError: Error?
        var added = 0
        var retired: [URL] = []
        for (entry, old) in zip(copied, renewals) {
            if let error = entry.error {
                firstError = firstError ?? error
                continue
            }
            // 복사하는 사이 옛 항목이 빠졌으면 처음 담는 것과 같다.
            let renews = old.map { old in old.id == nil || items.contains { $0.id == old.id } } ?? false
            guard renews || !isOnShelf(entry.content) else {
                // 선반 안에 이미 있던 파일은 방금 만든 복사본이 아니므로 버리지 않는다.
                if let copy = entry.copyURL, entry.content != .file(copy) { try? trash(copy) }
                continue
            }
            var item = ShelfItem(content: entry.content)
            item.copyURL = entry.copyURL
            if let old { retired += drop(old) }
            items.insert(item, at: 0)
            added += 1
        }
        try save()
        retired.forEach { try? trash($0) }
        if let firstError { throw firstError }
        return added
    }

    /// 선반 복사본 폴더 바로 아래의 파일(용량 줄이기 결과 등)은 다시 복사하지 않고 그 파일 자체를 선반이 소유한다.
    private func isOwnCopy(_ url: URL) -> Bool { Self.isDirectChild(url, of: copiesDirectory) }

    nonisolated private static func isDirectChild(_ url: URL, of folder: URL) -> Bool {
        url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            == folder.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// 같은 항목이거나, 어느 항목이 이미 소유한 복사본이면 true. 한 파일을 두 항목이 가지면 하나를 뺄 때 다른 항목의 파일이 사라진다.
    private func isOnShelf(_ content: ShelfContent) -> Bool {
        items.contains { item in
            if item.content == content { return true }
            guard case .file(let url) = content, let copy = item.copyURL, isOwnCopy(url) else { return false }
            return copy.lastPathComponent == url.lastPathComponent
        }
    }

    /// 이미 담은 파일을 다시 담을 까닭이 있을 때 옛 항목을 어떻게 할지.
    private struct Renewal {
        /// 목록에서 뺄 옛 항목. nil 이면 옛 항목을 두고 하나 더 담는다.
        var id: UUID?
        /// 휴지통으로 보낼 옛 복사본. 이미 사라졌으면 nil.
        var copy: URL?
    }

    /// 복사본을 담은 뒤 원본이 고쳐졌거나 복사본이 사라졌으면 다시 담는다.
    /// 선반에서 고친 복사본과, 안을 고쳐도 표가 안 나는 폴더는 버리지 않고 옆에 새로 담는다.
    private func renewal(of content: ShelfContent) -> Renewal? {
        guard keepCopies(), case .file(let source) = content, let item = items.first(where: { $0.content == content }),
              let copy = item.copyURL, copy != source, let original = Self.status(source) else { return nil }
        guard let held = Self.status(copy) else { return Renewal(id: item.id) }
        // 다른 볼륨으로 복사하면 수정 시각이 2초 단위로 깎일 수 있다.
        guard original.modified.timeIntervalSince(held.modified) > 2 else { return nil }
        let untouched = held.isFile && held.modified.timeIntervalSince(item.added) <= 2
        return untouched ? Renewal(id: item.id, copy: copy) : Renewal()
    }

    /// 옛 항목을 목록에서만 빼고, 목록을 저장한 뒤 버릴 복사본을 돌려준다.
    private func drop(_ renewal: Renewal) -> [URL] {
        guard let index = items.firstIndex(where: { $0.id == renewal.id }) else { return [] }
        items.remove(at: index)
        return renewal.copy.map { isInsideCopiesDirectory($0) ? [$0] : [] } ?? []
    }

    private static func status(_ url: URL) -> (modified: Date, isFile: Bool)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path), let modified = a[.modificationDate] as? Date else { return nil }
        return (modified, a[.type] as? FileAttributeType == .typeRegular)
    }

    nonisolated private static func isSubpath(_ child: URL, in ancestor: URL) -> Bool {
        let a = ancestor.resolvingSymlinksInPath().standardizedFileURL.path
        let c = child.resolvingSymlinksInPath().standardizedFileURL.path
        return c == a || c.hasPrefix(a == "/" ? "/" : a + "/")
    }

    /// 받는 도중 앱이 끝나 남은 임시 폴더를 치운다. 앱이 뜰 때 한 번 부른다.
    public func clearPromiseStaging() { try? FileManager.default.removeItem(at: promisesDirectory) }

    /// 파일 약속 수신용 격리 임시 폴더를 선반과 같은 볼륨에 만든다.
    public nonisolated func makePromiseStagingDirectory() throws -> URL {
        let dir = promisesDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 임시 폴더에 받은 약속 파일을 이름 충돌 없이 선반 저장 폴더로 옮긴다.
    public nonisolated func adoptPromisedFile(at source: URL) throws -> URL {
        try FileManager.default.createDirectory(at: copiesDirectory, withIntermediateDirectories: true)
        let sanitized = (source.lastPathComponent as NSString).lastPathComponent
        let cleanName = (sanitized == "." || sanitized == "..") ? "" : sanitized
        let nsName = cleanName as NSString
        let base = nsName.deletingPathExtension
        let ext = nsName.pathExtension

        for _ in 0 ..< 32 {
            let dest = FileNaming.uniqueURL(in: copiesDirectory, base: base, ext: ext)
            // 같은 볼륨에서는 덮어쓰기 없는 원자적 이동으로 NFC 이름을 보존한다.
            let rc = source.withUnsafeFileSystemRepresentation { s in
                dest.withUnsafeFileSystemRepresentation { d in
                    renamex_np(s, d, UInt32(RENAME_EXCL))
                }
            }
            if rc == 0 { return dest }
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            if code == .EEXIST { continue }
            if code == .EXDEV {
                do {
                    try Self.copy(source, to: dest) { try FileManager.default.removeItem(at: $0) }
                    try? FileManager.default.removeItem(at: source)
                    return dest
                } catch let error as POSIXError where error.code == .EEXIST {
                    continue
                }
            }
            throw POSIXError(code)
        }
        throw POSIXError(.EEXIST)
    }

    /// 클립보드 이미지를 메인 스레드 밖에서 선반 폴더에 PNG로 저장하고 항목으로 넣는다.
    @discardableResult
    public func addImageData(_ png: Data, baseName: String = String(localized: "클립보드 이미지")) async throws -> URL {
        guard !png.isEmpty else { throw POSIXError(.EINVAL) }
        try load()
        let copiesDir = copiesDirectory
        let dest = try await Task.detached(priority: .utility) { () throws -> URL in
            try FileManager.default.createDirectory(at: copiesDir, withIntermediateDirectories: true)
            for _ in 0 ..< 32 {
                let candidate = FileNaming.uniqueURL(in: copiesDir, base: baseName, ext: "png")
                do {
                    try png.write(to: candidate, options: .withoutOverwriting)
                    return candidate
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                }
            }
            throw POSIXError(.EEXIST)
        }.value
        do {
            try add(urls: [dest])
            return dest
        } catch {
            if indexError == .read { try? FileManager.default.removeItem(at: dest) }
            throw error
        }
    }

    /// 새로 넣었으면 true.
    @discardableResult
    public func add(text: String) -> Bool {
        guard !text.isEmpty, (try? load()) != nil, !items.contains(where: { $0.content == .text(text) }) else { return false }
        items.insert(ShelfItem(content: .text(text)), at: 0)
        try? save()
        return true
    }

    /// 선반에서 뺀다. 복사본은 휴지통으로 보낸다(원본은 그대로). 휴지통으로 못 보내면 항목을 남기고 오류를 던진다.
    /// 복사본 폴더 밖을 가리키는 `copyURL`(손상된 shelf.json 등)은 파일을 건드리지 않고 항목만 뺀다.
    public func remove(_ id: UUID) throws {
        try load()
        try removeLoadedItem(id)
    }

    private func removeLoadedItem(_ id: UUID) throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if let copy = items[index].copyURL, isInsideCopiesDirectory(copy), FileManager.default.fileExists(atPath: copy.path) {
            try trash(copy)
        }
        items.remove(at: index)
        try save()
    }

    /// 보관 시간이 지난 복사본 항목의 id. 복사본이 있는 항목(복사본 모드)만 본다 — 경로로만 기억한 항목·텍스트·링크는
    /// 오래돼도 남는다. `hours` 가 nil·0 이하면 끔. 넣은 시각이 미래(시계가 뒤로 감)면 지나지 않은 것으로 본다.
    public static func expired(_ items: [ShelfItem], now: Date, hours: Int?) -> [UUID] {
        guard let hours, hours > 0 else { return [] }
        return items.filter { $0.copyURL != nil && now.timeIntervalSince($0.added) >= TimeInterval(hours) * 3600 }.map(\.id)
    }

    /// 보관 시간이 지난 복사본 항목을 뺀다(`remove` 와 같다: 복사본은 휴지통, 원본은 그대로). 뺀 개수를 돌려준다.
    /// 휴지통으로 못 보낸 항목은 남겨 다음 정리 때 다시 본다.
    @discardableResult
    public func sweepExpired(now: Date = Date()) -> Int { sweepExpiredCounts(now: now).removed }

    public struct SweepCounts: Equatable, Sendable {
        public let removed: Int
        /// 휴지통으로 못 보내 남긴 항목 수.
        public let failed: Int
    }

    /// `sweepExpired` 와 같고, 못 뺀 개수도 센다.
    public func sweepExpiredCounts(now: Date = Date()) -> SweepCounts {
        guard let hours = retentionHours(), hours > 0, (try? load()) != nil else {
            return SweepCounts(removed: 0, failed: 0)
        }
        let ids = Self.expired(items, now: now, hours: hours)
        let removed = ids.filter { (try? removeLoadedItem($0)) != nil }.count
        return SweepCounts(removed: removed, failed: ids.count - removed)
    }

    /// `folder` 가 `inner` 자신이거나 그 조상인지(링크를 푼 경로, 구성 요소 단위).
    private func contains(_ inner: URL, in folder: URL) -> Bool {
        inner.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            .starts(with: folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
    }

    /// 부모 경로의 링크는 풀어서 본다(`Files/<링크>/…` 가 링크 너머 원본을 가리킬 수 있다). 마지막 구성 요소는 풀지 않는다:
    /// 복사된 링크는 링크 자체가 휴지통으로 가야 한다. 양쪽을 똑같이 풀어 `/private` 접두사 차이도 없앤다.
    private func isInsideCopiesDirectory(_ url: URL) -> Bool {
        let url = url.standardizedFileURL
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let folder = copiesDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        return (parent + "/" + url.lastPathComponent).hasPrefix(folder + "/")
    }

    /// 파일 항목인데 가리키는 파일(복사본이 있으면 복사본)이 없으면 true.
    public func isMissing(_ i: ShelfItem) -> Bool {
        guard case .file = i.content, let url = resolvedURL(i) else { return false }
        return !FileManager.default.fileExists(atPath: url.path)
    }

    /// 파일은 복사본이 있으면 복사본, 없으면 원본. 링크는 그 URL. 텍스트는 nil.
    public func resolvedURL(_ i: ShelfItem) -> URL? {
        switch i.content {
        case .file(let url): i.copyURL ?? url
        case .link(let url): url
        case .text: nil
        }
    }

    /// 선택 순서와 무관하게 선반 표시 순서대로 보낸다. 하나라도 사라졌으면 부분 첨부하지 않는다.
    public func attachmentURLs(for ids: Set<UUID>) -> [URL]? {
        guard !ids.isEmpty else { return nil }
        var urls: [URL] = []
        for item in items where ids.contains(item.id) {
            guard case .file = item.content, !isMissing(item), let url = resolvedURL(item) else { return nil }
            urls.append(url)
        }
        return urls.count == ids.count ? urls : nil
    }

    /// APFS 면 clone, 아니면 복사. 대상이 있으면 실패한다(덮어쓰지 않음). `FileManager.copyItem` 은 NFC 이름을 NFD 로 바꿔 쓰지 않는다.
    nonisolated private static func copy(_ source: URL, to dest: URL, trash: (URL) throws -> Void) throws {
        let rc = source.withUnsafeFileSystemRepresentation { s in
            dest.withUnsafeFileSystemRepresentation { d in
                copyfile(s, d, nil, copyfile_flags_t(COPYFILE_CLONE | COPYFILE_RECURSIVE))
            }
        }
        guard rc != 0 else { return }
        let code = POSIXErrorCode(rawValue: errno) ?? .EIO
        // 폴더 복사가 중간에 실패해 남은 조각은 선반 폴더 안의 우리 것이므로 휴지통으로 보낸다.
        if code != .EEXIST { try? trash(dest) }
        throw POSIXError(code)
    }

    private func save() throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: fileURL, options: .atomic)
            hasUnsavedChanges = false
            indexError = nil
        } catch {
            // 저장할 목록은 메모리에 유지해 같은 상태로 재시도한다.
            hasUnsavedChanges = true
            indexError = .write
            throw error
        }
    }
}
