// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Live activities/MarqueeTextView.swift (GPL-3.0)
//   — 본문 두 벌을 간격 20 pt 로 이어 붙여 30 pt/s 로 흘리고, 시작 전에 기다리며, 넘칠 때만 흘리는 규칙.
//   반복 애니메이션 대신 경과 시간 → 위치 순수 함수로 다시 썼다(TimelineView 가 넘칠 때만 돈다).

import CoreGraphics
import Foundation

/// 한 줄 글자 흘리기(마키) 계산. 뷰는 `Sources/AchirdNotch/Notch/MarqueeText.swift`.
public enum Marquee {
    /// 두 벌 사이 간격.
    public static let gap: CGFloat = 20
    /// 흐르는 속도(pt/s).
    public static let speed: CGFloat = 30
    /// 펼친 카드에서 흐르기 전 기다리는 시간. 한 바퀴 돌 때마다 다시 기다린다.
    public static let cardDelay: TimeInterval = 3

    /// 글자 한 벌 폭이 칸보다 넓은지. 0.5 pt 이하 차이는 반올림으로 보고 넘침이 아니다. 칸을 아직 못 쟀으면(0) 아니다.
    public static func overflows(textWidth: CGFloat, available: CGFloat) -> Bool {
        available > 0 && textWidth > available + 0.5
    }

    /// 흐르기 시작한 지 `elapsed` 초 뒤 왼쪽으로 민 거리. `delay` 동안 0, 그다음 한 바퀴(폭 + 간격)를 선형으로 민 뒤
    /// 0 으로 돌아가 다시 기다린다. 한 바퀴 끝에서는 둘째 벌이 첫 벌 자리에 있어 되감기가 보이지 않는다.
    public static func offset(elapsed: TimeInterval, textWidth: CGFloat, delay: TimeInterval) -> CGFloat {
        guard elapsed > 0, textWidth > 0 else { return 0 }
        let loop = textWidth + gap
        let cycle = max(0, delay) + TimeInterval(loop / speed)
        let t = elapsed.truncatingRemainder(dividingBy: cycle) - max(0, delay)
        return t > 0 ? min(CGFloat(t) * speed, loop) : 0
    }
}
