import Foundation

/// Codex 세션 기록(`rollout-*.jsonl`) 끝부분에서 읽은 지금 상태.
public struct CodexTail: Equatable, Sendable {
    public enum Turn: Equatable, Sendable {
        case running(id: String, since: Date?)
        case finished(id: String, since: Date?, at: Date, failed: Bool)
        case aborted(id: String, at: Date)

        var id: String {
            switch self {
            case .running(let id, _), .finished(let id, _, _, _), .aborted(let id, _): id
            }
        }
        public var isOver: Bool { if case .running = self { false } else { true } }
    }

    public var turn: Turn?
    /// `turn` 바로 앞에 끝난 작업. 두 번 읽는 사이에 끝나고 다음 작업이 이어지면 여기에만 보인다.
    public var previous: Turn?
    /// 지금 돌고 있는 도구.
    public var tool: String?
    public var model: String?
    public var context: GeminiContextFill?
    /// 짧은 창 → 긴 창 순.
    public var limits: [RateLimit]?
    public var limitsAt: Date?
    /// Codex 가 승인을 스스로 심사하는 대화(사용자에게 묻지 않는다).
    public var reviewsItself: Bool?

    public init() {}

    private struct Line: Decodable {
        struct Payload: Decodable {
            let turn_id: String?
            let name: String?
            let model: String?
            let approvals_reviewer: String?
            let started_at: Double?
            let completed_at: Double?
            let error: JSONValue?
            let info: Info?
            let rate_limits: Limits?
        }
        struct Info: Decodable {
            struct Usage: Decodable { let total_tokens: Int? }
            let last_token_usage: Usage?
            let model_context_window: Int?
        }
        struct Limits: Decodable {
            struct Window: Decodable { let used_percent: Double?; let window_minutes: Int?; let resets_at: Double? }
            let limit_id: String?
            let primary: Window?
            let secondary: Window?
        }
        let timestamp: String?
        let payload: Payload
    }

    /// 뒤에서부터 종류마다 가장 새 줄 하나씩만 푼다. 종류는 줄 앞머리에 있어 큰 본문은 훑지 않는다.
    public static func parse(_ data: Data) -> CodexTail {
        var tail = CodexTail()
        var sawTool = false, sawContext = false
        let decoder = JSONDecoder()
        func has(_ head: Data, _ marker: String) -> Bool { head.range(of: Data("\"type\":\"\(marker)\"".utf8)) != nil }

        for line in data.split(separator: 0x0A).reversed() {
            let head = line.prefix(170)
            func decoded() -> Line? { try? decoder.decode(Line.self, from: Data(line)) }

            if tail.turn == nil || tail.previous == nil {
                let started = tail.turn == nil && has(head, "task_started"), done = has(head, "task_complete"), aborted = has(head, "turn_aborted")
                if started || done || aborted, let l = decoded(), let id = l.payload.turn_id {
                    let since = l.payload.started_at.map(Date.init(timeIntervalSince1970:))
                    let at = l.payload.completed_at.map(Date.init(timeIntervalSince1970:)) ?? l.timestamp.flatMap(GeminiTimestamp.parse) ?? .distantPast
                    let turn: Turn = started ? .running(id: id, since: since)
                        : done ? .finished(id: id, since: since, at: at, failed: l.payload.error != nil) : .aborted(id: id, at: at)
                    if tail.turn == nil { tail.turn = turn } else if tail.turn?.id != id { tail.previous = turn }
                    continue
                }
            }
            if tail.turn == nil, !sawTool {
                if has(head, "function_call_output") || has(head, "custom_tool_call_output") {
                    sawTool = true
                    continue
                }
                if has(head, "function_call") || has(head, "custom_tool_call") {
                    sawTool = true
                    tail.tool = decoded()?.payload.name
                    continue
                }
            }
            if !sawContext, has(head, "turn_context"), let l = decoded() {
                sawContext = true
                tail.model = l.payload.model
                tail.reviewsItself = l.payload.approvals_reviewer.map { $0 != "user" }
                continue
            }
            if tail.context == nil || tail.limits == nil, has(head, "token_count"), let l = decoded() {
                if tail.context == nil, let used = l.payload.info?.last_token_usage?.total_tokens, let window = l.payload.info?.model_context_window, used > 0 {
                    tail.context = GeminiContextFill(usedTokens: used, windowTokens: window)
                }
                if tail.limits == nil, let limits = l.payload.rate_limits, limits.limit_id ?? "codex" == "codex" {
                    let rows = [limits.primary, limits.secondary].compactMap { $0 }
                        .sorted { ($0.window_minutes ?? 0) < ($1.window_minutes ?? 0) }.compactMap(limit)
                    if !rows.isEmpty {
                        tail.limits = rows
                        tail.limitsAt = l.timestamp.flatMap(GeminiTimestamp.parse)
                    }
                }
            }
        }
        return tail
    }

