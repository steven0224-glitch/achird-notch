import Foundation

/// 같은 녹음의 가사를 찾아 메모리에 보관한다. 한글 발음 표기는 원문 조회에만 쓴다.
public actor LyricsClient {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    typealias EnglishNames = @Sendable (String) async throws -> (title: String, artist: String)?
    typealias KoreanOriginal = @Sendable (LyricsTrack) async throws -> TrackLyrics?
    private let fetch: Fetch
    private let englishNames: EnglishNames
    private let koreanOriginal: KoreanOriginal
    private let now: @Sendable () -> Date
    private var cache: [(track: LyricsTrack, lyrics: TrackLyrics, expires: Date)] = []
    private var retryAfter = Date.distantPast

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        let session = URLSession(configuration: configuration)
        let redirects = AllowlistRedirects {
            $0.scheme == "https" && $0.host == "lrclib.net" && $0.port == nil
        }
        self.fetch = { request in
            let (data, response) = try await session.data(for: request, delegate: redirects)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
        self.englishNames = { id in try await YouTubeTrackMetadata.englishNames(for: id, session: session) }
        self.koreanOriginal = { track in try await KoreanLyricsCatalog.original(for: track, session: session) }
        self.now = Date.init
    }

    init(now: @escaping @Sendable () -> Date = Date.init, englishNames: @escaping EnglishNames = { _ in nil },
         koreanOriginal: @escaping KoreanOriginal = { _ in nil },
         fetch: @escaping Fetch) {
        self.now = now
        self.englishNames = englishNames
        self.koreanOriginal = koreanOriginal
        self.fetch = fetch
    }

    public func lyrics(for track: LyricsTrack) async throws -> TrackLyrics {
        try Task.checkCancellation()
        if let index = cache.firstIndex(where: { $0.track == track }) {
            let entry = cache.remove(at: index)
            if entry.expires > now() {
                cache.append(entry)
                return entry.lyrics
            }
        }
        let result = try await resolve(track)
        try Task.checkCancellation()
        cache.removeAll { $0.track == track || $0.expires <= now() }
        if cache.count >= 24 { cache.removeFirst() }
        let lifetime: TimeInterval = (result == .unavailable || result == .koreanOriginalUnavailable) ? 300 : 86_400
        cache.append((track, result, now().addingTimeInterval(lifetime)))
        return result
    }

    private func resolve(_ track: LyricsTrack) async throws -> TrackLyrics {
        let checkMissing = track.youtubeVideoID != nil || OriginalLyricsTiming.containsHangul(track.artist)
            || OriginalLyricsTiming.containsHangul(track.title)
        var result: TrackLyrics
        do {
            result = try await lookup(track)
            if result == .unavailable, let id = track.youtubeVideoID {
                try Task.checkCancellation()
                if let names = try await englishNames(id), let alternate = track.usingNames(title: names.title, artist: names.artist) {
                    result = try await lookup(alternate)
                }
            }
        } catch {
            try Task.checkCancellation()
            if checkMissing, !Self.isOfflineError(error), let native = try await koreanOriginal(track) { return native }
            throw error
        }
        let romanized = OriginalLyricsTiming.looksRomanized(result)
        // 한글 평문만 있으면 동일 녹음의 구절별 시간표도 찾아본다.
        let hasPlainOriginal: Bool
        if case .plain(let text) = result { hasPlainOriginal = OriginalLyricsTiming.containsHangul(text) }
        else { hasPlainOriginal = false }
        guard romanized || hasPlainOriginal || (result == .unavailable && checkMissing) else { return result }
        try Task.checkCancellation()
        do {
            if let native = try await koreanOriginal(track) {
                if case .plain(let text) = native, case .synced(let timings) = result {
                    return OriginalLyricsTiming.applying(text, to: timings)
                }
                return native
            }
        } catch {
            try Task.checkCancellation()
            // 시간표 조회가 실패해도 이미 확보한 한글 원문은 읽을 수 있다.
            if hasPlainOriginal { return result }
            throw error
        }
        return romanized ? .koreanOriginalUnavailable : result
    }

    private func lookup(_ track: LyricsTrack) async throws -> TrackLyrics {
        let decoder = JSONDecoder()
        var unconfirmed: TrackLyrics?
        var pronunciation: TrackLyrics?
        var hadGetResult = false
        if let data = try await request(track, search: false) {
            hadGetResult = true
            let record = try decoder.decode(Record.self, from: data)
            if record.matches(track), track.album.map(record.matchesAlbum) ?? true {
                let lyrics = record.lyrics
                if lyrics != .unavailable {
                    if track.duration == nil && track.album == nil {
                        unconfirmed = lyrics
                    } else if OriginalLyricsTiming.looksRomanized(lyrics) {
                        pronunciation = lyrics
                    } else {
                        return lyrics
                    }
                }
            }
        }
        if hadGetResult { try await Task.sleep(for: .milliseconds(250)) }
        guard let data = try await request(track, search: true) else { return pronunciation ?? .unavailable }
        let records = try decoder.decode([Record].self, from: data)
        var matches = records.filter { $0.matches(track) }
        var useClosestDuration = true
        if let album = track.album {
            let sameAlbum = matches.filter { $0.matchesAlbum(album) }
            if !sameAlbum.isEmpty {
                matches = sameAlbum
            } else {
                guard track.duration != nil else { return pronunciation ?? .unavailable }
                // 합본/싱글의 다른 앨범 표기는 길이가 맞는 후보들의 가사까지 일치할 때만 허용한다.
                useClosestDuration = false
            }
        }
        if useClosestDuration, let duration = track.duration, let distance = matches.map({ abs($0.duration - Double(duration)) }).min() {
            matches = matches.filter { abs($0.duration - Double(duration)) == distance }
        }
        // 같은 이름의 서로 다른 녹음이 남은 경우 첫 검색 결과를 임의로 쓰지 않는다.
        let candidates = matches.map(\.lyrics).filter { $0 != .unavailable }
        let originals = candidates.filter { $0.containsHangul && !OriginalLyricsTiming.looksRomanized($0) }
        if unconfirmed == nil, !originals.isEmpty, pronunciation != nil || candidates.contains(where: OriginalLyricsTiming.looksRomanized) {
            let synced = originals.filter { if case .synced = $0 { true } else { false } }
            let preferred = synced.isEmpty ? originals : synced
            if let first = preferred.first, preferred.allSatisfy({ $0 == first }) { return first }
        }
        guard let first = candidates.first, candidates.allSatisfy({ $0 == first }) else { return pronunciation ?? .unavailable }
        if let unconfirmed, unconfirmed != first { return .unavailable }
        return first
    }

    private func request(_ track: LyricsTrack, search: Bool) async throws -> Data? {
        try Task.checkCancellation()
        guard now() >= retryAfter else { throw URLError(.resourceUnavailable) }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lrclib.net"
        components.path = search ? "/api/search" : "/api/get"
        var query = [URLQueryItem(name: "track_name", value: track.title),
                     URLQueryItem(name: "artist_name", value: track.artist)]
        if !search, let album = track.album { query.append(URLQueryItem(name: "album_name", value: album)) }
        if !search, let duration = track.duration {
            query.append(URLQueryItem(name: "duration", value: String(duration)))
        }
        components.queryItems = query
        // form 디코더가 곡명 안의 더하기 기호를 공백으로 해석하지 않게 한다.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        // 앱 이름과 버전만 보낸다. 저장소 주소에는 계정 이름이 들어 있다.
        request.setValue("Achird Notch v\(version)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await fetch(request)
        switch response.statusCode {
        case 200:
            try Task.checkCancellation()
            guard data.count <= 4 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            return data
        case 404:
            return nil
        case 429, 503:
            let delay = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            let seconds = delay.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? (response.statusCode == 429 ? 60 : 1)
            let next = now().addingTimeInterval(seconds + Double.random(in: 0...1))
            retryAfter = max(retryAfter, next)
            throw URLError(.resourceUnavailable)
        default:
            throw URLError(.badServerResponse)
        }
    }

    private struct Record: Decodable {
        let trackName: String
        let artistName: String
        let albumName: String?
        let duration: Double
        let instrumental: Bool
        let syncedLyrics: String?
        let plainLyrics: String?

        var lyrics: TrackLyrics {
            if instrumental { return .instrumental }
            if let syncedLyrics {
                let lines = LRC.parse(syncedLyrics)
                if !lines.isEmpty {
                    let timed = TrackLyrics.synced(lines)
                    if let plainLyrics, OriginalLyricsTiming.containsHangul(plainLyrics),
                       OriginalLyricsTiming.looksRomanized(timed) {
                        return OriginalLyricsTiming.applying(plainLyrics, to: lines)
                    }
                    return timed
                }
            }
            if let plain = plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
                return .plain(plain)
            }
            return .unavailable
        }

        func matches(_ track: LyricsTrack) -> Bool {
            guard normalized(trackName) == normalized(track.title), normalized(artistName) == normalized(track.artist) else { return false }
            if let seconds = track.duration, abs(duration - Double(seconds)) > 2 { return false }
            return true
        }

        func matchesAlbum(_ album: String) -> Bool { normalized(albumName ?? "") == normalized(album) }

        private func normalized(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }
    private static func isOfflineError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed:
            return true
        default:
            return false
        }
    }
}

private extension TrackLyrics {
    var containsHangul: Bool {
        switch self {
        case .plain(let words): OriginalLyricsTiming.containsHangul(words)
        case .synced(let lines): lines.contains { OriginalLyricsTiming.containsHangul($0.text) }
        default: false
        }
    }
}
