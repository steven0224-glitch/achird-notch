import Foundation

public struct PlanItem: Sendable, Equatable {
    public var content: String
    /// pending | in_progress | completed
    public var status: String

    public init(content: String, status: String) {
        self.content = content
        self.status = status
    }
}

/// 작업 목록 도구(`mcp__ccd_turn__update_plan`)의 입력 하나를 목록에 반영한다.
/// 대화 기록 꼬리와 mod 의 `tool.call` 이 같은 함수를 쓴다.
public enum PlanReducer {
    /// 턴을 마무리하는 도구. 작업 목록을 모두 완료로 닫는다(따로 update_plan 을 부르지 않는다).
    public static let wrapUpTool = "mcp__ccd_turn__wrap_up"

    public static func completeAll(_ plan: [PlanItem]) -> [PlanItem] {
        plan.map { PlanItem(content: $0.content, status: "completed") }
    }

    /// 한 입력에 여러 키가 있으면 `items` → `advance` → `done` → `start` 순서로 적용한다.
    /// - `items`: 목록을 통째로 바꾼다.
    /// - `advance: true`: 진행 중인 항목을 완료로 두고 그 뒤의 첫 대기 항목을 진행 중으로 올린다.
    /// - `done: [n]`, `start: n`: 1부터 센다. 범위 밖은 무시한다.
    /// 알 수 없거나 모양이 다른 입력은 목록을 그대로 둔다.
    public static func apply(_ input: JSONValue, to plan: [PlanItem]) -> [PlanItem] {
        guard case .object = input else { return plan }
        var plan = plan
        if let items = input["items"]?.array {
            plan = items.compactMap { item in
                item["content"]?.string.map { PlanItem(content: $0, status: item["status"]?.string ?? "pending") }
            }
        }
        if input["advance"]?.bool == true { advance(&plan) }
        for n in input["done"]?.array?.compactMap(\.int) ?? [] { set(&plan, n, "completed") }
        if let n = input["start"]?.int { set(&plan, n, "in_progress") }
        return plan
    }

    private static func advance(_ plan: inout [PlanItem]) {
        let current = plan.firstIndex { $0.status == "in_progress" }
        if let current { plan[current].status = "completed" }
        let from = (current ?? -1) + 1
        if let next = plan.indices.dropFirst(from).first(where: { plan[$0].status == "pending" }) {
            plan[next].status = "in_progress"
        }
    }

    private static func set(_ plan: inout [PlanItem], _ oneBased: Int, _ status: String) {
        if plan.indices.contains(oneBased - 1) { plan[oneBased - 1].status = status }
    }
}

struct TranscriptReply: Sendable, Equatable {
    let at: Date
    let questionPreview: String?
}

public struct TranscriptSnapshot: Sendable, Equatable {
    /// 결과가 아직 오지 않은 마지막 `tool_use` 의 도구 이름.
    public let inFlightTool: String?
    public let plan: [PlanItem]
    /// 마지막 어시스턴트 `usage` 의 input + cache_creation + cache_read.
    public let contextTokens: Int?
    public let model: String?
    var reply: TranscriptReply?
    var userPromptAt: Date?

    public init(inFlightTool: String?, plan: [PlanItem], contextTokens: Int?, model: String?) {
        self.inFlightTool = inFlightTool
        self.plan = plan
        self.contextTokens = contextTokens
        self.model = model
    }
}

public enum TranscriptTail {
    static let planTool = "mcp__ccd_turn__update_plan"

    /// JSONL 꼬리를 처음부터 끝까지 한 번 훑는다. 줄 단위 JSON 객체로 읽히지 않는 줄(잘린 첫 줄 포함)은 버린다.
    /// `isSidechain` 줄과 `user`·`assistant` 가 아닌 줄(`api-request-blob` 등)은 세지 않는다.
    /// 꼬리가 `items` 이후부터만 담고 있으면 작업 목록은 비어 있을 수 있다.
    public static func snapshot(from tail: Data) -> TranscriptSnapshot {
        var reader = TranscriptReader()
        return reader.snapshot(from: tail)
    }

    /// 한 줄에서 스냅샷에 쓰는 것만 뽑은 것. `parse` 가 줄을 풀고 `fold` 가 순서대로 접는다.
    struct Line {
        enum Block {
            case use(id: String, name: String, plan: JSONValue?)
            case result(id: String)
        }

        var context: (tokens: Int, model: String?)?
        // 마지막 실제 발화만 검사한다. 도구 결과와 자동으로 삽입된 메시지는 사용자 답이 아니다.
        var utterance: (timestamp: String, assistantText: String?)?
        var userTimestamp: String?
        var blocks: [Block] = []
    }

