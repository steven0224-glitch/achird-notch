import Foundation

public enum CardKind: Sendable, Equatable {
    /// 버튼이 있는 카드. 보여 줄 내용이 있는 도구만(내용이 비면 요약 카드로 내려간다).
    case approval
    /// 질문 카드(AskUserQuestion).
    case question
    /// 버튼 없는 요약 카드. 데스크탑에서 열기만 있다.
    case summary
}

/// 승인 요청의 `tool_input` 을 카드에 놓을 글로 바꾼다. 보여 줄 필드가 없는 요청에는 버튼을 달지 않는다(보지 않은 요청을 허용하게 하지 않기 위해).
public struct ToolInputSummary: Sendable, Equatable {
    public struct EditComparison: Sendable, Equatable {
        public let before: String
        public let after: String
        public let replacesAll: Bool
    }

    public let kind: CardKind
    public let title: String
    /// 카드 본문. 승인 카드는 자르지 않고 전문을 담는다(자르거나 스크롤하는 건 화면 몫).
    public let body: String
    public let detail: String?
    public private(set) var editComparison: EditComparison?

    /// 요약 카드에서 값 하나를 보여 주는 최대 글자 수.
    static let summaryValueLimit = 120

    public static func make(toolName: String, input: JSONValue?) -> ToolInputSummary {
        func text(_ key: String) -> String? { input?[key]?.string }
        switch toolName {
        case "Bash":
            if let command = text("command"), !isBlank(command) {
                // 설명은 길면 잘리므로 제목에 붙인다. 허용하기 전에 꼭 보여야 하는 차이다.
                let unsandboxed = input?["dangerouslyDisableSandbox"]?.bool == true
                return ToolInputSummary(kind: .approval, title: unsandboxed ? String(localized: "\(toolName) · 샌드박스 없이 실행") : toolName,
                                        body: command, detail: text("description"))
            }
        case "Edit":
            if let path = text("file_path"), let new = text("new_string") {
                let old = text("old_string")
                let shown = isBlank(new) ? (old.flatMap { isBlank($0) ? nil : removedLines($0) } ?? "") : new
                if var card = file(toolName, path, shown) {
                    if let old {
                        card.editComparison = EditComparison(before: old, after: new, replacesAll: input?["replace_all"]?.bool == true)
                    }
                    return card
                }
            }
        case "Write":
            if let path = text("file_path"), let content = text("content"), let card = file(toolName, path, content) { return card }
        case "NotebookEdit":
            if let path = text("notebook_path"), let source = text("new_source"), let card = file(toolName, path, source) { return card }
        case "WebFetch":
            if let url = text("url"), !isBlank(url) {
                return ToolInputSummary(kind: .approval, title: toolName, body: url, detail: text("prompt"))
            }
        case "AskUserQuestion":
            if case .array(let questions)? = input?["questions"] {
                let asked = questions.compactMap { $0["question"]?.string }.filter { !isBlank($0) }
                if !asked.isEmpty {
                    return ToolInputSummary(kind: .question, title: toolName, body: asked.joined(separator: "\n"), detail: nil)
                }
            }
        default:
            break
        }
        return summary(toolName, input)
    }

    /// 본문이 비면 nil — 보이는 것이 없는 카드에 허용 버튼을 달지 않는다.
    private static func file(_ tool: String, _ path: String, _ content: String) -> ToolInputSummary? {
        guard !isBlank(content) else { return nil }
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return ToolInputSummary(kind: .approval, title: "\(tool) · \(name)", body: content, detail: path)
    }

    private static func isBlank(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func removedLines(_ old: String) -> String {
        // 끝의 줄바꿈 하나는 마지막 줄의 끝이다. 빈 "- " 줄로 보이지 않게 뗀다.
        let text = old.hasSuffix("\n") ? String(old.dropLast()) : old
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { "- " + $0 }.joined(separator: "\n")
    }

    private static func summary(_ tool: String, _ input: JSONValue?) -> ToolInputSummary {
        let body: String
        switch input {
        case .object(let fields)?:
            body = fields.sorted { $0.key < $1.key }.map { "\($0.key): \(head($0.value))" }.joined(separator: "\n")
        case let other?:
            body = head(other)
        case nil:
            body = ""
        }
        return ToolInputSummary(kind: .summary, title: tool, body: body, detail: nil)
    }

    /// 값의 첫 줄(최대 `summaryValueLimit` 글자). 더 있으면 "…".
    private static func head(_ value: JSONValue) -> String {
        let full = (value.string ?? value.canonicalString()).trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = full.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let cut = String(firstLine.prefix(summaryValueLimit))
        return cut.count < full.count ? cut + "…" : cut
    }
}

/// `mcp__<서버>__<도구>` 이름. 카드 제목에는 도구만, 세션 줄에는 어디서 온 도구인지 보인다.
public struct MCPToolName: Equatable, Sendable {
    public let tool: String
    /// 서버 이름. 앱이 붙인 고유번호(UUID)면 읽을 수 없어 뺀다.
    public let server: String?

    public init?(_ name: String) {
        guard name.hasPrefix("mcp__") else { return nil }
        let rest = name.dropFirst(5)
        guard let gap = rest.range(of: "__"), gap.lowerBound > rest.startIndex, gap.upperBound < rest.endIndex else { return nil }
        let server = String(rest[..<gap.lowerBound])
        tool = String(rest[gap.upperBound...])
        self.server = UUID(uuidString: server) == nil ? server : nil
    }

    public var note: String { [String(localized: "외부 도구"), server].compactMap { $0 }.joined(separator: " · ") }
}
