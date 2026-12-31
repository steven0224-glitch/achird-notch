import Foundation

/// NetEase Cloud Music의 공개 음원 정보로 같은 녹음을 확인한 뒤 원어 가사(lrc)만 읽는다.
enum KoreanLyricsCatalog {
    static func original(for track: LyricsTrack, session: URLSession) async throws -> TrackLyrics? {
        guard track.duration != nil || track.album != nil else { return nil }
        var components = URLComponents(string: "https://music.163.com/api/search/get")!
        components.queryItems = [
            URLQueryItem(name: "s", value: "\(track.artist) \(track.title)"),
            URLQueryItem(name: "type", value: "1"), URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "offset", value: "0"),
        ]
        // form 디코더가 곡명 안의 더하기 기호를 공백으로 해석하지 않게 한다.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let searchURL = components.url else { return nil }
        guard let results: Search = try await read(searchURL, session: session) else { return nil }
        let candidates = results.result?.songs ?? []
        let ids = Set(candidates.filter { $0.matches(track) }.map(\.id))
        guard ids.count == 1, let id = ids.first, id > 0 else { return nil }
        let lyricsURL = URL(string: "https://music.163.com/api/song/lyric")!.appending(queryItems: [
            URLQueryItem(name: "id", value: String(id)), URLQueryItem(name: "lv", value: "1"),
        ])
        guard let response: Lyrics = try await read(lyricsURL, session: session),
              let original = response.lrc?.lyric else { return nil }
        let timed = LRC.parse(original).filter { !isCredit($0.text) }
        if !timed.isEmpty {
            return timed.contains(where: { OriginalLyricsTiming.containsHangul($0.text) }) ? .synced(timed) : nil
        }
        let rows = original.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("[") && !isCredit($0) }
        let text = rows.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return OriginalLyricsTiming.containsHangul(text) ? .plain(text) : nil
    }

    private static func isCredit(_ line: String) -> Bool {
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let label = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        return ["作词", "作詞", "作曲", "编曲", "編曲", "制作人", "작사", "작곡", "편곡",
                "lyricist", "composer", "arranger", "lyrics by", "composed by", "arranged by"].contains(label)
    }

    private static func name(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private struct Song: Decodable {
        struct Artist: Decodable {
            let name: String
            let alias: [String]?

            func isNamed(_ expected: String) -> Bool {
                var names = [name] + (alias ?? [])
                // 아티스트 이름에 공시된 다른 표기만 인정한다. 도경수 (D.O.) → 도경수 / D.O.
                if let match = name.wholeMatch(of: /([^()]+)\(([^()]+)\)\s*/) {
                    names += [String(match.1), String(match.2)]
                }
                return names.contains { KoreanLyricsCatalog.name($0) == expected }
            }
        }
        struct Album: Decodable { let name: String }
        let id: Int
        let name: String
        let duration: Int
        let artists: [Artist]
        let album: Album

        func matches(_ track: LyricsTrack) -> Bool {
            let normalize = KoreanLyricsCatalog.name
            guard normalize(name) == normalize(track.title) else { return false }
            if let expected = track.album, normalize(album.name) != normalize(expected) { return false }
            if let seconds = track.duration, abs(Double(duration) / 1000 - Double(seconds)) > 2 { return false }
            if artists.count == 1 { return artists[0].isNamed(normalize(track.artist)) }
            // 공동 가창의 다른 버전이 단독 가수명과 일치하지 않게 한다.
            return [", ", " & "].contains { separator in
                normalize(artists.map(\.name).joined(separator: separator)) == normalize(track.artist)
            }
        }
    }

    private protocol Response: Decodable { var code: Int { get } }
    private struct Search: Response {
        struct Results: Decodable { let songs: [Song]? }
        let code: Int
        let result: Results?
    }
    private struct Lyrics: Response {
        struct Original: Decodable { let lyric: String? }
        let code: Int
        let lrc: Original?
    }

    private static func read<T: Response>(_ url: URL, session: URLSession) async throws -> T? {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        let (data, response) = try await session.data(for: request, delegate: AllowlistRedirects { _ in false })
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [401, 403, 404, 410].contains(http.statusCode) { return nil }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        guard data.count <= 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        let envelope = try JSONDecoder().decode(T.self, from: data)
        if [401, 403, 404, 410].contains(envelope.code) { return nil }
        guard envelope.code == 200 else { throw URLError(.badServerResponse) }
        return envelope
    }
}
