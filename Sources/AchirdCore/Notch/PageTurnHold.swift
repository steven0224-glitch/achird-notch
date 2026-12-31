import CoreGraphics
import Foundation

/// 페이지를 넘긴 직후(휠·끌기·점) 포인터가 새 모양 밖에 남아도 노치가 스스로 접히지 않게 하는 판정.
/// 새 페이지가 더 낮거나 좁으면 가만히 있던 포인터가 모양 밖이 된다. 사용자가 포인터를 움직여 밖으로 나간 것이 아니므로
/// 옛·새 모양을 합친 영역 안에 있는 동안, 또는 넘긴 자리에서 움직이지 않는 동안은 안으로 친다.
/// 새 모양에 들어오거나 그 영역 밖으로 움직이면 붙잡기를 끝내고 보통 규칙(모양 안 = 안)으로 돌아간다.
public struct PageTurnHold: Sendable {
    private var area: CGRect?
    private var anchor: CGPoint?

    public init() {}

    public var isActive: Bool { area != nil }

    /// 페이지를 넘겼다(또는 끌기를 놓았다). 넘기기 전 포인터가 노치 안이었을 때만 붙잡는다. 연달아 넘기면 영역을 합친다.
    public mutating func turned(from old: CGRect, to new: CGRect, pointer: CGPoint, wasInside: Bool) {
        guard wasInside else { return }
        area = (area ?? .null).union(old).union(new)
        anchor = pointer
    }

    /// 포인터를 노치 안으로 치는가. `shape` 는 지금 보이는 모양(클릭 통과 판정 사각형).
    public mutating func contains(_ p: CGPoint, shape: CGRect) -> Bool {
        if shape.contains(p) {
            reset()
            return true
        }
        guard let area else { return false }
        let still = anchor.map { abs($0.x - p.x) <= Self.stillTolerance && abs($0.y - p.y) <= Self.stillTolerance } ?? false
        if still || area.contains(p) { return true }
        reset()
        return false
    }

    public mutating func reset() {
        area = nil
        anchor = nil
    }

    /// 이 안의 떨림은 움직임으로 보지 않는다(pt).
    public static let stillTolerance: CGFloat = 2
}

/// 탭을 눌러 높이가 다른 페이지로 넘기면 탭 줄이 포인터 밑에서 옮겨 간다. 그 뒤 잠깐은 옛 탭 줄 자리의 누름도 탭으로 친다
/// (빠르게 두 번째 탭을 누를 때 노치가 접히거나 그 자리로 온 세션 줄이 눌리지 않게).
public struct TabEcho: Sendable {
    private var row: CGRect?
    private var until: TimeInterval = -.infinity

    public init() {}

    /// 페이지가 넘어갔다. 포인터가 옛 탭 줄(이미 이어받은 자리 포함)에 있을 때만 이어받는다. 휠·키로 넘긴 것은 상관없다.
    public mutating func turned(from old: CGRect, pointer: CGPoint, at now: TimeInterval) {
        let oldRow = Self.row(of: old)
        if oldRow.contains(pointer) {
            row = oldRow
        } else if row?.contains(pointer) != true || now >= until {
            row = nil
        }
        until = now + Self.duration
    }

    private static func row(of page: CGRect) -> CGRect {
        CGRect(x: page.minX, y: page.minY + NotchLayout.dotsBottomPadding, width: page.width, height: NotchLayout.dotsHeight)
    }

    /// 옛 탭 줄 자리를 눌렀으면 그 탭 번호. 아니면 nil(보통 누름). 새 탭 줄과 겹치는 자리는 탭 단추가 직접 받는다.
    public func tab(at p: CGPoint, page: CGRect, count: Int, now: TimeInterval) -> Int? {
        guard let row, now < until, row.contains(p), !Self.row(of: page).contains(p), count > 0 else { return nil }
        let index = Int(((p.x - page.midX) / NotchLayout.tabWidth(page: page.width, count: count) + CGFloat(count) / 2).rounded(.down))
        return (0 ..< count).contains(index) ? index : nil
    }

    /// 페이지 스프링(0.4초)이 끝날 때까지.
    public static let duration: TimeInterval = 0.4
}
