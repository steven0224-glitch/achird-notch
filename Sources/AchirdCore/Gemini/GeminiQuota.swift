import Foundation

/// Antigravity CLI 의 `agy usage --json` 이 알려 주는 Gemini 5시간·주간 한도. 로그인 토큰은 읽지 않고 공식 명령만 부른다.
public enum GeminiQuota {
    private static let kinds: [(window: String, kind: String, label: String)] = [("5h", "five_hour", String(localized: "5시간")), ("weekly", "seven_day", String(localized: "주간"))]

    private struct Report: Decodable {
        struct Command: Decodable { let data: Payload }
        struct Payload: Decodable { let groups: [Group] }
        struct Group: Decodable { let name: String?; let buckets: [Bucket]? }
        struct Bucket: Decodable {
            let id: String
            let name: String?
            let window: String?
            let remaining_fraction: Double?
            let reset_time: String?
        }
        let response: String?
        let command: Command
    }

    /// 5시간 → 주간 순. Claude·GPT 묶음은 뺀다. 형식이 다르거나 Gemini 한도가 없으면 nil.
    public static func parse(_ data: Data) -> [RateLimit]? {
        guard let report = try? JSONDecoder().decode(Report.self, from: data) else { return nil }
        let lines = (report.response ?? "").split(separator: "\n").map { $0.components(separatedBy: "\t") }
        let limits = kinds.compactMap { window, kind, _ -> RateLimit? in
            for group in report.command.data.groups {
                guard let bucket = group.buckets?.first(where: { $0.id.hasPrefix("gemini") && $0.window == window }) else { continue }
                // 남은 양이 0이면 JSON 에서 칸이 빠질 수 있다(omitempty). 그때는 같은 출력의 글 줄("0%")을 쓴다.
                let printed = lines.first { $0.count > 2 && $0[0] == group.name && $0[1] == bucket.name }
                    .flatMap { $0[2].hasSuffix("%") ? Double($0[2].dropLast()) : nil }.map { $0 / 100 }
                guard let left = bucket.remaining_fraction ?? printed, left.isFinite else { return nil }
                return RateLimit(kind: kind, percentUsed: (1 - min(max(left, 0), 1)) * 100,
                                 resetsAt: bucket.reset_time.flatMap(GeminiTimestamp.parse))
            }
            return nil
        }
        return limits.isEmpty ? nil : limits
    }

    static func rows(_ limits: [RateLimit], readFailed: Bool, measuredAt: Date, now: Date) -> [LimitRow] {
        let old = readFailed && now.timeIntervalSince(measuredAt) > SessionBoard.staleLimitsAfter
        return limits.map { limit in
            LimitRow(kind: limit.kind, label: kinds.first { $0.kind == limit.kind }?.label ?? limit.kind, percent: limit.percentUsed,
                     resetsAt: limit.resetsAt, isStale: old || limit.resetsAt.map { $0 <= now } ?? false)
        }
    }

    /// 한 번에 3초쯤 걸려 자주 부르지 않는다. 보일 때는 1분마다, 안 보일 때는 새 대화가 있었거나 한도가 초기화됐을 때만 10분마다,
    /// 80% 를 넘었으면 90% 알림이 늦지 않게 3분마다.
    static func isDue(lastAttempt: Date?, visible: Bool, lastActivity: Date?, resets: [Date], nearLimit: Bool, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        let age = now.timeIntervalSince(lastAttempt)
        if visible { return age >= 60 }
        guard age >= (nearLimit ? 180 : 600) else { return false }
        return lastActivity.map { $0 > lastAttempt } ?? false || resets.contains { $0 > lastAttempt && $0 <= now }
    }

    /// 앱은 셸 PATH 를 물려받지 않아 설치 자리를 직접 본다.
    public static func executable(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        [home.path + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// `agy` 는 한도만 물어도 플러그인(MCP 서버)을 모두 띄우고, 그 프로그램들은 이 앱의 권한(전체 디스크 접근 등)을 물려받는다.
    /// 그래서 다른 프로그램을 실행하지 못하게 한다. `security` 는 `agy` 가 키체인의 자기 로그인을 읽는 데 쓴다.
    private static let profile = """
    (version 1)(allow default)(deny process-exec*)\
    (allow process-exec* (literal (param "AGY")) (literal "/usr/bin/security"))
    """

    /// 로그인하지 않았으면 명령이 오류로 끝나 nil(브라우저는 열지 않는다).
    public static func read(_ executable: String) async -> [RateLimit]? {
        await read(executable, arguments: ["usage", "--json"], timeout: 20)
    }

    static func read(_ executable: String, arguments: [String], timeout: TimeInterval) async -> [RateLimit]? {
        let real = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let result = DMGInstaller.run("/usr/bin/env", ["AGY_CLI_DISABLE_AUTO_UPDATE=true", "/usr/bin/sandbox-exec", "-D", "AGY=" + real,
                                                               "-p", profile, real] + arguments, timeout: timeout, captureOutput: true)
                done.resume(returning: result.succeeded ? parse(result.output) : nil)
            }
        }
    }
}
