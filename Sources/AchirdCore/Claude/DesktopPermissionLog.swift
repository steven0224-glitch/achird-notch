import Foundation

/// 데스크탑 앱 로그(`~/Library/Logs/Claude/main.log`)에서 승인 창을 띄운 순간과 사용자가 답한 순간만 읽는다.
/// Claude Code 는 데스크탑에서 답해도 훅 연결을 끊지 않아, 훅만 보면 도구가 끝난 뒤(`PostToolUse`)에야 답한 것을 안다
/// (2026-12-22 실측 59건: 중앙값 0.8초, 상위 10% 140초). 줄 형식이 바뀌면 아무 일도 하지 않고 훅 판정만 남는다.
public struct DesktopPermissionLog: Sendable {
    /// 답한 승인 창 하나. `promptedAt` 은 로그의 초 단위 시각.
    public struct Answer: Sendable, Equatable {
        public let hostSessionId: String
        public let tool: String
        public let promptedAt: Date

        public init(hostSessionId: String, tool: String, promptedAt: Date) {
            self.hostSessionId = hostSessionId
            self.tool = tool
            self.promptedAt = promptedAt
        }
    }

    private var prompts: [Substring: Answer] = [:]
    private var aborted: [Answer] = []
    private var partial = Data()
    private let time: DateFormatter

    public init(timeZone: TimeZone = .current) {
        time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.timeZone = timeZone
        time.dateFormat = "yyyy-MM-dd HH:mm:ss"
    }

    /// 파일에 덧붙은 바이트. 줄 중간에서 끊겨도 된다. 이번에 답한 승인 창을 순서대로 돌려준다.
    public mutating func feed(_ data: Data) -> [Answer] {
        partial.append(data)
        guard let end = partial.lastIndex(of: 0x0A) else { return [] }
        let lines = String(decoding: partial[...end], as: UTF8.self)
        partial = Data(partial[partial.index(after: end)...])
        return lines.split(separator: "\n").compactMap { read($0) }
    }

    /// 그사이 취소된 승인 창. 휴대폰 같은 다른 기기나 노치에서 답해도, 턴을 멈춰도 데스크탑은 `aborted` 로만 적는다
    /// (2026-12-27 실측: 노치가 답하지 않은 취소 97건, 카드가 최대 181초 남았다).
    public mutating func takeAborted() -> [Answer] {
        defer { aborted = [] }
        return aborted
    }

    private mutating func read(_ line: Substring) -> Answer? {
        if let m = line.wholeMatch(of: /(\S+ \S+) \[info\] Emitted tool permission request (\S+) for (.+) in session (local_\S+)\s*/),
           let at = time.date(from: String(m.1)) {
            prompts[m.2] = Answer(hostSessionId: String(m.4), tool: String(m.3), promptedAt: at)
        } else if let m = line.wholeMatch(of: /\S+ \S+ \[info\] Received permission response for (\S+): .*/) {
            return prompts.removeValue(forKey: m.1)
        } else if let m = line.wholeMatch(of: /\S+ \S+ \[info\] Permission request (\S+) for .+ aborted\s*/) {
            if let prompt = prompts.removeValue(forKey: m.1) { aborted.append(prompt) }
        }
        return nil
    }
}
