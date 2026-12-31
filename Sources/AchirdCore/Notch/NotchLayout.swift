// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/ContentView.swift (GPL-3.0) — 날개 폭 = 내용 + 몇 pt 여백(`computedChinWidth`)
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Notch/NotchActivityRegions.swift (AGPL-3.0) — 왼쪽·오른쪽 칸을 따로 재서 몸통 크기를 정함(`requiredSize`)
import CoreGraphics

/// 접힌 날개 몸통 너비(하드웨어 노치 가장자리에서 바깥 끝까지). 0 이면 그쪽 날개가 없다.
public struct NotchWingWidths: Equatable, Sendable {
    public var left: CGFloat
    public var right: CGFloat

    public init(left: CGFloat, right: CGFloat) {
        self.left = left
        self.right = right
    }

    /// 좌우 내용 너비(잰 값)로 날개를 만든다. 두 쪽은 서로 독립이다.
    public init(leftContent: CGFloat, rightContent: CGFloat) {
        self.init(left: NotchLayout.wingWidth(content: leftContent), right: NotchLayout.wingWidth(content: rightContent))
    }

    public static let zero = NotchWingWidths(left: 0, right: 0)
}

/// 노치 몸통 크기를 내용에 맞춘다. 날개는 좌우 따로, 펼침은 페이지마다(값과 근거는 파일 끝).
public enum NotchLayout {
    /// 날개 한쪽 = 내용 + 노치 쪽 여백 + 바깥 여백. 내용이 없으면(0 이하·비유한) 날개도 없다. 긴 글자는 상한에서 자른다.
    public static func wingWidth(content: CGFloat) -> CGFloat {
        guard content.isFinite, content > 0 else { return 0 }
        return min(content, wingMaxContentWidth) + wingInnerPadding + wingOuterPadding
    }

    /// 접힌 몸통 높이: 노치 높이. 곡 변경 띠(`musicPeek`)면 노치 아래로 띠 높이를 더한다(폭은 날개 그대로).
    public static func collapsedHeight(notch: CGSize, activity: ActivityKind) -> CGFloat {
        safe(notch.height) + (activity == .musicPeek ? peekStripHeight : 0)
    }

    /// 펼침 최대 너비: 페이지 나누기 상한(640)과 화면 폭의 90% 중 작은 쪽.
    public static func maxExpandedWidth(screenWidth: CGFloat) -> CGFloat {
        min(expandedMaxWidth, safe(screenWidth) * maxScreenFraction)
    }

    /// 펼침 최소 너비: 하드웨어 노치 + 양옆 귀. 귀가 노치 위에 겹치지 않는다.
    public static func minExpandedWidth(notch: CGSize) -> CGFloat {
        safe(notch.width) + 2 * NotchShapeGeometry.largeEarRadius
    }

    /// 펼친 페이지 한 장의 몸통. 너비 = 위젯 너비 합 + 위젯 간격 + 좌우 여백(최소·최대로 자름),
    /// 높이 = 노치 + 간격 + 가장 높은 위젯 + 아래 여백(페이지 점이 있으면 점 줄 포함). 이상한 크기는 0 으로 본다.
    public static func pageSize(widgets: [CGSize], notch: CGSize, showsDots: Bool, maxWidth: CGFloat) -> CGSize {
        let sizes = widgets.map { CGSize(width: safe($0.width), height: safe($0.height)) }
        let content = sizes.reduce(0) { $0 + $1.width } + widgetSpacing * CGFloat(max(sizes.count - 1, 0))
        let tallest = sizes.map(\.height).max() ?? 0
        // 한 위젯만 있어도 상단에서 대기 목록과 핀을 함께 누를 자리를 둔다.
        let header = safe(notch.width) + 2 * headerMinimumSide
        return CGSize(width: clampWidth(max(content + 2 * pagePadding, header), notch: notch, maxWidth: maxWidth),
                      height: cardTop(notch) + tallest + bottom(showsDots: showsDots))
    }

