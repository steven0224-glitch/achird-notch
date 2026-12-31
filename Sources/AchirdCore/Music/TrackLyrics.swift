import Foundation

/// 재생 상태나 경과 시간은 가사 조회 키에 포함하지 않는다.
public struct LyricsTrack: Hashable, Sendable {
    public private(set) var title: String
    public private(set) var artist: String
    public let album: String?
    public let duration: Int?
    public let youtubeVideoID: String?

    public init?(song: NowPlaying) {
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if song.source == .pear, artist.hasSuffix(" - Topic") {
            artist = String(artist.dropLast(" - Topic".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        self.title = title
        self.artist = artist
        if song.source == .pear, let id = song.youtubeVideoID, YouTubeTrackMetadata.isValidVideoID(id) {
            self.youtubeVideoID = id
        } else {
            self.youtubeVideoID = nil
        }
        self.album = song.album?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let value = song.duration, value.isFinite, value > 0 {
            guard (1...3600).contains(value.rounded()) else { return nil }
            self.duration = Int(value.rounded())
        } else {
            self.duration = nil
        }
    }

    /// 이름만 지역화한 같은 음원이다. 앨범과 재생 길이는 원래 녹음의 값을 써서 비교한다.
    func usingNames(title: String, artist: String) -> Self? {
        let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
        guard self.title.compare(title, options: options) != .orderedSame ||
                self.artist.compare(artist, options: options) != .orderedSame else { return nil }
        var copy = self
        copy.title = title
        copy.artist = artist
        return copy
    }
}

public struct LyricLine: Equatable, Sendable {
    public let time: Double
    /// 빈 문자열은 간주 또는 가사가 끝난 시점이다.
    public let text: String

    public init(time: Double, text: String) {
        self.time = time
        self.text = text
    }
}

public enum TrackLyrics: Equatable, Sendable {
    case synced([LyricLine])
    case plain(String)
    case instrumental
    case unavailable
    case koreanOriginalUnavailable

    public static func visibleOriginal(_ text: String, needsHangul: Bool) -> Self? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !needsHangul || OriginalLyricsTiming.containsHangul(text) else { return nil }
        return OriginalLyricsTiming.looksRomanized(.plain(text)) ? nil : .plain(text)
    }
}

/// 마지막으로 시작한 줄. 처음 가사가 시작되기 전에는 nil이며, 뒤로 탐색할 때도 같은 방식으로 구한다.
public func currentLyricIndex(in lines: [LyricLine], at elapsed: Double) -> Int? {
    guard elapsed.isFinite, elapsed >= 0 else { return nil }
    var lower = 0
    var upper = lines.count
    while lower < upper {
        let mid = lower + (upper - lower) / 2
        if lines[mid].time <= elapsed { lower = mid + 1 } else { upper = mid }
    }
    return lower > 0 ? lower - 1 : nil
}

enum LRC {
    static func parse(_ source: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        var offset = 0.0
        for rawLine in source.split(whereSeparator: \.isNewline) {
            let row = rawLine.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{feff}")))
            if row.lowercased().hasPrefix("[offset:"), row.hasSuffix("]") {
                if let milliseconds = Int(row.dropFirst(8).dropLast().trimmingCharacters(in: .whitespaces)) {
                    offset = Double(milliseconds) / 1_000
                }
                continue
            }
            var remainder = row[...]
            var times: [Double] = []
            while remainder.first == "[", let end = remainder.firstIndex(of: "]"),
                  let time = timestamp(remainder[remainder.index(after: remainder.startIndex)..<end]) {
                times.append(time)
                remainder = remainder[remainder.index(after: end)...].drop(while: \.isWhitespace)
            }
            guard !times.isEmpty else { continue }
            // Enhanced LRC의 단어 시간표는 한 줄 가사에서 숨긴다.
            let words = remainder.replacingOccurrences(of: #"<[0-9]{1,3}:[0-5]?[0-9](?:\.[0-9]{1,3})?>"#, with: "",
                                                        options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            lines.append(contentsOf: times.map { LyricLine(time: $0, text: words) })
        }
        guard lines.contains(where: { !$0.text.isEmpty }) else { return [] }
        return lines.sorted { $0.time < $1.time }.map { LyricLine(time: max(0, $0.time - offset), text: $0.text) }
    }

    private static func timestamp(_ tag: Substring) -> Double? {
        guard let match = tag.wholeMatch(of: /([0-9]{1,3}):([0-5]?[0-9](?:\.[0-9]{1,3})?)/),
              let minutes = Double(match.1), let seconds = Double(match.2) else { return nil }
        return minutes * 60 + seconds
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
