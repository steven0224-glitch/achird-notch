import Foundation

/// 최근 1분의 CPU·GPU·메모리 사용률(시스템 카드의 그래프). 값은 0…1, 읽지 못한 값은 nil.
public struct UsageTrend: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        /// 부팅 뒤 지난 시간(`systemUptime`). 시계를 바꾸거나 잠자도 간격이 흐트러지지 않는다.
        public var at: TimeInterval
        public var cpu: Double?
        public var gpu: Double?
        public var memory: Double?
    }

    public static let window: TimeInterval = 60
    public private(set) var samples: [Sample] = []

    public init() {}

    mutating func add(_ sample: Sample) {
        samples.append(sample)
        // 창 왼쪽 끝에 걸친 선을 그리려면 창보다 오래된 값이 하나 필요하다.
        if let first = samples.lastIndex(where: { $0.at <= sample.at - Self.window }) { samples.removeFirst(first) }
    }

    /// 마지막 값이 오른쪽 끝(x 1)인 선. x 는 창 밖이면 음수다.
    public func line(_ value: KeyPath<Sample, Double?>) -> [(x: Double, y: Double)] {
        guard let last = samples.last else { return [] }
        return samples.compactMap { s in s[keyPath: value].map { (1 - (last.at - s.at) / Self.window, min(max($0, 0), 1)) } }
    }
}
