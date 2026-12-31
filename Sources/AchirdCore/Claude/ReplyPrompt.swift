import Foundation

private let previewLimit = 240

/// 질문 원문은 대기 목록 한 줄 분량으로만 보관한다.
func singleLineQuestion(_ text: String) -> String? {
    let plain = text.replacingOccurrences(of: #"(\*\*|__|`+)(.+?)\1"#, with: "$2", options: .regularExpression)
    let line = plain.trimmingCharacters(in: CharacterSet(charactersIn: "*_"))
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !line.isEmpty else { return nil }
    return line.count <= previewLimit ? line : String(line.prefix(previewLimit - 1)) + "…"
}

/// shortcut: 명시적인 한국어·영어 질문/응답 요청을 찾는다. 다른 언어나 간접 요청은 실제 예문으로 확장한다.
func replyQuestion(in answer: String) -> String? {
    var waiting: String?
    var continuation = ""
    var fence: String?
    let endings = CharacterSet(charactersIn: ".!?。！？:：")
    let optionalOffers = ["원하시면", "원한다면", "필요하면", "필요하시면", "if you'd like", "if you’d like",
                          "if you want", "anything else", "would you also like", "도와드릴까요", "더 정리해 드릴까요"]
    for raw in answer.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { continuation = ""; continue }
        if line.hasPrefix("```") || line.hasPrefix("~~~") {
            let marker = String(line.prefix { $0 == line.first })
            if let open = fence {
                if marker.hasPrefix(open), line == marker { fence = nil }
            } else {
                fence = marker
            }
            continuation = ""
            continue
        }
        if fence != nil || raw.hasPrefix("    ") || raw.hasPrefix("\t") || line.hasPrefix(">") || line.hasPrefix("#") {
            continuation = ""
            continue
        }
        // 질문 바로 뒤에 같은 문단으로 추천안을 덧붙여도 사용자 선택은 아직 남아 있다.
        let recommendation = line.range(of: #"(?<=[?？])[*_]*\s+[*_]*(?:제 추천|추천은|추천하는|i recommend\b|my recommendation\b)"#,
                                        options: [.caseInsensitive, .regularExpression])
        let prose = String(line[..<(recommendation?.lowerBound ?? line.endIndex)])
        let bare = prose.trimmingCharacters(in: CharacterSet(charactersIn: "*_"))
        if bare.range(of: #"^(?:예시|예제|예를 들어|example|e\.g\.)\s*[:：]"#, options: [.caseInsensitive, .regularExpression]) != nil {
            continuation = ""
            continue
        }
        let clause = (continuation + prose).replacingOccurrences(of: #"^.*(?<!\bFig)(?<!\bDr)(?<!\be\.g)(?<!\bi\.e)[.!。！]\s+(?=[^\s\d])"#, with: "", options: .regularExpression)
        let lower = clause.lowercased()
        let following = bare.range(of: #"^(?:[-*•]\s|\(?[0-9a-z][.):]\s|제 추천|추천은|추천하는|i recommend|my recommendation)"#,
                                    options: [.caseInsensitive, .regularExpression]) != nil
        continuation = ""
        if optionalOffers.contains(where: lower.contains) {
            waiting = nil
        } else if bare.hasSuffix("?") || bare.hasSuffix("？") ||
                    lower.range(of: #"(?:골라|선택해|알려|정해|말씀해|답해)\s*(?:주세요|주십시오|줘)[.!]?$|^(?:please\s+)?(?:choose|pick|select|tell me|let me know|reply with)\b.*[.!]?$"#, options: .regularExpression) != nil {
            waiting = singleLineQuestion(clause)
        } else if !following {
            waiting = nil
            if let last = clause.unicodeScalars.last, !endings.contains(last) { continuation = String(clause.prefix(previewLimit)) + " " }
        }
    }
    return waiting
}
