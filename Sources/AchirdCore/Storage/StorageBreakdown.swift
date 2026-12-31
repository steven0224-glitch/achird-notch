import Darwin
import Foundation

/// 저장공간 막대의 칸. 순서가 곧 막대와 범례의 순서다.
public enum StorageKind: String, Codable, CaseIterable, Sendable {
    case apps, appData, documents, photos, developer, system, macOS

    public var title: String {
        switch self {
        case .apps: String(localized: "kind.apps", defaultValue: "앱")
        case .appData: String(localized: "앱 데이터")
        case .documents: String(localized: "kind.documents", defaultValue: "문서")
        case .photos: String(localized: "사진")
        case .developer: String(localized: "개발·AI")
        case .system: String(localized: "시스템")
        case .macOS: "macOS"
        }
    }
}

/// 디스크를 한 번 훑어 구한 종류별 크기. `system` 은 직접 구하지 않고 쓴 용량에서 나머지를 뺀 값이다.
public struct StorageBreakdown: Codable, Equatable, Sendable {
    public struct Part: Equatable, Sendable, Identifiable {
        public var kind: StorageKind
        public var bytes: Int64
        public var id: StorageKind { kind }
    }

    /// 종류 안에서 큰 폴더 하나(정리 창의 폴더 목록).
    public struct Folder: Codable, Equatable, Sendable, Identifiable {
        public var kind: StorageKind
        public var path: String
        public var bytes: Int64
        public var id: String { path }
    }

    public static let foldersPerKind = 15

    public var measured: [StorageKind: Int64]
    /// 종류마다 큰 것부터 `foldersPerKind` 개까지.
    public var folders: [Folder]
    public var date: Date
    /// 구할 때 쓰고 있던 용량.
    public var used: Int64
    /// 전체 디스크 접근 없이 구했으면 false. 문서·사진·앱 데이터는 빠지고 나머지 칸에 섞인다.
    public var fullAccess: Bool

    public init(measured: [StorageKind: Int64], folders: [Folder] = [], date: Date, used: Int64 = 0, fullAccess: Bool) {
        self.measured = measured
        self.folders = folders
        self.date = date
        self.used = used
        self.fullAccess = fullAccess
    }

    public func title(_ kind: StorageKind) -> String { kind == .system && !fullAccess ? String(localized: "그 밖") : kind.title }

    /// 지금 쓴 용량에 맞춘 칸들. 훑은 뒤 많이 지워 합이 `used` 를 넘으면 비율대로 줄인다.
    public func parts(used: Int64) -> [Part] {
        let sum = measured.values.reduce(0, +)
        let scale = sum > used ? Double(max(0, used)) / Double(sum) : 1
        return StorageKind.allCases.compactMap { kind in
            let bytes = kind == .system ? max(0, used - sum) : Int64(Double(measured[kind] ?? 0) * scale)
            return bytes > 0 ? Part(kind: kind, bytes: bytes) : nil
        }
    }

    /// 다시 구할 때인지. 디스크를 다 훑는 일이라 하루가 지나도 쓴 용량이 5GB 넘게 달라졌을 때만 하고, 그대로여도 이레에 한 번은 한다.
    public func isStale(now: Date, used: Int64, fullAccess: Bool) -> Bool {
        let age = now.timeIntervalSince(date)
        if fullAccess != self.fullAccess || age < 0 || age >= 7 * 86_400 { return true }
        return age >= 86_400 && abs(used - self.used) >= 5_000_000_000
    }

    // MARK: 훑기

