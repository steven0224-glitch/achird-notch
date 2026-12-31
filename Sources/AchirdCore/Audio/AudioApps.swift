import Foundation

/// 같은 주인으로 묶인 오디오 프로세스 객체들. tap 하나에 함께 들어간다.
public struct AudioApp: Sendable, Equatable, Identifiable {
    /// 주인 번들 ID, 또는 `AudioApps.webContentID`.
    public var id: String
    public var name: String
    /// objectID 오름차순.
    public var processes: [AudioProcessRecord]

    public init(id: String, name: String, processes: [AudioProcessRecord]) {
        self.id = id
        self.name = name
        self.processes = processes
    }

    /// 프로세스 하나라도 소리를 내고 있다.
    public var isRunningOutput: Bool { processes.contains { $0.isRunningOutput } }
}

/// 프로세스 → 앱 묶기와 화면 목록(설계 §5.3). 공개 정보만 쓴다.
public enum AudioApps {
    public static let ownBundleID = "local.achird.notch"
    public static let webContentID = "com.apple.WebKit"
    public static let webContentName = String(localized: "웹 콘텐츠 (Safari 등)")
    public static let maxParentHops = 4
    /// 긴 것부터 맞춘다.
    public static let helperSuffixes = [".helper.Renderer", ".helper.GPU", ".helper.Plugin", ".helper"]

    private static let excludedPrefixes = ["com.apple.audio"]
    private static let excludedIDs: Set<String> = [ownBundleID, "com.apple.mediaremoted"]

    /// 목록에 넣지 않을 번들 ID: 우리 자신, 빈 것, 오디오 시스템 데몬.
    public static func isExcluded(bundleID: String) -> Bool {
        bundleID.isEmpty || excludedIDs.contains(bundleID) || excludedPrefixes.contains { bundleID.hasPrefix($0) }
    }

    /// 빼지 않은 프로세스 객체는 정확히 한 앱에 들어간다. 결과는 id 순.
    public static func group(_ processes: [AudioProcessRecord], running: [RunningAppRecord],
                             parents: [Int32: Int32], ownPID: Int32) -> [AudioApp] {
        let byPID = Dictionary(running.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let byBundle = Dictionary(running.map { ($0.bundleID, $0) }, uniquingKeysWith: { a, _ in a })
        // 우리 앱은 LSUIElement(.accessory)라 아래 `owner` 의 부모 사슬(일반 앱만 봄)로는 닿지 않는다. pid 로 따로 본다.
        func descendsFromUs(_ pid: Int32) -> Bool {
            var pid = pid
            for _ in 0..<maxParentHops {
                guard let parent = parents[pid] else { return false }
                if parent == ownPID { return true }
                pid = parent
            }
            return false
        }
        var apps: [String: AudioApp] = [:]
        for p in processes where p.pid != ownPID && !descendsFromUs(p.pid) && !isExcluded(bundleID: p.bundleID) {
            let (id, name) = owner(of: p, byPID: byPID, byBundle: byBundle, parents: parents)
            // 부모 사슬이 우리에게 닿는 자식 프로세스도 우리 자신이다.
            guard id != ownBundleID else { continue }
            var app = apps[id] ?? AudioApp(id: id, name: name, processes: [])
            // 이름 대신 번들 ID 를 쓴 것은 같은 앱의 다른 프로세스가 진짜 이름을 주면 바꾼다(HAL 순서와 무관하게).
            if app.name == id { app.name = name }
            app.processes.append(p)
            apps[id] = app
        }
        return apps.values
            .map { AudioApp(id: $0.id, name: $0.name, processes: $0.processes.sorted { $0.objectID < $1.objectID }) }
            .sorted { $0.id < $1.id }
    }

    /// 소리 내는 앱과 볼륨·음소거를 바꿔 둔 앱. 소리 내는 앱 먼저, 그다음 이름순, 이름이 같으면 id 순(새로 읽어도 줄이 안 바뀐다).
    public static func visible(_ apps: [AudioApp], adjusted: Set<String>) -> [AudioApp] {
        apps.filter { $0.isRunningOutput || adjusted.contains($0.id) }
            .sorted { a, b in
                if a.isRunningOutput != b.isRunningOutput { return a.isRunningOutput }
                let order = a.name.localizedStandardCompare(b.name)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            }
    }

    /// 설계 §5.3 순서, 처음 맞는 것.
    private static func owner(of p: AudioProcessRecord, byPID: [Int32: RunningAppRecord],
                              byBundle: [String: RunningAppRecord], parents: [Int32: Int32]) -> (String, String) {
        func named(_ app: RunningAppRecord) -> (String, String) {
            let id = app.bundleID.isEmpty ? p.bundleID : app.bundleID
            return (id, app.name.isEmpty ? id : app.name)
        }
        if let app = byPID[p.pid], app.isRegular { return named(app) }
        if let suffix = helperSuffixes.first(where: { p.bundleID.hasSuffix($0) }),
           let app = byBundle[String(p.bundleID.dropLast(suffix.count))] {
            return named(app)
        }
        var pid = p.pid
        for _ in 0..<maxParentHops {
            guard let parent = parents[pid] else { break }
            if let app = byPID[parent], app.isRegular { return named(app) }
            pid = parent
        }
        if p.bundleID.hasPrefix(webContentID + ".") { return (webContentID, webContentName) }
        return (p.bundleID, p.bundleID)
    }
}