    /// 드롭 존 몸통: 점선 안 글자(`content`) + 점선 안쪽 여백 + 페이지 여백.
    public static func dropZoneSize(content: CGSize, notch: CGSize, maxWidth: CGFloat) -> CGSize {
        let w = safe(content.width) + 2 * (dropLabelInset.width + pagePadding)
        return CGSize(width: clampWidth(w, notch: notch, maxWidth: maxWidth),
                      height: cardTop(notch) + safe(content.height) + 2 * dropLabelInset.height + pagePadding)
    }

    /// 몸통 위 끝에서 카드 위 끝까지: 노치 높이 + 작은 간격.
    public static func cardTop(_ notch: CGSize) -> CGFloat { safe(notch.height) + contentTopGap }

    /// 카드 아래 끝에서 몸통 아래 끝까지.
    public static func bottom(showsDots: Bool) -> CGFloat {
        showsDots ? dotsGap + dotsHeight + dotsBottomPadding : pagePadding
    }

    private static func clampWidth(_ w: CGFloat, notch: CGSize, maxWidth: CGFloat) -> CGFloat {
        let lo = minExpandedWidth(notch: notch)
        return min(max(safe(w), lo), max(safe(maxWidth), lo))
    }

    private static func safe(_ v: CGFloat) -> CGFloat { v.isFinite ? max(0, v) : 0 }
}

// MARK: - 값

extension NotchLayout {
    /// 날개 여백: 노치 쪽 6, 바깥 10. boringNotch 접힌 음악 날개(내용 20 + 약 10, ContentView.swift:72)와
    /// Sapphire 라이브 액티비티 바깥 여백 13(NotchConfiguration.swift:352) 사이 값.
    public static let wingInnerPadding: CGFloat = 6
    public static let wingOuterPadding: CGFloat = 10
    /// 날개 글자 상한. 넘으면 말줄임. 지금 가장 긴 문구("boringNotch 겹침", 11 pt semibold)는 91 pt.
    public static let wingMaxContentWidth: CGFloat = 140
    /// 펼침 최대 너비(boringNotch openNotchSize 640, sizing/matters.swift:16)와 화면 폭 상한.
    public static let expandedMaxWidth: CGFloat = 640
    public static let maxScreenFraction: CGFloat = 0.9
    /// 카드 좌우·아래 여백. 카드 모서리 16 + 8 = 펼침 아래 반경 24 라 모서리가 같은 중심을 공유한다.
    public static let pagePadding: CGFloat = 8
    /// 카드 테두리에서 내용까지(네 변 같음). 바깥 간격(8)보다 조금 넓어 카드끼리 한 덩어리로 묶인다.
    public static let cardPadding: CGFloat = 10
    public static let headerMinimumSide: CGFloat = 64
    public static let widgetSpacing: CGFloat = 8
    /// 노치 아래 끝과 카드 위 끝 사이.
    public static let contentTopGap: CGFloat = 6
    /// 페이지 이동 버튼 줄과 카드 아래 간격.
    public static let dotsHeight: CGFloat = 22
    /// 탭 하나의 폭. 페이지가 많으면 카드 폭에 맞춰 줄인다.
    public static func tabWidth(page width: CGFloat, count: Int) -> CGFloat {
        min(26, max(0, width - 2 * pagePadding) / CGFloat(max(1, count)))
    }
    public static let dotsGap: CGFloat = 2
    public static let dotsBottomPadding: CGFloat = 4
    /// 곡 변경 띠: 높이(11 pt 한 줄 + 위아래 여백), 글자 좌우 여백(아래 모서리 반경 10 안쪽).
    public static let peekStripHeight: CGFloat = 22
    public static let peekStripInset: CGFloat = 12
    /// 드롭 존 점선 안쪽 여백(가로, 세로).
    public static let dropLabelInset = CGSize(width: 16, height: 12)
}
