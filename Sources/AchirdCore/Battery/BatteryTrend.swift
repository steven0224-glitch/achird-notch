import Foundation

/// 최근 12시간의 배터리 잔량(배터리 카드의 그래프). 시각·퍼센트·충전 여부만 남긴다.
public struct BatteryTrend: Codable, Equatable, Sendable {
    struct Sample: Codable, Equatable, Sendable { var at: Date; var percent: Int; var charging: Bool }
    /// 가로·세로 모두 0…1(세로는 위가 1). `charging` 은 이 점에서 다음 점까지 충전 중이었는지.
    public struct Point: Equatable, Sendable { public var x: Double; public var y: Double; public var charging: Bool }

    var samples: [Sample] = []
    static let window: TimeInterval = 12 * 3600
    /// 기록이 막 시작됐을 때 몇 분을 그래프 폭 전체로 늘이지 않는다.
    static let shortestSpan: TimeInterval = 600

    public init() {}

    /// 퍼센트나 충전 여부가 바뀐 때만 남긴다. 새로 남겼으면 true.
    public mutating func record(percent: Int, charging: Bool, now: Date) -> Bool {
        // 시계를 되돌리면 앞날 기록이 남아 선이 거꾸로 간다.
        samples.removeAll { $0.at > now }
        guard samples.last?.percent != percent || samples.last?.charging != charging else { return false }
        samples.append(Sample(at: now, percent: percent, charging: charging))
        // 창 왼쪽 끝에 걸친 선을 그리려면 창보다 오래된 기록이 하나 필요하다.
        if let first = samples.lastIndex(where: { $0.at <= now - Self.window }) { samples.removeFirst(first) }
        return true
    }

    /// 그래프 왼쪽 끝이 지금부터 얼마나 전인지. 기록이 12시간보다 짧으면 있는 만큼.
    public func span(now: Date) -> TimeInterval {
        min(Self.window, max(Self.shortestSpan, samples.first.map { now.timeIntervalSince($0.at) } ?? 0))
    }

    /// `seconds` 전과 비교한 잔량 변화(%포인트). 기록이 그만큼 길지 않으면 nil.
    public func change(over seconds: TimeInterval, percent: Int, now: Date) -> Int? {
        let then = now - seconds
        guard let i = samples.lastIndex(where: { $0.at <= then }) else { return nil }
        let before = samples[i], next = i + 1 < samples.count ? samples[i + 1] : Sample(at: now, percent: percent, charging: before.charging)
        let gap = next.at.timeIntervalSince(before.at)
        let t = gap > 0 ? then.timeIntervalSince(before.at) / gap : 0
        return percent - Int((Double(before.percent) + Double(next.percent - before.percent) * t).rounded())
    }

    public func points(percent: Int, charging: Bool, now: Date) -> [Point] {
        let span = span(now: now), start = now - span
        let line = samples.filter { $0.at < now } + [Sample(at: now, percent: percent, charging: charging)]
        return line.indices.compactMap { i in
            let s = line[i]
            if s.at >= start { return Point(x: s.at.timeIntervalSince(start) / span, y: Double(s.percent) / 100, charging: s.charging) }
            // 왼쪽 끝을 지나는 선은 끝에서 자른다.
            guard i + 1 < line.count, line[i + 1].at > start else { return nil }
            let next = line[i + 1], t = start.timeIntervalSince(s.at) / next.at.timeIntervalSince(s.at)
            return Point(x: 0, y: (Double(s.percent) + Double(next.percent - s.percent) * t) / 100, charging: s.charging)
        }
    }
}

/// 꺾은선의 `x` 자리 값. 점 사이는 곧은 선으로 잇고, 선이 닿지 않는 곳은 nil.
public func trendValue(at x: Double, in points: [(x: Double, y: Double)]) -> Double? {
    guard let next = points.firstIndex(where: { $0.x >= x }) else { return nil }
    guard next > 0 else { return points[0].x == x ? points[0].y : nil }
    let a = points[next - 1], b = points[next]
    return b.x > a.x ? a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x) : b.y
}
