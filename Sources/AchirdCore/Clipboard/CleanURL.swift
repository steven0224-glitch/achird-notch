import Foundation

/// 주소에서 추적용 쿼리 매개변수를 지운다. 나머지(경로·다른 매개변수·`#` 조각)는 문자 그대로 둔다.
/// `URL`·`URLComponents` 를 거치면 한글 경로가 퍼센트 인코딩되고 한글 도메인이 punycode 로 바뀌므로,
/// 문자열을 `#`·`?`·`&` 에서 잘라 직접 다룬다.
public enum CleanURL {
    public static let trackingParams: Set<String> = [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
        "fbclid", "gclid", "dclid", "msclkid", "mc_eid", "mc_cid", "igshid", "yclid",
        "_hsenc", "_hsmi", "ref_src",
    ]

    /// 공유 링크에 붙는 `si` 는 이 호스트(와 하위 도메인)에서만 지운다. 다른 사이트의 `si` 는 쓰임이 다를 수 있다.
    private static let siHosts = ["youtube.com", "youtu.be", "open.spotify.com"]

    public static func clean(_ url: URL) -> URL {
        stripped(url.absoluteString).flatMap { URL(string: $0) } ?? url
    }

    /// 문자열 전체가 http(s) 주소 하나이고 지울 매개변수가 있을 때만 정리한 문자열을 돌려준다.
    public static func cleanIfURL(_ s: String) -> String? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace), URL(string: trimmed) != nil else { return nil }
        return stripped(trimmed)
    }

    /// 지운 매개변수가 하나도 없으면 nil.
    private static func stripped(_ text: String) -> String? {
        let lowered = text.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") else { return nil }

        // 조각이 먼저다: `#` 뒤의 `?` 는 쿼리가 아니다.
        let (beforeFragment, fragment) = split(text, at: "#")
        let (base, query) = split(beforeFragment, at: "?")
        guard let query, !query.isEmpty, let host = host(of: base), !host.isEmpty else { return nil }

        let stripSi = siHosts.contains { host == $0 || host.hasSuffix("." + $0) }
        let pairs = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = pairs.filter { pair in
            let rawName = String(pair.prefix { $0 != "=" })
            let name = (rawName.removingPercentEncoding ?? rawName).lowercased()
            return !(trackingParams.contains(name) || (stripSi && name == "si"))
        }
        guard kept.count != pairs.count else { return nil }

        var result = base
        if !kept.isEmpty { result += "?" + kept.joined(separator: "&") }
        if let fragment { result += "#" + fragment }
        return result
    }

    private static func split(_ s: String, at separator: Character) -> (String, String?) {
        guard let i = s.firstIndex(of: separator) else { return (s, nil) }
        return (String(s[..<i]), String(s[s.index(after: i)...]))
    }

    /// `scheme://[user:pw@]host[:port]/path` 에서 소문자 호스트.
    private static func host(of base: String) -> String? {
        guard let schemeEnd = base.range(of: "://") else { return nil }
        var authority = base[schemeEnd.upperBound...].prefix { $0 != "/" }
        if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }
        if !authority.hasPrefix("["), let colon = authority.firstIndex(of: ":") { authority = authority[..<colon] }
        return authority.lowercased()
    }
}
