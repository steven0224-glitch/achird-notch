import AchirdCore
import AppKit
import ApplicationServices
import Observation
import SQLite3

/// ChatGPT·Gemini 앱에서 나눈 일반 채팅의 목록. 두 앱이 이 Mac 에 남긴 목록 표를 읽기 전용으로 보고, 대화 내용·로그인·쿠키는 읽지 않는다.
/// Gemini 는 표의 제목을 암호화해 두므로 풀지 않는다. 앱 창이 떠 있을 때 옆줄에 보이는 제목을 손쉬운 사용으로 읽어 이 Mac 에만 적어 둔다.
@MainActor @Observable
final class ChatThreads {
    nonisolated private static let limit = 40

    private(set) var rows: [ChatThread] = []
    /// 앱이 목록을 남긴 적이 있다.
    private(set) var exists = false
    /// 처음 보이는 줄에 제목이 거의 없다. 한두 줄만 비면 안내를 붙이지 않는다.
    var needsTitles: Bool {
        let first = rows.prefix(WidgetHeights.chatMaxRows)
        return first.count { $0.title == nil } * 2 > first.count
    }

    @ObservationIgnored let ai: WidgetID
    @ObservationIgnored private var stamp: [GeminiFileStamp?]?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var titles: [String: String]?
    @ObservationIgnored private var looked = Date.distantPast

    init?(_ ai: WidgetID) {
        guard ai == .gpt || ai == .gemini else { return nil }
        self.ai = ai
        exists = Self.database(ai) != nil
    }

    var bundleIDs: [String] { ai == .gpt ? CodexApp.bundleIDs : [GeminiChatApp.bundleID] }

    /// 파일이 그대로면 표를 다시 읽지 않는다.
    func refresh() {
        guard !reading else { return }
        guard let url = Self.database(ai) else { (rows, exists) = ([], false); return }
        exists = true
        let next = GeminiFileStamp.database(url), ai = ai
        let changed = next != stamp
        // 옆줄에 없는 옛 대화의 제목은 다시 봐도 나오지 않는다. 안내를 띄운 동안만 자주 본다.
        let look = ai == .gemini && (changed || needsTitles || (rows.contains { $0.title == nil } && looked.timeIntervalSinceNow < -60))
        guard changed || look else { return }
        reading = true
        if look { looked = .now }
        Task {
            var read = rows
            if changed, let fresh = await Task.detached(priority: .userInitiated, operation: { Self.read(ai, url) }).value {
                read = fresh
                stamp = next
            }
            // 표를 읽지 못해 빈 목록이면 적어 둔 제목을 지우지 않는다.
            if ai == .gemini, !read.isEmpty { read = await named(read, look: look) }
            if read != rows { rows = read }
            reading = false
        }
    }

    func open(_ thread: ChatThread?) {
        guard let app = bundleIDs.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let link = thread.flatMap({ ChatThread.link(ai, id: $0.id) }) {
            NSWorkspace.shared.open([link], withApplicationAt: app, configuration: config)
        } else {
            NSWorkspace.shared.openApplication(at: app, configuration: config)
        }
    }

    // MARK: 목록 표

