import Foundation

/// 폴더에 새로 생긴 파일 가운데 다 받은 다운로드와 캡처를 가려낸다. 목록과 시각만 다루고 디스크는 부르는 쪽이 읽는다.
public struct FolderInbox: Sendable {
    public enum Kind: Sendable, Equatable { case capture, download }

    public struct Entry: Sendable, Equatable {
        public let name: String
        public let inode: UInt64
        public let size: Int64
        /// 만들거나 고친 때 가운데 늦은 쪽. 옮겨도 바뀌지 않는다.
        public let born: Date?
        public init(name: String, inode: UInt64, size: Int64, born: Date? = nil) {
            self.name = name; self.inode = inode; self.size = size; self.born = born
        }
    }

    public struct Arrival: Sendable, Equatable {
        public let name: String
        public let kind: Kind
    }

    private struct Candidate { var size: Int64; var looks: Int; var at: Date }

    private var knownNames: Set<String>
    private var knownInodes: Set<UInt64>
    private var candidates: [UInt64: Candidate] = [:]
    /// 받는 중 이름으로 본 파일과, 직전에 받는 중이던 최종 이름. 다 받으면 같은 이름의 옛 파일을 덮어써도 새 파일이다.
    private var partialInodes: Set<UInt64>
    private var partialBases: Set<String>
    /// 표식(xattr)은 파일이 생긴 뒤 조금 늦게 붙을 수 있다. 1초 간격으로 이만큼 보고 없으면 보통 파일로 친다.
    static let patience = 4
    /// 이보다 짧은 사이에 두 번 본 크기는 견주지 않는다. 쓰는 중인 파일도 잠깐은 크기가 같다.
    static let settleInterval: TimeInterval = 0.9
    /// 처음 봤을 때 만든 지 이보다 오래됐으면 다른 폴더에서 옮겨 온 파일이다.
    static let freshness: TimeInterval = 600

    /// 켤 때 이미 있던 파일은 알리지 않는다.
    public init(existing: [Entry]) {
        let done = existing.filter { !Self.isPartial($0.name) }
        knownNames = Set(done.map(\.name))
        knownInodes = Set(done.map(\.inode))
        let partials = existing.filter { Self.isPartial($0.name) }
        partialInodes = Set(partials.filter { !$0.name.hasPrefix(".") }.map(\.inode))
        partialBases = Set(partials.map { Self.base($0.name) })
    }

