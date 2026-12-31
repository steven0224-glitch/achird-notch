import Foundation

public struct LiveActivity: Equatable, Sendable {
    public let kind: ActivityKind
    public let id: String
    public let expiresAt: Date?
    /// 거품 도움말·손쉬운 사용 이름으로 쓸 요약(Claude 거품의 "Claude 작업 2 · 승인 1"). 바뀌면 거품을 다시 그린다.
    public let detail: String?

    public init(kind: ActivityKind, id: String, expiresAt: Date? = nil, detail: String? = nil) {
        self.kind = kind
        self.id = id
        self.expiresAt = expiresAt
        self.detail = detail
    }

    /// 이 알림을 보낸 AI(`TaskProgressCenter` 의 id 앞머리). 누르면 그 페이지를 연다.
    public var agent: ActivityKind? {
        guard kind == .taskProgress else { return nil }
        return [ActivityKind.claude, .gemini, .gpt].first { id.hasPrefix($0.rawValue + "-") }
    }
}

/// 활성화된 종류 중 만료되지 않은 것을 `priority` 순으로 골라 첫 항목을 돌려준다.
/// `priority` 에 없는 종류는 가장 뒤로 밀린다.
public func selectActivity(_ items: [LiveActivity], priority: [ActivityKind],
                           enabled: Set<ActivityKind>, now: Date) -> LiveActivity? {
    func rank(_ k: ActivityKind) -> Int { priority.firstIndex(of: k) ?? Int.max }
    return items
        .filter { $0.isShown(enabled: enabled, now: now) }
        .min { rank($0.kind) < rank($1.kind) }
}

/// 접힌 노치에 보일 것: 날개 하나와 노치 왼쪽 위성 거품들. 같은 활동은 한 곳에만 있다.
public struct ActivityDisplay: Equatable, Sendable {
    public var wing: LiveActivity?
    /// 노치에 가까운 쪽부터.
    public var satellites: [LiveActivity]

    public init(wing: LiveActivity?, satellites: [LiveActivity]) {
        self.wing = wing
        self.satellites = satellites
    }
}

/// 날개는 위성 종류를 뺀 나머지에서 `selectActivity` 로 고른다(음악이 없어도 위성 종류는 날개에 오르지 않는다).
/// 거품은 켜져 있고 만료 전인 위성 종류를 종류마다 하나씩, `priority` 순으로(없는 종류는 뒤에, 기본 순서대로).
public func selectDisplay(_ items: [LiveActivity], priority: [ActivityKind],
                          enabled: Set<ActivityKind>, now: Date) -> ActivityDisplay {
    func rank(_ k: ActivityKind) -> Int { priority.firstIndex(of: k) ?? Int.max }
    let wing = selectActivity(items.filter { !$0.kind.isSatellite }, priority: priority, enabled: enabled, now: now)
    let kinds = ActivityKind.satelliteKinds.enumerated()
        .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
        .map(\.element)
    let satellites = kinds.compactMap { k in items.first { $0.kind == k && $0.isShown(enabled: enabled, now: now) } }
    return ActivityDisplay(wing: wing, satellites: satellites)
}

extension LiveActivity {
    fileprivate func isShown(enabled: Set<ActivityKind>, now: Date) -> Bool {
        enabled.contains(kind) && (expiresAt.map { $0 >= now } ?? true)
    }
}

/// 곡 변경 띠 거르기: 노치가 큰 상태(펼침·드롭 존)일 때 떠 있던 띠는 접힌 뒤 남은 시간에도 띄우지 않는다
/// (펼친 노치에서는 띠를 보이지 않고, 접힐 때 지난 곡 변경이 뒤늦게 내려오지 않게).
public struct PeekGate: Sendable {
    private var dropped: Set<String> = []

    public init() {}

    public mutating func filter(_ items: [LiveActivity], notchIsLarge: Bool) -> [LiveActivity] {
        let peeks = Set(items.filter { $0.kind == .musicPeek }.map(\.id))
        dropped.formIntersection(peeks) // 사라진 띠는 잊는다.
        if notchIsLarge { dropped.formUnion(peeks) }
        return items.filter { !dropped.contains($0.id) }
    }
}

extension ActivityKind {
    /// 날개 대신 노치 왼쪽 위성 거품으로만 보이는 종류. 몇 시간씩 이어져 날개를 차지하면 음악 날개를 가린다
    /// (사용자 결정 2026-11-06, Task 29). 순위에 없을 때의 거품 순서이기도 하다.
    public static let satelliteKinds: [ActivityKind] = [.camera, .microphone, .caffeine, .claude, .gemini, .gpt, .timer]

    public var isSatellite: Bool { Self.satelliteKinds.contains(self) }

    /// 날개 내용이 같은 종류끼리 같은 값. 이 값이 바뀔 때만 날개 교체 전환을 한다(곡 변경 띠는 음악 날개를 그대로 쓴다).
    public var wingsIdentity: ActivityKind { self == .musicPeek ? .music : self }
}
