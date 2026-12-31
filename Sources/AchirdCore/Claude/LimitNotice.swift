import Foundation

/// 5시간·주간 한도가 90% 를 넘으면 한도마다 한 번만 알리고, 그 한도가 초기화되면 풀렸다고 한 번 알린다(Claude·Gemini 공용).
struct LimitNotice {
    static let percent = 90.0
    private var noticed: [String: Date?] = [:]

    /// 90% 를 넘겼다고 알린 한도 중 막 초기화된 것의 종류. 새 측정이 없어도 초기화 시각이 지나면 풀린 것이다. `take` 보다 먼저 부른다.
    mutating func released(_ rows: [LimitRow], now: Date) -> [String] {
        let kinds = noticed.filter { kind, reset in
            if let reset, reset <= now { return true }
            guard let row = rows.first(where: { $0.kind == kind }), !row.isStale, row.percent < Self.percent else { return false }
            // 같은 창에서 89% 로 잠깐 내려온 것은 초기화가 아니다.
            guard let reset, let current = row.resetsAt else { return true }
            return current.timeIntervalSince(reset) > 60
        }.keys.sorted()
        for kind in kinds { noticed.removeValue(forKey: kind) }
        return kinds
    }

    /// 지금 알릴 한도. 오래된 값과 이미 초기화된 창의 값은 보지 않는다.
    mutating func take(_ rows: [LimitRow], now: Date) -> [LimitRow] {
        var due: [LimitRow] = []
        for row in rows where !row.isStale && row.resetsAt.map({ $0 > now }) != false {
            if row.percent >= Self.percent, Self.isNew(row, previousReset: noticed[row.kind], now: now) {
                noticed[row.kind] = row.resetsAt
                due.append(row)
            }
        }
        return due
    }

    /// 90% 미만 측정을 못 받고 새 창으로 넘어와도 `resetsAt` 변화나 만료로 다시 알린다.
    private static func isNew(_ row: LimitRow, previousReset: Date??, now: Date) -> Bool {
        guard let previous = previousReset else { return true }
        guard let previous else { return false }
        if previous <= now { return true }
        guard let current = row.resetsAt else { return false }
        return abs(current.timeIntervalSince(previous)) > 60
    }
}
