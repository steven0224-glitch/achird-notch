import AchirdCore
import SwiftUI

/// 펼친 노치 뒤에 까는 리퀴드 글라스 한 장. 뒤 화면을 비추려면 자르는 층·검은 채움보다 뒤에 있어야 한다(같은 창의 채움도 비친다).
/// 시스템 유리는 모양을 제 속도로 보간해 스프링 중에 몸통과 어긋나므로, 프레임마다 보간한 모양을 직접 넘긴다.
/// 진행도 0(접힘·idle)이면 그리지 않는다.
struct NotchGlass: View, Animatable {
    var progress: CGFloat
    var shape: NotchMorphShape

    nonisolated var animatableData: AnimatablePair<CGFloat, NotchMorphShape.AnimatableData> {
        get { AnimatablePair(progress, shape.animatableData) }
        set {
            progress = newValue.first
            shape.animatableData = newValue.second
        }
    }

    static var isSupported: Bool {
        if #available(macOS 26, *) { true } else { false }
    }

    var body: some View {
        if #available(macOS 26, *), progress > 0.001 {
            Color.clear
                // `.clear` 는 뒤 글자를 흐리지 않고 굴절만 시켜, 밝은 창 위에서 카드 글자·탭 아이콘과 엉킨다.
                // 어둡기는 `NotchVeil` 이 정한다. 유리의 `.tint` 는 가끔 입혀지지 않아 창 전체가 밝게 뜬다(2026-12-25).
                .glassEffect(.regular, in: shape)
                .transaction { $0.animation = nil }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// 유리 위 검은 덮개. 하드웨어 노치 높이까지는 늘 완전한 검정이라 노치와 한 덩어리로 보이고, 그 아래에서 녹아 유리가 드러난다.
/// `clear` 0 이면 전체가 검정(접힌 모습), 1 이면 다 녹은 모습.
struct NotchVeil: View {
    let notchHeight: CGFloat
    let clear: CGFloat

    private static let fadeHeight: CGFloat = 78
    private static let rest: Double = 0.54

    var body: some View {
        VStack(spacing: 0) {
            Color.black.frame(height: notchHeight)
            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.82), location: 0.22),
                                   .init(color: .black.opacity(0.64), location: 0.58),
                                   .init(color: .black.opacity(Self.rest), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: Self.fadeHeight)
            Color.black.opacity(Self.rest)
        }
        .overlay { Color.black.opacity(1 - clear) }
    }
}
