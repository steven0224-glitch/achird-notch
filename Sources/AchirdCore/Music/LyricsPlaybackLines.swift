import Foundation

/// 다음 가사를 읽을 시간을 주되 제공자의 시각과 플레이어의 재생 위치는 그대로 쓴다.
public enum LyricDisplayTiming {
    private static let lead: TimeInterval = 0.35

    public static func index(in lines: [LyricLine], at elapsed: TimeInterval) -> Int? {
        guard elapsed.isFinite, elapsed >= 0 else { return nil }
        let current = currentLyricIndex(in: lines, at: elapsed)
        if let upcoming = next(in: lines, after: current), elapsed >= upcoming.start {
            return upcoming.index
        }
        return current
    }

    public static func nextStart(in lines: [LyricLine], after index: Int) -> TimeInterval? {
        guard lines.indices.contains(index) else { return nil }
        return next(in: lines, after: index)?.start
    }

    /// 화면을 다시 그릴 다음 때까지 남은 시간(초). 구절이 바뀌는 순간이거나, 그 사이가 길면 1초 뒤다.
    public static func nextWake(in lines: [LyricLine], at elapsed: TimeInterval, rate: Double = 1) -> TimeInterval {
        let beat: TimeInterval = 1
        guard elapsed.isFinite, rate.isFinite, rate > 0,
              let start = next(in: lines, after: index(in: lines, at: elapsed))?.start else { return beat }
        // 반올림 때문에 경계 바로 앞에서 깨면 한 박자를 놓치므로 조금 지나서 깬다.
        return min(beat, max(0, start - elapsed) / rate + 0.005)
    }

    private static func next(in lines: [LyricLine], after current: Int?) -> (index: Int, start: TimeInterval)? {
        var index = current.map { $0 + 1 } ?? 0
        guard lines.indices.contains(index) else { return nil }
        let cue = lines[index].time
        // 같은 시각에 여러 줄이 있으면 실제 재생 위치를 찾을 때와 같이 마지막 줄을 쓴다.
        while index + 1 < lines.count, lines[index + 1].time == cue { index += 1 }
        if lines[index].text.isEmpty { return (index, cue) }
        // 아주 짧은 구절은 다음 구절과의 중간점을 지나야 넘긴다.
        let earliest = current.map { lines[$0].time + (cue - lines[$0].time) * 0.5 } ?? 0
        return (index, max(earliest, cue - lead))
    }
}

extension TrackLyrics {
    /// 공급자의 시간표를 우선한다. 시간표 없는 원문은 표시용으로만 줄 위치를 추정한다.
    public func playbackLines(duration: TimeInterval?) -> [LyricLine]? {
        switch self {
        case .synced(let lines):
            return lines
        case .plain(let text):
            guard let duration, duration.isFinite, duration > 0 else { return nil }
            let lines = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard lines.count >= 3, duration >= Double(lines.count) * 0.42 else { return nil }

            // 긴 줄에 시간을 더 주되 한 줄의 길이가 곡 전체 배분을 좌우하지 않게 한다.
            let weights = lines.map { sqrt(Double($0.count)) }
            let total = weights.reduce(0, +)
            var covered = 0.0
            return zip(lines, weights).map { line, weight in
                let start = covered / total * duration
                covered += weight
                return LyricLine(time: start, text: line)
            }
        default:
            return nil
        }
    }
}
