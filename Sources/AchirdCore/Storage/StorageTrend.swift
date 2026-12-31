import Foundation

/// 하루에 한 번 남긴 사용량으로 "며칠 새 얼마나 더 썼는지"를 구한다. 용량 숫자와 날짜만 남긴다.
public struct StorageTrend: Codable, Equatable, Sendable {
    struct Sample: Codable, Equatable, Sendable { var day: Date; var used: Int64 }
    public struct Change: Equatable, Sendable { public var days: Int; public var bytes: Int64 }

    var samples: [Sample] = []
    static let window = 7

    public init() {}

    /// 그날 처음 잰 값만 남긴다. 새로 남겼거나 낡은·앞날 기록을 정리했으면 true.
    public mutating func record(used: Int64, now: Date, calendar: Calendar = .current) -> Bool {
        let today = calendar.startOfDay(for: now)
        // 시계를 되돌리면 앞날의 기록이 남아 오늘 값이 영영 안 들어가므로 함께 지운다.
        let kept = samples.filter { (0...Self.window).contains(Self.days(from: $0.day, to: today, calendar)) }
        if kept.contains(where: { Self.days(from: $0.day, to: today, calendar) == 0 }) {
            guard kept != samples else { return false }
            // 오늘 기록이 있어도 시계 역행으로 빠진 앞날 기록은 저장해 지운다.
            samples = kept
            return true
        }
        samples = kept + [Sample(day: today, used: used)]
        return true
    }

    /// 이레 안에서 가장 오래된 기록과의 차이. 오늘 기록뿐이면 nil.
    public func change(used: Int64, now: Date, calendar: Calendar = .current) -> Change? {
        let today = calendar.startOfDay(for: now)
        guard let first = samples.first(where: { (1...Self.window).contains(Self.days(from: $0.day, to: today, calendar)) })
        else { return nil }
        return Change(days: Self.days(from: first.day, to: today, calendar), bytes: used - first.used)
    }

    private static func days(from: Date, to: Date, _ calendar: Calendar) -> Int {
        // 시간대가 바뀌어도 자정 기준으로 일수를 맞춰 같은 날 중복 기록을 막는다.
        calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: to).day ?? -1
    }
}

extension VolumeCapacity {
    public enum Level: Sendable { case plenty, low, critical }

    /// 큰 디스크는 90% 를 써도 넉넉하므로 비율이 아니라 남은 양으로 본다. 25GB 는 macOS 큰 업데이트를 받을 만한 자리다.
    public var level: Level {
        availableImportant < 10_000_000_000 ? .critical : availableImportant < 25_000_000_000 ? .low : .plenty
    }
}
