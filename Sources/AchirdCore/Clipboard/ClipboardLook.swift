import Foundation

/// 복사한 글의 종류. 줄 아이콘을 고를 때만 쓴다.
public enum ClipboardLook: Equatable, Sendable {
    case plain
    /// `https://`·`www.` 을 뗀 주소.
    case link(String)
    /// 0~1. `#RGB`·`#RRGGBB`·`#RRGGBBAA`(투명도는 버린다).
    case color(red: Double, green: Double, blue: Double)

    public init(_ text: String) {
        self = .plain
        // 긴 글을 줄마다 훑지 않는다. 주소·색은 이보다 짧다.
        guard text.utf8.count <= 4096 else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return }
        if text.first == "#" {
            var digits = text.dropFirst().compactMap(\.hexDigitValue)
            guard digits.count == text.count - 1, [3, 6, 8].contains(digits.count), text.allSatisfy(\.isASCII) else { return }
            if digits.count == 3 { digits = digits.flatMap { [$0, $0] } }
            func part(_ i: Int) -> Double { Double(digits[i] * 16 + digits[i + 1]) / 255 }
            self = .color(red: part(0), green: part(2), blue: part(4))
        } else if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil,
                  let start = text.range(of: "://") {
            let rest = text[start.upperBound...]
            self = .link(String(rest.lowercased().hasPrefix("www.") ? rest.dropFirst(4) : rest))
        }
    }

    /// PNG 머리(IHDR)의 픽셀 크기. 그림을 풀지 않는다.
    public static func pngSize(_ png: Data) -> (width: Int, height: Int)? {
        let head = [UInt8](png.prefix(24))
        guard head.count == 24, head.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        func number(_ i: Int) -> Int { head[i ..< i + 4].reduce(0) { $0 << 8 | Int($1) } }
        return (number(16), number(20))
    }
}
