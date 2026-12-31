import Foundation

/// 몇 초만 보이는 결과 알림의 차례. 맨 앞 하나만 시간을 쓴다. 함께 재면 동시에 온 두 번째는 보이기 전에 끝난다.
public struct ResultQueue: Sendable {
    /// 기다리는 알림이 있을 때 앞 알림이 더 머무는 상한(초).
    public static let crowdedSeconds: TimeInterval = 3

    private var waiting: [(id: String, seconds: TimeInterval)] = []
    /// 맨 앞 알림이 내려갈 시각. 비면 nil.
    public private(set) var deadline: Date?

    public init() {}

    public var ids: [String] { waiting.map(\.id) }

    /// 이미 있는 id 는 제자리에서 새 시간으로 바꾼다.
    public mutating func add(_ id: String, seconds: TimeInterval, now: Date) {
        if let i = waiting.firstIndex(where: { $0.id == id }) {
            waiting[i].seconds = seconds
            if i == 0 { deadline = nil }
        } else {
            waiting.append((id, seconds))
        }
        run(now)
    }

    public mutating func remove(_ id: String, now: Date) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i)
        if i == 0 { deadline = nil }
        run(now)
    }

    private mutating func run(_ now: Date) {
        guard let head = waiting.first else { return }
        let end = deadline ?? now.addingTimeInterval(head.seconds)
        deadline = waiting.count > 1 ? min(end, now.addingTimeInterval(Self.crowdedSeconds)) : end
    }
}
