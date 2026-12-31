import Foundation

/// 노치에서 읽는 Claude 의 마지막 답. 마크다운을 노치 폭에 맞게 간단히 옮긴다.
public enum ClaudeAnswer {
    /// 목록에 보일 첫 줄. 제목보다 본문을 먼저 고른다. 제목·목록 기호와 강조 기호를 떼고, 코드 울타리·구분선·표는 건너뛴다.
    public static func preview(_ answer: String) -> String? {
        var inFence = false
        var title: String?
        for line in answer.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if isFence(text) { inFence.toggle(); continue }
            guard !inFence, !text.hasPrefix("|"), text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let (kind, content) = strippingMarker(text)
            guard let line = singleLineQuestion(String(inline(content).characters)) else { continue }
            guard case .heading = kind else { return line }
            title = title ?? line
        }
        return title
    }

    /// 읽기 화면의 본문. 제목은 굵게, 목록은 점으로, 코드 블록은 고정폭으로 보인다. 링크는 누를 수 없는 글자로 둔다.
    public static func body(_ answer: String) -> AttributedString {
        var result = AttributedString()
        var inFence = false
        for line in answer.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if isFence(text) { inFence.toggle(); continue }
            if !result.characters.isEmpty { result += AttributedString("\n") }
            if inFence {
                var code = AttributedString(String(line))
                code.inlinePresentationIntent = .code
                result += code
                continue
            }
            let (kind, content) = strippingMarker(String(line))
            var piece = inline(content)
            switch kind {
            case .heading: piece.inlinePresentationIntent = .stronglyEmphasized
            case .bullet(let indent): piece = AttributedString(indent + "• ") + piece
            case .plain: break
            }
            result += piece
        }
        return result
    }

    /// 답의 끝에서 강조 기호가 없는 한 조각. mod 가 자기 마지막 답과 맞춰 보고 그 턴이 맞을 때만 다음 일을 넣는다.
    static func anchor(_ answer: String) -> String? {
        let pieces = answer.precomposedStringWithCanonicalMapping.suffix(8000)
            .split { $0.isNewline || "*_`".contains($0) }
            .map { String($0.split(whereSeparator: \.isWhitespace).joined(separator: " ").suffix(120)) }
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
        return pieces.last { $0.count >= 8 } ?? pieces.max { $0.count < $1.count }
    }

    private enum Marker { case heading, bullet(indent: String), plain }

    private static func isFence(_ line: String) -> Bool { line.hasPrefix("```") || line.hasPrefix("~~~") }

    private static func strippingMarker(_ line: String) -> (kind: Marker, text: String) {
        if let match = line.wholeMatch(of: /\s{0,3}#{1,6}\s+(.+)/) { return (.heading, String(match.1)) }
        if let match = line.wholeMatch(of: /(\s*)[-*+]\s+(.+)/) { return (.bullet(indent: String(match.1)), String(match.2)) }
        if let match = line.wholeMatch(of: /\s*>\s?(.*)/) { return (.plain, String(match.1)) }
        return (.plain, line)
    }

    private static func inline(_ text: String) -> AttributedString {
        var piece = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        piece.link = nil
        return piece
    }
}