    static func parse(_ raw: Data) -> Line? {
        guard let rec = try? JSONDecoder().decode(JSONValue.self, from: raw), case .object = rec,
              rec["isSidechain"]?.bool != true,
              let type = rec["type"]?.string, type == "assistant" || type == "user",
              let message = rec["message"] else { return nil }
        var line = Line()

        if type == "assistant", let usage = message["usage"] {
            let total = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].reduce(0) { $0 + (usage[$1]?.int ?? 0) }
            // 합이 0 인 usage 는 API 응답이 아닌 합성 줄이다. 대화창 크기를 0 으로 덮지 않는다.
            if total > 0 { line.context = (total, message["model"]?.string) }
        }

        let blocks = message["content"]?.array ?? []
        if rec["isMeta"]?.bool != true, let timestamp = rec["timestamp"]?.string {
            if type == "assistant" {
                let reason = message["stop_reason"]?.string
                let isTool = blocks.contains { $0["type"]?.string == "tool_use" }
                if isTool || (reason != nil && reason != "end_turn" && reason != "stop_sequence") {
                    line.utterance = (timestamp, nil)
                } else {
                    let texts = blocks.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }
                    if let text = message["content"]?.string ?? (texts.isEmpty ? nil : texts.joined(separator: "\n")) {
                        line.utterance = (timestamp, text)
                    }
                }
            } else if message["content"]?.string != nil || blocks.contains(where: { $0["type"]?.string == "text" || $0["type"]?.string == "image" }) {
                line.userTimestamp = timestamp
                line.utterance = (timestamp, nil)
            }
        }
        for block in blocks {
            switch (type, block["type"]?.string) {
            case ("assistant", "tool_use"):
                guard let id = block["id"]?.string, let name = block["name"]?.string else { continue }
                line.blocks.append(.use(id: id, name: name, plan: name == planTool ? block["input"] : nil))
            case ("user", "tool_result"):
                if let id = block["tool_use_id"]?.string { line.blocks.append(.result(id: id)) }
            default:
                break
            }
        }
        return line
    }

    static func fold(_ lines: [Line]) -> TranscriptSnapshot {
        var open: [(id: String, name: String)] = []
        var plan: [PlanItem] = []
        for block in lines.lazy.flatMap(\.blocks) {
            switch block {
            case .use(let id, let name, let input):
                open.append((id, name))
                if let input { plan = PlanReducer.apply(input, to: plan) }
                if name == PlanReducer.wrapUpTool { plan = PlanReducer.completeAll(plan) }
            case .result(let id):
                open.removeAll { $0.id == id }
            }
        }
        let context = lines.last { $0.context != nil }?.context
        var snapshot = TranscriptSnapshot(inFlightTool: open.last?.name, plan: plan, contextTokens: context?.tokens, model: context?.model)
        func parseDate(_ value: String) -> Date? {
            (try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                ?? (try? Date(value, strategy: .iso8601))
        }
        snapshot.userPromptAt = lines.last { $0.userTimestamp != nil }?.userTimestamp.flatMap(parseDate)
        if let last = lines.last(where: { $0.utterance != nil })?.utterance, let date = parseDate(last.timestamp) {
            snapshot.reply = TranscriptReply(at: date, questionPreview: last.assistantText.flatMap(replyQuestion(in:)))
        }
        return snapshot
    }
}

/// 대화 기록 하나의 끝부분을 거듭 읽는다. 기록은 뒤에만 붙으므로 이미 푼 줄은 다시 풀지 않는다. 결과는 `TranscriptTail.snapshot` 과 같다.
public struct TranscriptReader {
    /// 줄 내용이 열쇠라 앞이 잘리거나 파일이 새로 쓰여도 옛 결과가 섞이지 않는다.
    private var known: [Data: TranscriptTail.Line?] = [:]

    public init() {}

    public mutating func snapshot(from tail: Data) -> TranscriptSnapshot {
        var next: [Data: TranscriptTail.Line?] = [:]
        var lines: [TranscriptTail.Line] = []
        for raw in tail.split(separator: 0x0A) {
            let line: TranscriptTail.Line?
            if let index = known.index(forKey: raw) {
                line = known[index].value
                next.updateValue(line, forKey: known[index].key)
            } else {
                // 조각을 그대로 들면 읽어 온 256KB 가 통째로 남는다.
                let copy = Data(raw)
                line = TranscriptTail.parse(copy)
                next.updateValue(line, forKey: copy)
            }
            if let line { lines.append(line) }
        }
        known = next
        return TranscriptTail.fold(lines)
    }
}