    nonisolated private static func database(_ ai: WidgetID) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard ai == .gemini else {
            let url = home.appending(path: ".codex/sqlite/codex.db", directoryHint: .notDirectory)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        // 계정마다 폴더가 하나다. 마지막에 쓴 계정을 본다.
        let root = home.appending(path: "Library/Caches/\(GeminiChatApp.bundleID)/Gemini", directoryHint: .isDirectory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .map { root.appending(path: "\($0)/ChatInfo2.store", directoryHint: .notDirectory) }
            .compactMap { url in GeminiFileStamp.database(url).compactMap { $0?.mtime }.max().map { (url, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    nonisolated private static func read(_ ai: WidgetID, _ url: URL) -> [ChatThread]? {
        guard let db = AgentDisk.openReadOnly(url) else { return nil }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        // Core Data 의 시각은 2001년부터 센다.
        let sql = ai == .gpt ? """
        SELECT t.thread_id, substr(t.display_title, 1, 300), t.source_updated_at
        FROM local_thread_catalog t JOIN local_thread_catalog_hosts h ON h.host_id = t.host_id
        WHERE h.host_kind = 'chatgpt' AND t.missing_candidate = 0 ORDER BY t.source_updated_at DESC LIMIT \(limit)
        """ : """
        SELECT ZROBINCONVERSATIONID, '', ZLASTUPDATEDTIME + 978307200
        FROM ZCHATINFOSTOREDMODEL WHERE ZROBINCONVERSATIONID <> '' ORDER BY ZLASTUPDATEDTIME DESC LIMIT \(limit)
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        var out: [ChatThread] = [], code = sqlite3_step(stmt)
        while code == SQLITE_ROW {
            let id = AgentDisk.columnText(stmt, 0)
            if ChatThread.link(ai, id: id) != nil {
                out.append(ChatThread(id: id, title: AgentDisk.columnText(stmt, 1), updated: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))))
            }
            code = sqlite3_step(stmt)
        }
        return code == SQLITE_DONE ? out : nil
    }

    // MARK: Gemini 제목

    private static let titlesURL = URL.applicationSupportDirectory.appending(path: "achird notch/gemini-chats.json", directoryHint: .notDirectory)

    private func named(_ threads: [ChatThread], look: Bool) async -> [ChatThread] {
        var known = titles ?? (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: Self.titlesURL))) ?? [:]
        let before = known
        if look { known.merge(await GeminiChatApp.visibleTitles()) { $1 } }
        let ids = Set(threads.map(\.id))
        known = known.filter { ids.contains($0.key) }
        titles = known
        if known != before, let data = try? JSONEncoder().encode(known) {
            try? data.write(to: Self.titlesURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.titlesURL.path)
        }
        return threads.map { ChatThread(id: $0.id, title: known[$0.id], updated: $0.updated) }
    }
}

/// Google 의 Gemini 앱(Antigravity 가 아니다).
enum GeminiChatApp {
    static let bundleID = "com.google.GeminiMacOS"

    /// 열려 있는 창의 옆줄에 보이는 대화 제목. 앱이 꺼졌거나 권한이 없으면 빈 값.
    static func visibleTitles() async -> [String: String] {
        guard AXIsProcessTrusted(),
              let pid = await MainActor.run(body: { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }?.processIdentifier })
        else { return [:] }
        return await Task.detached(priority: .utility) {
            let deadline = ContinuousClock.now + .milliseconds(650)
            func value(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
                guard ContinuousClock.now < deadline else { return nil }
                AXUIElementSetMessagingTimeout(node, 0.07)
                var out: CFTypeRef?
                return AXUIElementCopyAttributeValue(node, name as CFString, &out) == .success ? out : nil
            }
            var found: [String: String] = [:]
            /// 창 → 옆줄 목록 → 줄 → 단추. 대화 본문 쪽 가지는 목록(AXOutline)이 아니라 들어가지 않는다.
            func walk(_ node: AXUIElement, depth: Int, inList: Bool) {
                guard depth > 0, found.count < 60 else { return }
                let role = value(node, kAXRoleAttribute) as? String
                if role == kAXButtonRole as String {
                    let prefix = "sidebar.conversation."
                    guard inList, let id = value(node, kAXIdentifierAttribute) as? String, id.hasPrefix(prefix),
                          let title = value(node, kAXDescriptionAttribute) as? String, !title.isEmpty else { return }
                    found[String(id.dropFirst(prefix.count))] = String(title.prefix(300))
                    return
                }
                guard inList || [kAXWindowRole, kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole, kAXOutlineRole].contains(role ?? "") else { return }
                let list = inList || role == kAXOutlineRole as String
                for child in value(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth: depth - 1, inList: list) }
            }
            for window in value(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? [] { walk(window, depth: 10, inList: false) }
            return found
        }.value
    }
}
