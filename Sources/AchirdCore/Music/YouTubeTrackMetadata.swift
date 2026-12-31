import Foundation

/// Pear가 재생 중인 동일한 동영상의 공개 제목과 채널명. 지역화된 곡 이름으로 가사를 못 찾을 때 사용한다.
enum YouTubeTrackMetadata {
    static func isValidVideoID(_ id: String) -> Bool {
        id.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil
    }

    static func englishNames(for videoID: String, session: URLSession) async throws -> (title: String, artist: String)? {
        guard isValidVideoID(videoID) else { return nil }
        let endpoint = URL(string: "https://www.youtube.com/oembed")!.appending(queryItems: [
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoID)"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "hl", value: "en"),
        ])
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.httpShouldHandleCookies = false
        let (data, response) = try await session.data(for: request, delegate: AllowlistRedirects { _ in false })
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 400, 401, 403, 404, 410: return nil
        case 200: break
        default: throw URLError(.badServerResponse)
        }
        guard data.count <= 64 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        let item = try JSONDecoder().decode(Item.self, from: data)
        guard item.type == "video", item.provider_name == "YouTube" else { return nil }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = item.author_name.trimmingCharacters(in: .whitespacesAndNewlines)
        let topic = " - Topic"
        if artist.hasSuffix(topic) {
            artist = String(artist.dropLast(topic.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return (title, artist)
    }

    private struct Item: Decodable {
        let type: String
        let provider_name: String
        let title: String
        let author_name: String
    }
}