    /// 호출한 스레드에서 동기로 돈다(파일 300만 개에 1분쯤). 취소되면 nil.
    /// `fullAccess` 가 false 면 읽을 때 시스템이 권한을 묻는 곳(문서·사진·다른 앱의 데이터)에는 손대지 않는다.
    public static func measure(home: URL, root: String = "", systemVolumes: [String] = ["/", "/System/Volumes/Preboot"],
                               fullAccess: Bool, smallestFolder: Int64 = 50_000_000, now: Date = Date(), isCancelled: () -> Bool) -> StorageBreakdown? {
        var measured: [StorageKind: Int64] = [.macOS: systemVolumes.reduce(0) { $0 + volumeUsed($1) }]
        var folders: [Folder] = []
        for (kind, path) in targets(home: home.path, root: root, fullAccess: fullAccess) {
            guard let bytes = StorageScanner.allocatedBytes(atPath: path, isCancelled: isCancelled) else { return nil }
            measured[kind, default: 0] += bytes
            if kind != .macOS, bytes >= smallestFolder { folders.append(Folder(kind: kind, path: path, bytes: bytes)) }
        }
        let largest = Dictionary(grouping: folders, by: \.kind).values.flatMap { $0.sorted { $0.bytes > $1.bytes }.prefix(foldersPerKind) }
        return StorageBreakdown(measured: measured, folders: largest.sorted { $0.bytes > $1.bytes }, date: now, fullAccess: fullAccess)
    }

    static func targets(home: String, root: String, fullAccess: Bool) -> [(StorageKind, String)] {
        func children(_ dir: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] }
        var out: [(StorageKind, String)] = [
            (.developer, root + "/Library/Developer"), (.developer, root + "/usr/local"),
        ]
        out += children(root + "/opt").map { (.developer, root + "/opt/" + $0) }
        out += children(root + "/Applications").map { (.apps, root + "/Applications/" + $0) }
        let assets = root + "/System/Volumes/Data/System/Library/AssetsV2"
        for name in children(assets) {
            let developer = ["SimulatorRuntime", "MetalToolchain", "AppleDeveloperDocumentation"].contains { name.contains($0) }
            out.append((developer ? .developer : .macOS, assets + "/" + name))
        }
        for name in children(home) where name != ".Trash" && name != "Library" {
            let kind: StorageKind = switch name {
            case "Applications": .apps
            case "Pictures": .photos
            case "Developer": .developer
            default: name.hasPrefix(".") ? .developer : .documents // 숨김 폴더는 거의 다 개발·AI 도구가 만든다.
            }
            if fullAccess || kind == .developer || kind == .apps { out.append((kind, home + "/" + name)) }
        }
        for name in children(home + "/Library") where name != "Metadata" { // Metadata 는 Spotlight 색인이라 시스템 몫이다.
            let kind: StorageKind = switch name {
            case "Developer": .developer
            case "CloudStorage", "Mobile Documents": .documents
            default: .appData
            }
            guard fullAccess || kind == .developer else { continue }
            let path = home + "/Library/" + name
            // 여러 앱이 모인 폴더는 한 단계 들어가야 무엇이 큰지 보인다.
            if ["Containers", "Group Containers", "Application Support", "Caches", "CloudStorage", "Developer"].contains(name) {
                out += children(path).map { (kind, path + "/" + $0) }
            } else {
                out.append((kind, path))
            }
        }
        return out
    }

    /// 그 볼륨 하나가 쓰는 바이트. `statfs` 는 APFS 컨테이너 전체를 돌려주므로 볼륨 속성으로 읽는다.
    static func volumeUsed(_ path: String) -> Int64 {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_SPACEUSED)
        var reply = [UInt8](repeating: 0, count: 12) // 길이 UInt32 + 값 Int64
        guard getattrlist(path, &request, &reply, reply.count, 0) == 0 else { return 0 }
        return reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
    }
}

/// `~/Library` 안의 폴더 이름에서 앱을 찾을 실마리.
public struct StorageFolderName: Equatable, Sendable {
    /// 팀 ID("UBF8T346G9.")와 "group." 을 뗀 이름.
    public let plain: String
    /// 이름이 번들 ID 꼴이면 긴 것부터(`com.x.app.ShipIt` → `com.x.app`). 회사 이름만 남는 두 마디는 넣지 않는다.
    public let bundleIDs: [String]

    public init(_ folder: String) {
        var parts = folder.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count > 1, parts[0].count == 10, parts[0].allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) { parts.removeFirst() }
        if parts.count > 1, parts[0] == "group" || parts[0] == "groups" { parts.removeFirst() }
        plain = parts.joined(separator: ".")
        bundleIDs = parts.count < 3 ? [] : (3...parts.count).reversed().map { parts.prefix($0).joined(separator: ".") }
    }
}
