import Foundation

/// AskUserQuestion 질문 하나(카드에 차례로 보인다).
public struct ClaudeQuestion: Sendable, Equatable {
    public struct Option: Sendable, Equatable {
        public let label: String
        public let description: String?
    }

    /// 답의 키. Claude Code 가 이 문장으로 답을 찾는다.
    public let text: String
    public let multiSelect: Bool
    public let options: [Option]
}

/// 질문 카드의 순수 부분: `tool_input` 을 질문으로 읽고, 고른 라벨을 `HookResponse.answerQuestions` 의 답으로 바꾼다.
public enum ClaudeQuestionForm {
    /// 질문 순서대로. 노치에서 답할 수 없는 모양(질문 없음·빈 문장·같은 문장 두 번·선택지 없음·빈 라벨·같은 라벨 두 번)이면 nil —
    /// 카드는 [데스크탑에서 답하기]만 보인다. 자유 입력("기타")도 데스크탑 몫이다.
    public static func questions(_ input: JSONValue?) -> [ClaudeQuestion]? {
        guard let raw = input?["questions"]?.array, !raw.isEmpty else { return nil }
        var result: [ClaudeQuestion] = []
        for q in raw {
            guard let text = q["question"]?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !result.contains(where: { $0.text == text }) else { return nil }
            let options = (q["options"]?.array ?? []).compactMap { o in
                o["label"]?.string.map { ClaudeQuestion.Option(label: $0, description: o["description"]?.string) }
            }
            // 공백뿐인 라벨은 ClaudeCenter 가 빈 답으로 거절한다. 누를 수 없는 버튼을 보이지 않는다.
            guard !options.isEmpty, Set(options.map(\.label)).count == options.count,
                  !options.contains(where: { $0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
            result.append(ClaudeQuestion(text: text, multiSelect: q["multiSelect"]?.bool ?? false, options: options))
        }
        return result
    }

    /// 모든 질문에 고른 것이 있고(하나 고르기는 정확히 하나) 모두 그 질문의 라벨일 때만 답. 아니면 nil.
    public static func answers(_ questions: [ClaudeQuestion], selected: [String: Set<String>]) -> [String: String]? {
        var answers: [String: String] = [:]
        for q in questions {
            let picked = selected[q.text] ?? []
            let labels = q.options.map(\.label)
            guard !picked.isEmpty, picked.isSubset(of: labels), q.multiSelect || picked.count == 1 else { return nil }
            answers[q.text] = HookResponse.multiSelectAnswer(selected: picked, optionOrder: labels)
        }
        return answers
    }
}
