public enum DragPhase: Equatable, Sendable { case entered, exited, dropped }

/// 드롭 영역 안팎 판정. 진입·이탈은 바뀔 때만, 종료(이탈·끝·드롭)는 안에 있을 때 한 번만 알린다.
public struct DragTracker: Sendable {
    public private(set) var inside = false

    public init() {}

    public mutating func move(inside now: Bool) -> DragPhase? {
        guard now != inside else { return nil }
        inside = now
        return now ? .entered : .exited
    }

    public mutating func finish(_ phase: DragPhase) -> DragPhase? {
        guard inside else { return nil }
        inside = false
        return phase
    }

    /// 드롭 존을 콜백 없이 빠져나갔을 때(버튼 감시·숨김) 다음 드래그가 다시 진입하도록 비운다.
    public mutating func reset() { inside = false }
}
