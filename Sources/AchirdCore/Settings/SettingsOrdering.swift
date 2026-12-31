import Foundation

/// 저장된 순서를 화면에 보일 완전한 순서로 고친다: 처음 나온 순서대로 중복 없이, 빠진 항목은 `allCases` 순서로 뒤에 붙인다.
/// (앱 업데이트로 항목이 늘어도 예전 설정 때문에 목록에서 사라지지 않게 한다.)
public func completedOrder<T: CaseIterable & Hashable>(_ stored: [T]) -> [T] {
    var seen = Set<T>()
    return stored.filter { seen.insert($0).inserted } + T.allCases.filter { !seen.contains($0) }
}

/// 설정 화면의 음악 출처 한 줄. `AppSettings.musicSourceOrder` 는 **켜진** 출처만 우선순위 순으로 담는다.
public struct MusicSourceRow: Equatable, Sendable {
    public var kind: MusicSourceKind
    public var isEnabled: Bool

    public init(kind: MusicSourceKind, isEnabled: Bool) {
        self.kind = kind
        self.isEnabled = isEnabled
    }
}

/// 켜진 출처를 저장된 순서대로, 꺼진 출처를 그 뒤에 보인다.
public func musicSourceRows(from stored: [MusicSourceKind]) -> [MusicSourceRow] {
    let on = completedOrder(stored).filter(stored.contains)
    let off = MusicSourceKind.allCases.filter { !on.contains($0) }
    return on.map { MusicSourceRow(kind: $0, isEnabled: true) } + off.map { MusicSourceRow(kind: $0, isEnabled: false) }
}

/// 화면에서 고친 줄들을 저장 형식(켜진 출처만, 줄 순서대로)으로 되돌린다.
public func musicSourceOrder(from rows: [MusicSourceRow]) -> [MusicSourceKind] {
    rows.filter(\.isEnabled).map(\.kind)
}

/// `from` 줄을 `onto` 줄 위에 놓았을 때 `Array.move(fromOffsets:toOffset:)` 에 줄 목적지. 끌어 놓은 줄이 놓은 줄의 자리를 차지한다
/// (아래로 끌면 그 줄 아래, 위로 끌면 그 줄 위).
public func dropMoveOffset(from: Int, onto: Int) -> Int { onto > from ? onto + 1 : onto }

/// 줄 전체를 끌 때 그 줄이 지금 차지할 자리. 끄는 줄의 앞 가장자리가 옆 줄의 가운데를 넘으면 자리를 바꾼다.
/// `offset` 은 원래 자리에서 끌려간 거리(아래가 +), `heights` 는 지금 순서대로의 줄 높이.
public func dragTarget(from: Int, offset: Double, heights: [Double]) -> Int {
    guard heights.indices.contains(from) else { return from }
    var target = from
    var edge = 0.0 // 지금까지 지나온 줄의 높이
    if offset > 0 {
        while target + 1 < heights.count, offset > edge + heights[target + 1] / 2 {
            target += 1
            edge += heights[target]
        }
    } else {
        while target > 0, -offset > edge + heights[target - 1] / 2 {
            target -= 1
            edge += heights[target]
        }
    }
    return target
}