    /// - Parameter kind: 새 파일에 붙은 표식. 새 파일에만 부른다.
    /// - Returns: 다 받은 파일들, 그리고 1초 뒤 다시 볼 파일이 남았는가.
    /// - Parameter stamped: 받은 때 표식. 만든 때가 오래된 새 파일에만 부른다(보낸 쪽 날짜를 지키는 AirDrop 등).
    public mutating func scan(_ entries: [Entry], at now: Date, kind: (String) -> Kind?,
                              stamped: (String) -> Date? = { _ in nil }) -> (arrivals: [Arrival], again: Bool) {
        let names = Set(entries.map(\.name))
        knownNames.formIntersection(names)
        var arrivals: [Arrival] = []
        var next: [UInt64: Candidate] = [:]
        let partials = entries.filter { Self.isPartial($0.name) }
        let bases = Set(partials.map { Self.base($0.name) })
        partialInodes.formIntersection(entries.map(\.inode))
        // 숨김 임시 파일은 앱이 옛 파일을 고쳐 저장할 때도 쓴다.
        partialInodes.formUnion(partials.filter { !$0.name.hasPrefix(".") }.map(\.inode))
        defer { partialBases = bases }
        for entry in entries where !Self.isPartial(entry.name) {
            let seen = candidates[entry.inode]
            let received = seen != nil || partialInodes.contains(entry.inode)
            // 이름을 바꾼 옛 파일은 inode 가, 고쳐 저장한 옛 파일은 이름이 남는다.
            // 다른 폴더에서 옮겨 온 파일은 만든 때가 오래됐다.
            func isOld(_ date: Date?) -> Bool { date.map { now.timeIntervalSince($0) > Self.freshness } ?? false }
            if !received, knownInodes.contains(entry.inode) || knownNames.contains(entry.name)
                || (!partialBases.contains(entry.name) && isOld(entry.born) && isOld(stamped(entry.name) ?? entry.born)) {
                knownNames.insert(entry.name)
                knownInodes.insert(entry.inode)
                continue
            }
            // 받는 동안 같은 이름의 빈 파일을 먼저 두는 브라우저가 있다. 끝나면 폴더가 다시 바뀐다.
            if entry.size == 0, bases.contains(entry.name) { continue }
            if let seen, now.timeIntervalSince(seen.at) < Self.settleInterval {
                next[entry.inode] = seen
                continue
            }
            let looks = (seen?.looks ?? 0) + 1
            let settled = entry.size > 0 && seen?.size == entry.size
            if settled, let kind = kind(entry.name) {
                arrivals.append(Arrival(name: entry.name, kind: kind))
            } else if looks <= Self.patience || (seen.map { $0.size != entry.size } ?? false) {
                next[entry.inode] = Candidate(size: entry.size, looks: looks, at: now)
                continue
            }
            knownNames.insert(entry.name)
            knownInodes.insert(entry.inode)
            partialInodes.remove(entry.inode)
        }
        candidates = next
        return (arrivals, !next.isEmpty)
    }

    static let partialSuffixes = ["crdownload", "download", "part", "partial", "opdownload", "tmp"]

    static func isPartial(_ name: String) -> Bool {
        name.hasPrefix(".") || partialSuffixes.contains((name as NSString).pathExtension.lowercased())
    }

    /// 받는 중 이름의 최종 이름: `a.zip.crdownload` → `a.zip`.
    private static func base(_ name: String) -> String { (name as NSString).deletingPathExtension }

    // MARK: 디스크

    /// 폴더의 항목들. 내용은 열지 않는다. 권한이 없으면 던진다.
    public static func entries(in folder: URL) throws -> [Entry] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { name in
            var info = stat()
            guard lstat(folder.appending(path: name).path, &info) == 0 else { return nil }
            let directory = info.st_mode & S_IFMT == S_IFDIR
            guard directory || info.st_mode & S_IFMT == S_IFREG else { return nil }
            return Entry(name: name, inode: info.st_ino, size: directory ? 1 : Int64(info.st_size),
                         born: Date(timeIntervalSince1970: TimeInterval(max(info.st_birthtimespec.tv_sec, info.st_mtimespec.tv_sec))))
        }
    }

    /// macOS 가 캡처에, 브라우저가 받은 파일에 붙이는 표식.
    public static func kind(of url: URL) -> Kind? {
        func has(_ name: String) -> Bool { getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0 }
        if has("com.apple.metadata:kMDItemIsScreenCapture") { return .capture }
        return has("com.apple.quarantine") || has("com.apple.metadata:kMDItemWhereFroms") ? .download : nil
    }

    /// 격리 표식(`깃발;16진 시각;앱;id`)에 적힌 받은 때.
    public static func stamped(_ url: URL) -> Date? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = getxattr(url.path, "com.apple.quarantine", &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        guard count > 0 else { return nil }
        let fields = String(decoding: buffer.prefix(count), as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        guard fields.count > 1, let seconds = UInt32(fields[1], radix: 16) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    /// 캡처가 저장되는 폴더. 정하지 않았으면 데스크탑.
    public static func captureFolder(location: String?, home: URL = .homeDirectory) -> URL {
        guard let location, !location.isEmpty else { return home.appending(path: "Desktop", directoryHint: .isDirectory) }
        let path = location.hasPrefix("~") ? home.path + location.dropFirst() : location
        return URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
    }
}
