import Foundation

/// 오늘 Claude 가 끝낸 작업·일한 구간·5시간 한도. 시각과 숫자만 담는다(제목·명령·답은 없다). 날이 바뀌면 지난 한도는 버리고, 일한 구간은 이레 동안 둔다.
public struct ClaudeDayLog: Codable, Equatable, Sendable {
    public struct Work: Codable, Equatable, Sendable {
        public let start: Date
        public let end: Date
        /// 답으로 끝났다. 멈추거나 오류로 끝난 일은 시간만 센다.
        public let finished: Bool
    }

    public struct Limit: Codable, Equatable, Sendable {
        public let at: Date
        public let percent: Double
        public init(at: Date, percent: Double) { self.at = at; self.percent = percent }
    }

    public private(set) var works: [Work] = []
    public private(set) var limits: [Limit] = []
    /// 오늘을 넣은 이레의 일한 구간(`week`). `works` 는 오늘 것만이다.
    public private(set) var history: [Work] = []

    public init() {}

    /// `history` 가 없던 파일은 오늘 것부터 쌓는다.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        works = try c.decode([Work].self, forKey: .works)
        limits = try c.decode([Limit].self, forKey: .limits)
        history = try c.decodeIfPresent([Work].self, forKey: .history) ?? works
    }

    mutating func addWork(from start: Date, to end: Date, finished: Bool, calendar: Calendar = .current) {
        let work = Work(start: min(start, end), end: end, finished: finished)
        works.append(work)
        history.append(work)
        prune(now: end, calendar: calendar)
    }

    /// 값이 그대로면 5분에 한 번만 남긴다. 바뀌면 바로 남긴다.
    /// - Returns: 남겼는가.
    @discardableResult
    mutating func addLimit(_ percent: Double, at: Date, calendar: Calendar = .current) -> Bool {
        if let last = limits.last, last.percent == percent, at.timeIntervalSince(last.at) < 300 { return false }
        limits.append(Limit(at: at, percent: percent))
        prune(now: at, calendar: calendar)
        return true
    }

    mutating func prune(now: Date, calendar: Calendar = .current) {
        let day = calendar.startOfDay(for: now)
        works.removeAll { $0.end < day }
        limits.removeAll { $0.at < day }
        let week = calendar.date(byAdding: .day, value: 1 - Self.weekDays, to: day) ?? day
        history.removeAll { $0.end < week }
        // shortcut: 하루 1,000개까지. 하루에 그보다 많이 끝내면 이른 것부터 빠진다.
        if works.count > 1000 { works.removeFirst(works.count - 1000) }
        if history.count > 5000 { history.removeFirst(history.count - 5000) }
        if limits.count > 1000 { limits.removeFirst(limits.count - 1000) }
    }

    public struct Summary: Equatable, Sendable {
        public let finished: Int
        /// 여러 세션이 함께 일한 시간은 한 번만 센다. 이른 순.
        public let busy: [ClosedRange<Date>]
        public let limits: [Limit]
        /// 그래프의 가로 범위: 오늘 첫 기록이 있는 시각(정시) ~ 지금.
        public let span: ClosedRange<Date>

        public var busySeconds: TimeInterval { busy.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) } }
        public var peak: Double? { limits.map(\.percent).max() }
        public var isEmpty: Bool { busy.isEmpty && limits.isEmpty }
    }

    /// `running` 은 아직 끝나지 않은 작업의 시작 시각들.
    public func summary(now: Date, running: [Date] = [], calendar: Calendar = .current) -> Summary {
        let day = calendar.startOfDay(for: now)
        let today = works.filter { $0.end >= day && $0.end <= now }
        let busy = Self.merged(today.map { ($0.start, $0.end) } + running.map { ($0, now) }, from: day, to: now)
        let limits = self.limits.filter { $0.at >= day && $0.at <= now }
        let first = [busy.first?.lowerBound, limits.first?.at].compactMap { $0 }.min() ?? now
        let hour = calendar.dateInterval(of: .hour, for: first)?.start ?? first
        // 한 시간도 안 된 기록이 가로로 늘어나 보이지 않게 적어도 한 시간을 둔다.
        return Summary(finished: today.filter(\.finished).count, busy: busy, limits: limits,
                       span: max(day, min(hour, now.addingTimeInterval(-3600)))...now)
    }

    public static let weekDays = 7

    public struct DayTotal: Equatable, Sendable {
        /// 그날 0시.
        public let day: Date
        public let finished: Int
        public let busySeconds: TimeInterval
    }

    /// 엿새 전부터 오늘까지 하루씩. 자정을 넘긴 일은 시간을 날마다 나누고, 끝난 작업은 끝난 날에 센다.
    public func week(now: Date, running: [Date] = [], calendar: Calendar = .current) -> [DayTotal] {
        let today = calendar.startOfDay(for: now)
        let ranges = history.map { ($0.start, $0.end) } + running.map { ($0, now) }
        return (1 - Self.weekDays ... 0).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            let busy = Self.merged(ranges, from: day, to: min(next, now))
            return DayTotal(day: day, finished: history.filter { $0.finished && $0.end >= day && $0.end < next && $0.end <= now }.count,
                            busySeconds: busy.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) })
        }
    }

    /// 겹친 구간을 합치고 `from`~`to` 로 자른다. 이른 순.
    private static func merged(_ ranges: [(Date, Date)], from: Date, to: Date) -> [ClosedRange<Date>] {
        var out: [ClosedRange<Date>] = []
        for (start, end) in ranges.map({ (max($0.0, from), min($0.1, to)) }).filter({ $0.0 < $0.1 }).sorted(by: { $0.0 < $1.0 }) {
            if let last = out.last, start <= last.upperBound {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, end)
            } else {
                out.append(start...end)
            }
        }
        return out
    }
}

/// 하루 기록 파일 하나. 쓰기는 메인 밖에서 차례로 한다.
public final class ClaudeDayFile: Sendable {
    public static let defaultURL = URL.applicationSupportDirectory.appending(path: "achird notch/claude-day.json", directoryHint: .notDirectory)
    private let url: URL
    private let queue = DispatchQueue(label: "achird.claude-day", qos: .utility)

    public init(url: URL = ClaudeDayFile.defaultURL) { self.url = url }

    public func load() -> ClaudeDayLog {
        (try? JSONDecoder().decode(ClaudeDayLog.self, from: Data(contentsOf: url))) ?? ClaudeDayLog()
    }

    public func save(_ log: ClaudeDayLog) {
        queue.async { [url] in
            guard let data = try? JSONEncoder().encode(log) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 시험이 쓰기가 끝나기를 기다린다.
    func flush() { queue.sync {} }
}
