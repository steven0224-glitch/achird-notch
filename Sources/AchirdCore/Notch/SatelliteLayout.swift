// cshariq/Sapphire @45341a6 Sapphire/Notch/NotchSatellites.swift (AGPL-3.0) 의 "동시 활동을 노치 옆 원으로" 생각만 참고했다
// (조사 문서 harvest U23). 값은 사용자가 고른 데모(B)에서 왔고 코드는 새로 썼다.
import CoreGraphics

/// 노치 왼쪽 위성 거품 자리. 거품은 몸통(왼쪽 날개 포함) 왼쪽 끝에서 바깥으로 나란히 서고, 0 번이 노치에 가장 가깝다.
/// 거리는 노치 가운데에서 왼쪽으로 잰다. `shapeLeft` = 노치 가운데에서 지금 몸통 왼쪽 끝까지(`NotchShapeMetrics.left`).
public enum SatelliteLayout {
    /// 거품이 동시에 보일 수 있는 수(위성 종류마다 하나).
    public static var maxCount: Int { ActivityKind.satelliteKinds.count }

    /// `index` 번 거품 가운데까지의 거리.
    public static func centerDistance(index: Int, shapeLeft: CGFloat) -> CGFloat {
        shapeLeft + gap + diameter / 2 + CGFloat(index) * (diameter + gap)
    }

    /// 거품 `count` 개를 포함한 왼쪽 전체 폭: 맨 바깥 거품 왼쪽 끝까지. 거품이 없으면 몸통 그대로.
    public static func extent(count: Int, shapeLeft: CGFloat) -> CGFloat {
        shapeLeft + CGFloat(max(count, 0)) * (diameter + gap)
    }

    /// 패널이 덮어야 할 왼쪽 폭: 거품을 다 띄우고 왼쪽 날개가 내용 상한까지 찬 경우.
    public static func widestExtent(notch: CGSize, waitingLabelWidth: CGFloat = diameter) -> CGFloat {
        extent(count: maxCount, shapeLeft: notch.width / 2 + NotchLayout.wingWidth(content: NotchLayout.wingMaxContentWidth))
            + max(0, waitingLabelWidth - diameter)
    }

    /// 클릭 통과 경계에 넣을 화면 좌표(원점 좌하단) 사각형. 세로는 노치 높이 띠(화면 맨 위)의 가운데.
    public static func rects(count: Int, shapeLeft: CGFloat, notchRect: CGRect) -> [CGRect] {
        rects(widths: Array(repeating: diameter, count: max(count, 0)), shapeLeft: shapeLeft, notchRect: notchRect)
    }

    /// `gaps` = 거품마다 노치 쪽 이웃과의 간격(음수 = 겹침). 비우면 모두 `gap`.
    public static func rects(widths: [CGFloat], gaps: [CGFloat] = [], shapeLeft: CGFloat, notchRect: CGRect) -> [CGRect] {
        var edge = notchRect.midX - shapeLeft
        return widths.indices.map { i in
            edge -= (gaps.isEmpty ? gap : gaps[i]) + widths[i]
            return CGRect(x: edge, y: notchRect.midY - diameter / 2, width: widths[i], height: diameter)
        }
    }

    /// 거품마다 노치 쪽 이웃과의 간격. 동그란 Claude·Gemini·GPT 거품이 나란하면 겹친다(이름 캡슐은 글자가 가려져 겹치지 않는다).
    public static func gaps(kinds: [ActivityKind], widths: [CGFloat]) -> [CGFloat] {
        func isAgentCircle(_ i: Int) -> Bool { [.claude, .gemini, .gpt].contains(kinds[i]) && widths[i] == diameter }
        return kinds.indices.map { i in i > 0 && isAgentCircle(i) && isAgentCircle(i - 1) ? -agentOverlap : gap }
    }

    /// 앞 앱의 메뉴를 덮지 않고 세울 수 있는 거품 번호. 바깥쪽(순위가 낮은) 것부터 빼되 `keeps` 인 것은 자리가 모자라도 둔다.
    /// `room` = 노치 가운데에서 메뉴 끝까지의 거리. 모르면 nil 이고 모두 세운다.
    public static func fitting(widths: [CGFloat], gaps: [CGFloat] = [], keeps: [Bool], shapeLeft: CGFloat, room: CGFloat?) -> [Int] {
        var kept = Array(widths.indices)
        guard let room else { return kept }
        while shapeLeft + kept.reduce(0, { $0 + (gaps.isEmpty ? gap : gaps[$1]) + widths[$1] }) + gap > room, let last = kept.lastIndex(where: { !keeps[$0] }) {
            kept.remove(at: last)
        }
        return kept
    }

    /// 포인터 아래 거품 번호(`rects` 순서). 거품 밖이면 nil. 클릭 통과·클릭·도움말이 함께 쓴다.
    /// 넓히지 않는다: 높이 32 노치에서 위아래 여백이 3 pt 라 넓히면 메뉴바 아래 띠의 클릭을 먹는다(도움말은 앱이 직접 그려 넓힐 까닭이 없다).
    /// `inFront`: 겹친 자리에서 앞에 그려지는 거품(답을 기다리는 쪽). 없으면 노치에 가까운 쪽이 앞이다.
    public static func index(at p: CGPoint, in rects: [CGRect], inFront: [Bool] = []) -> Int? {
        let hits = rects.indices.filter { rects[$0].contains(p) }
        return hits.first { inFront.indices.contains($0) && inFront[$0] } ?? hits.first
    }
}

// MARK: - 값 (사용자 데모 B, 2026-11-06)

extension SatelliteLayout {
    /// 거품 지름과 간격(몸통 ↔ 거품, 거품 ↔ 거품). 높이 32 노치에서 위아래 3 pt 씩 남는다.
    public static let diameter: CGFloat = 26
    public static let gap: CGFloat = 5
    /// 함께 뜬 Claude·Gemini·GPT 원이 겹치는 폭. 아이콘(13)은 가리지 않는다(2026-12-28 사용자 선택).
    public static let agentOverlap: CGFloat = 6
    /// 이름 캡슐에 포인터를 올리면 왼쪽으로 늘어나 ✕ 가 앉는 폭과, ✕ 로 치는 폭(왼쪽 끝부터).
    public static let closeWidth: CGFloat = 18
    public static let closeHitWidth: CGFloat = 26
    /// 거품 안 아이콘 크기.
    public static let iconSize: CGFloat = 13
}
