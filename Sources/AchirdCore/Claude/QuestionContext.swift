import Foundation

public struct ClaudeConversationPair: Equatable, Sendable {
    public let user: String
    public let assistant: String
}

public enum ClaudeContextQuestion: Hashable, Sendable {
    case reply(sessionID: String, since: Date, preview: String)
    case request(UUID)
}

enum TranscriptQuestion: Equatable, Sendable {
    case reply(since: Date, preview: String)
    case ask(received: Date, input: JSONValue, toolID: String?)
}

extension TranscriptTail {
    /// 요청할 때만 호출한다. 전사에 부모 UUID가 있으면 현재 가지에 있는 발화만 쓴다.
    static func conversation(in tail: Data, sessionID: String, question: TranscriptQuestion,
                             turnStart: Date?) -> ClaudeConversationPair? {
        let decoder = JSONDecoder()
        var rows: [JSONValue] = []
        var byID: [String: Int] = [:]
        var lastMessage: Int?
        for raw in tail.split(separator: 0x0A) {
            guard let row = try? decoder.decode(JSONValue.self, from: Data(raw)) else {
                // 줄바꿈 없이 끝난 마지막 줄은 지금 쓰이는 중이다. 앞의 대화는 온전하다.
                if raw.endIndex == tail.endIndex { continue }
                rows.removeAll(); byID.removeAll(); lastMessage = nil
                continue
            }
            guard row["sessionId"]?.string.map({ $0 == sessionID }) != false,
                  row["isSidechain"]?.bool != true, row["agentId"]?.string == nil else { continue }
            if row["subtype"]?.string == "compact_boundary" || row["isCompactSummary"]?.bool == true {
                rows.removeAll(); byID.removeAll(); lastMessage = nil
                continue
            }
            if let id = row["uuid"]?.string { byID[id] = rows.count }
            if row["type"]?.string == "assistant" || row["type"]?.string == "user" { lastMessage = rows.count }
            rows.append(row)
        }
        guard let lastMessage else { return nil }
        var indices: [Int] = []
        var index = lastMessage
        while true {
            indices.append(index)
            if rows[index]["parentUuid"] != nil {
                guard let parent = rows[index]["parentUuid"]?.string, let earlier = byID[parent],
                      earlier < index else { break }
                index = earlier
            } else {
                guard index > 0 else { break }
                index -= 1
            }
        }

        var user: (text: String, at: Date)?
        var assistant: String?
        var reply: ClaudeConversationPair?
        var asks: [String: ClaudeConversationPair] = [:]
        for i in indices.reversed() {
            let row = rows[i]
            guard row["isMeta"]?.bool != true, let message = row["message"],
                  let role = row["type"]?.string, message["role"]?.string.map({ $0 == role }) != false else { continue }
            let content = message["content"]
            let blocks = content?.array ?? []
            let texts = blocks.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }
            let text = content?.string ?? texts.joined(separator: "\n")
            if role == "user" {
                let results = blocks.filter { $0["type"]?.string == "tool_result" }
                if !results.isEmpty || row["toolUseResult"] != nil {
                    for block in results { if let id = block["tool_use_id"]?.string { asks[id] = nil } }
                    continue
                }
                user = nil; assistant = nil; reply = nil; asks.removeAll()
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let at = contextDate(row["timestamp"]?.string) { user = (text, at) }
                continue
            }
            guard role == "assistant", let user else { continue }
            reply = nil
            guard let at = contextDate(row["timestamp"]?.string), at >= user.at else { continue }
            let tools = blocks.filter { $0["type"]?.string == "tool_use" }
            let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            switch question {
            case .reply(let since, let preview):
                let reason = message["stop_reason"]?.string
                if tools.isEmpty, reason == nil || reason == "end_turn" || reason == "stop_sequence",
                   user.at <= since, at >= since || turnStart.map({ $0 <= at }) == true,
                   replyQuestion(in: text) == preview {
                    let answer = singleLineQuestion(text) == preview ? (assistant ?? text) : text
                    reply = ClaudeConversationPair(user: user.text, assistant: answer)
                }
            case .ask(let received, let input, let toolID):
                guard user.at <= received, turnStart.map({ $0 <= at }) != false else { continue }
                var leadingText: [String] = []
                for block in blocks {
                    if block["type"]?.string == "text", let visible = block["text"]?.string,
                       !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { leadingText.append(visible) }
                    if block["type"]?.string == "tool_use", block["name"]?.string == "AskUserQuestion",
                       let id = block["id"]?.string, toolID.map({ $0 == id }) ?? (at <= received),
                       block["input"] == input, let preceding = leadingText.isEmpty ? assistant : leadingText.joined(separator: "\n") {
                        asks[id] = ClaudeConversationPair(user: user.text, assistant: preceding)
                    }
                }
                if message["stop_reason"]?.string == "end_turn" { asks.removeAll() }
            }
            if hasText { assistant = text }
        }
        switch question {
        case .reply: return reply
        case .ask: return asks.count == 1 ? asks.values.first : nil
        }
    }

    private static func contextDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(value, strategy: .iso8601))
    }
}
