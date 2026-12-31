import Foundation

/// 위성 거품을 숨기는 동안.
public enum BubbleHide: CaseIterable, Sendable {
    case hour, today, untilShown

    public var title: String {
        switch self {
        case .hour: String(localized: "1시간")
        case .today: String(localized: "오늘 하루")
        case .untilShown: String(localized: "다시 켤 때까지")
        }
    }

    /// 다시 보일 시각. 오늘 하루는 자정까지, 다시 켤 때까지는 `distantFuture`.
    public func end(from now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .hour: now + 3600
        case .today: calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now + 86_400
        case .untilShown: .distantFuture
        }
    }
}