    /// 5시간·주간은 Claude·Gemini 와 같은 종류 이름으로, 다른 길이의 창은 그 길이("30일")로 부른다.
    private static func limit(_ w: Line.Limits.Window) -> RateLimit? {
        guard let used = w.used_percent, used.isFinite, let minutes = w.window_minutes, minutes > 0 else { return nil }
        let kind = switch minutes {
        case 300: "five_hour"
        case 10_080: "seven_day"
        case let m where m % 1440 == 0: String(localized: "\(m / 1440)일")
        case let m where m % 60 == 0: String(localized: "\(m / 60)시간")
        default: String(localized: "\(minutes)분")
        }
        return RateLimit(kind: kind, percentUsed: min(max(used, 0), 100), resetsAt: w.resets_at.map(Date.init(timeIntervalSince1970:)))
    }
}

/// 다시 읽은 세션 기록을 견줘 그사이 일어난 일(시작·도구·끝)을 `GeminiCenter` 가 아는 훅 이벤트로 바꾼다.
public struct CodexTurns: Sendable {
    /// `turn` = 도는 중이거나 마지막으로 본 작업, `reported` = 끝난 것을 이미 아는 마지막 작업.
    private struct Seen { var turn: String?; var ended: Bool; var reported: String?; var modified: Date; var tool: String? }

    private var threads: [String: Seen] = [:]
    /// 첫 훑기에서는 이미 끝난 작업을 알리지 않는다.
    private var lastPass: Date?

    public init() {}

    /// `modified` = 기록 파일이 마지막으로 바뀐 때.
    public mutating func events(_ files: [(id: String, cwd: String?, tail: CodexTail, modified: Date)], now: Date) -> [(event: GeminiHookEvent, at: Date)] {
        defer { lastPass = now }
        var out: [(event: GeminiHookEvent, at: Date)] = []
        for file in files {
            var old = threads[file.id]
            let firstSeen = old == nil
            func add(_ name: String, at: Date, tool: String? = nil, reason: String? = nil) {
                out.append((GeminiHookEvent(name: name, conversationId: file.id, workspacePath: file.cwd, modelName: file.tail.model, toolName: tool, terminationReason: reason), at))
            }
            /// 끝난 작업을 한 번만 알린다. 처음 보는 대화면 지난 훑기 뒤에 끝났을 때만 새 일이다.
            func end(_ turn: CodexTail.Turn) {
                func isNews(_ at: Date) -> Bool { firstSeen ? lastPass.map { at >= $0 } ?? false : old?.reported != turn.id }
                switch turn {
                case .finished(let id, let since, let at, let failed) where isNews(at):
                    if old?.turn != id { add("PreInvocation", at: since ?? at) }
                    add("Stop", at: at, reason: failed ? "ERROR" : nil)
                case .aborted(_, let at) where isNews(at):
                    add("Stop", at: at, reason: "USER_CANCELED")
                default: break
                }
                old = Seen(turn: turn.id, ended: true, reported: turn.id, modified: file.modified)
            }

            if let turn = file.tail.turn, let last = file.tail.previous, old?.turn != turn.id { end(last) }

            if let turn = file.tail.turn, turn.isOver {
                end(turn)
                threads[file.id] = old
                continue
            }
            // 작업이 길면 시작 줄이 끝부분에서 밀려난다. 그때는 마지막으로 알던 상태를 잇고, 처음 보거나 끝난 뒤 기록이 늘었으면 새로 도는 중으로 본다.
            var id = old?.turn, since: Date?
            if case .running(let started, let at) = file.tail.turn {
                (id, since) = (started, at)
            } else if let seen = old, seen.ended {
                if seen.modified == file.modified { continue }
                id = nil
            }
            let isNew = old == nil || old?.turn != id || old?.ended == true
            if isNew {
                // 앞 작업의 끝 줄을 못 봤다. 알리지 않고 닫아 시간이 합쳐지지 않게 한다.
                if let seen = old, !seen.ended, seen.turn != nil { add("Stop", at: since ?? file.modified, reason: "USER_CANCELED") }
                // 앱이 꺼져 끝 줄 없이 남은 옛 기록은 도는 것이 아니다.
                if now.timeIntervalSince(file.modified) < GeminiCenter.staleWindow { add("PreInvocation", at: since ?? file.modified) }
            }
            if let tool = file.tail.tool { if isNew || old?.modified != file.modified { add("PreToolUse", at: file.modified, tool: tool) } }
            else if let tool = old?.tool { add("PostToolUse", at: file.modified, tool: tool) }
            else if !isNew, let old, old.modified != file.modified { add("Progress", at: file.modified) }
            threads[file.id] = Seen(turn: id, ended: false, reported: old?.reported ?? file.tail.previous?.id, modified: file.modified, tool: file.tail.tool)
        }
        // 도는 중에 보관하거나 지운 대화는 끝 줄을 다시 볼 수 없다.
        let live = Set(files.map(\.id))
        for (id, seen) in threads where !live.contains(id) {
            threads[id] = nil
            if !seen.ended { out.append((GeminiHookEvent(name: "Stop", conversationId: id, terminationReason: "USER_CANCELED"), now)) }
        }
        return out
    }
}
