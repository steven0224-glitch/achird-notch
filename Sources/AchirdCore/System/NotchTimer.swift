import Foundation
import Observation

/// 노치 타이머: 고른 시간 뒤에 한 번 알린다. 앱을 끝내면 사라진다.
@MainActor @Observable
public final class NotchTimer {
    public struct Run: Equatable, Sendable {
        public let start: Date
        public let end: Date

        /// "4분 남음"(분 올림). 지났으면 nil.
        public func statusText(at now: Date) -> String? {
            end > now ? KeepAwake.durationText(end.timeIntervalSince(now)) + String(localized: " 남음") : nil
        }
    }

    /// 메뉴에서 고르는 시간(초).
    nonisolated public static let choices: [TimeInterval] = [5 * 60, 10 * 60, 25 * 60]

    /// 직접 적은 시간(초). "40", "40분", "1시간 30분", "1h 30m", "1:30"(시간:분)을 읽는다. 1분~24시간이 아니거나 모르는 글이면 nil.
    nonisolated public static func duration(from text: String) -> TimeInterval? {
        let text = text.lowercased().filter { !$0.isWhitespace }
        let parts: (Substring?, Substring?)
        if let m = text.wholeMatch(of: /([0-9]{1,4})(?:분|m|mins?|minutes?)?/) { parts = (nil, m.1) }
        else if let m = text.wholeMatch(of: /([0-9]{1,2})(?:시간|h|hrs?|hours?)(?:([0-9]{1,2})(?:분|m|mins?|minutes?)?)?/) { parts = (m.1, m.2) }
        else if let m = text.wholeMatch(of: /([0-9]{1,2}):([0-5][0-9])/) { parts = (m.1, m.2) }
        else { return nil }
        let minutes = (parts.0.flatMap { Int($0) } ?? 0) * 60 + (parts.1.flatMap { Int($0) } ?? 0)
        return (1...24 * 60).contains(minutes) ? TimeInterval(minutes * 60) : nil
    }

    /// 좁은 자리의 남은 시간. 마지막 1분은 "42초", 그 위로는 분 올림 "4분", "1시간 30분".
    /// `compact` 는 거품용: 숫자만, 100분부터는 "2h".
    nonisolated public static func shortText(_ seconds: TimeInterval, compact: Bool = false) -> String {
        let left = max(0, seconds.rounded())
        if left <= 60 { return "\(Int(left))" + (compact ? "" : String(localized: "초")) }
        guard compact else { return KeepAwake.durationText(left) }
        let minutes = Int((left / 60).rounded(.up))
        return minutes < 100 ? "\(minutes)" : "\((minutes + 59) / 60)h"
    }

    /// `shortText` 가 바뀌는 시각들: 지금, 끝에서 1분 간격, 마지막 1분은 1초 간격.
    nonisolated public static func ticks(for run: Run, from now: Date) -> [Date] {
        let left = run.end.timeIntervalSince(now)
        guard left > 0 else { return [now] }
        let minutes = left > 60 ? stride(from: (left / 60).rounded(.up) - 1, through: 1, by: -1).map { $0 * 60 } : []
        let seconds = stride(from: min(59, left.rounded(.up) - 1), through: 0, by: -1)
        return [now] + (minutes + seconds).map { run.end.addingTimeInterval(-$0) }
    }

    public private(set) var run: Run?
    /// 시간이 다 됐다(고른 초). 직접 끈 것은 알리지 않는다.
    @ObservationIgnored public var onFinish: ((TimeInterval) -> Void)?

    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var expiry: Task<Void, Never>?

    public init(now: @escaping @Sendable () -> Date = Date.init) { self.now = now }

    /// 지금부터 새로 잰다. 돌던 타이머는 바뀐다.
    public func start(_ duration: TimeInterval) {
        let start = now()
        run = Run(start: start, end: start.addingTimeInterval(duration))
        schedule()
    }

    /// 도는 타이머를 늘린다. 멈춰 있으면 아무 일도 없다.
    public func extend(by seconds: TimeInterval) {
        guard let run else { return }
        self.run = Run(start: run.start, end: run.end.addingTimeInterval(seconds))
        schedule()
    }

    public func stop() {
        expiry?.cancel()
        expiry = nil
        run = nil
    }

    /// 다 됐으면 끄고 알린다. 아직이면 끝나는 시각에 다시 본다(시계가 바뀌어 일찍 깨도 맞게).
    public func finishIfDue() {
        guard let run else { return }
        guard run.end <= now() else { return schedule() }
        stop()
        onFinish?(run.end.timeIntervalSince(run.start))
    }

    private func schedule() {
        expiry?.cancel()
        guard let run else { return }
        // Task.sleep 은 연속 시계라 맥이 잠든 동안에도 흐른다. 깬 뒤 지난 타이머는 바로 알린다.
        let delay = max(0, run.end.timeIntervalSince(now()))
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.finishIfDue()
        }
    }
}
