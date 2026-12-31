import CryptoKit
import Foundation

// 캐시 파일 이름을 URL 의 SHA256 16진 문자열로 짓는 방식은
// cshariq/Sapphire @45341a6 Sapphire/Services/Music/MusicReliabilityPolicies.swift (AGPL-3.0) 의 해시 키를 참고했다(코드 새로 씀).

/// 앨범아트 디스크 캐시(`~/Library/Caches/achird notch/Artwork`). 허용 호스트(`isAllowedArtworkHost`)만 내려받는다.
public actor ArtworkCache {
    public static let defaultDirectory: URL = URL.cachesDirectory
        .appending(path: "achird notch/Artwork", directoryHint: .isDirectory)
    /// 이보다 큰 응답은 버린다.
    static let maxBytes = 5 * 1024 * 1024
    /// 이만큼 쌓이면 오래 전에 받은 것부터 절반을 지운다. 지운 그림은 그 곡이 다시 나올 때 새로 받는다.
    static let maxFiles = 400

    private let directory: URL
    private let fetch: @Sendable (URL) async throws -> Data

    public init(directory: URL = ArtworkCache.defaultDirectory,
                fetch: @escaping @Sendable (URL) async throws -> Data = ArtworkCache.liveFetch) {
        self.directory = directory
        self.fetch = fetch
    }

    public func image(for url: URL) async -> Data? {
        guard isAllowedArtworkHost(url) else { return nil }
        let file = directory.appending(path: Self.fileName(for: url))
        if let cached = try? Data(contentsOf: file) { return cached }
        guard let data = try? await fetch(url), !data.isEmpty, data.count <= Self.maxBytes else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        prune()
        return data
    }

    private func prune() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > Self.maxFiles else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 < $1.1 }).dropLast(Self.maxFiles / 2) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    static func fileName(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 실제 다운로드. 허용 호스트 밖으로 가는 리디렉션은 따라가지 않는다.
    public static let liveFetch: @Sendable (URL) async throws -> Data = { url in
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10),
                                                                delegate: AllowlistRedirects(allow: isAllowedArtworkHost))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let final = http.url, isAllowedArtworkHost(final) else { throw URLError(.badServerResponse) }
        return data
    }
}

/// 허용 목록 밖으로 가는 리디렉션은 따라가지 않는다(3xx 응답이 그대로 돌아온다). 앨범아트와 날씨가 쓴다.
final class AllowlistRedirects: NSObject, URLSessionTaskDelegate {
    private let allow: @Sendable (URL) -> Bool

    init(allow: @escaping @Sendable (URL) -> Bool) { self.allow = allow }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url.map(allow) == true ? request : nil
    }
}
