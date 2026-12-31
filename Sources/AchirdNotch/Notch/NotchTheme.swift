import AchirdCore
import SwiftUI

/// 노치 내부 위젯과 셸이 공유하는 시각 토큰(다크 노치 배경 전용).
/// 카드 모서리 반경 16 + 페이지 여백 8 = 펼친 노치 아래 반경 24 와 같은 중심을 공유한다.
enum NotchTheme {
    static let cardCornerRadius: CGFloat = 16
    static let innerCornerRadius: CGFloat = 8
    static let chipCornerRadius: CGFloat = 6

    static let cardBackground = Color.white.opacity(0.09)
    static let cardBorder = Color.white.opacity(0.08)
    static let notchEdgeStroke = Color.white.opacity(0.11)

    /// 유리 바탕: 뒤 화면이 비치므로 카드는 밝게 띄우지 않고 어둡게 눌러 글자 대비를 지킨다.
    static let glassCardBackground = Color.black.opacity(0.48)
    static let glassCardBorder = Color.white.opacity(0.07)
    static let glassEdge = Color.white.opacity(0.5)
    static let hoverFill = Color.white.opacity(0.10)

    /// 막대의 채워지지 않은 자리.
    static let barTrack = Color.white.opacity(0.14)
}

extension View {
    /// 펼친 노치 안의 위젯 카드 표면: 어두운 배경에서도 위젯 경계를 또렷이 가르고 노치 곡률과 동심원을 맞춘다.
    func notchCardSurface() -> some View { modifier(NotchCardSurface()) }
}

private struct NotchCardSurface: ViewModifier {
    @Environment(\.notchGlass) private var glass
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
        let strokeColor: Color = contrast == .increased ? .white.opacity(0.28) : (glass ? NotchTheme.glassCardBorder : NotchTheme.cardBorder)
        content
            .background(shape.fill(glass ? NotchTheme.glassCardBackground : NotchTheme.cardBackground))
            .overlay(shape.strokeBorder(strokeColor, lineWidth: contrast == .increased ? 1 : 0.5)
                .allowsHitTesting(false))
            .clipShape(shape)
    }
}

/// 흐린 흰 글자. 유리 바탕이나 대비 증가에서는 더 밝게 쓴다.
struct NotchDim: ShapeStyle {
    let opacity: Double

    func resolve(in environment: EnvironmentValues) -> Color {
        let boost = environment.colorSchemeContrast == .increased ? 0.25 : (environment.notchGlass ? 0.1 : 0) // 흰 창 위에서도 5:1 이 넘는다. 더 올리면 제목과 구분되지 않는다.
        return .white.opacity(min(1, opacity + boost))
    }
}

extension ShapeStyle where Self == NotchDim {
    static func notchDim(_ opacity: Double) -> NotchDim { NotchDim(opacity: opacity) }
    /// 본문을 돕는 글(둘째 줄·단위).
    static var notchSecondary: NotchDim { NotchDim(opacity: 0.65) }
    /// 이름표·안내.
    static var notchTertiary: NotchDim { NotchDim(opacity: 0.55) }
}

/// 세션 상태 칩: 점 + 글자. 사용자가 손을 써야 하는 상태만 글자까지 색을 쓴다.
struct StatusChip: View {
    let label: String
    let base: Color
    let needsYou: Bool
    var shimmers = false
    @Environment(\.notchGlass) private var glass

    var body: some View {
        let color = glass ? base.mix(with: .white, by: 0.4) : base // 뒤 화면이 비쳐도 읽히게.
        HStack(spacing: 4) {
            // 점은 글자가 아니라 색으로 상태를 가른다. 흰색을 많이 섞으면 "작업 중"과 "끝남"이 같은 색으로 보인다.
            Circle().fill(glass ? base.mix(with: .white, by: 0.12) : base).frame(width: 5, height: 5)
            Text(label).font(.system(size: 9.5, weight: needsYou ? .semibold : .medium)).lineLimit(1).shimmers(shimmers)
        }
        .foregroundStyle(needsYou ? AnyShapeStyle(color) : AnyShapeStyle(.notchSecondary))
        .padding(.vertical, 1.5)
        .fixedSize()
        .swapsStatus(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

extension EnvironmentValues {
    /// 펼친 노치 바탕이 유리다(`NotchRootView` 가 정한다).
    @Entry var notchGlass = false
    /// 펼친 노치에서 지금 보는 페이지다. 다른 페이지도 뷰는 살아 있어, 계속 도는 움직임은 이 값으로 멈춘다.
    @Entry var notchPageShown = true
    /// 이어지는 그림이 지금 어디 있는지(`ArtFlight`). 잇지 않으면 nil.
    @Entry var artFlight: ArtFlight.Phase?
}

/// 작업을 시킨 뒤 지난 시간("12분"). 분이 찰 때만 다시 그리고, 1분이 안 되면 비운다.
struct WorkTimeText: View {
    let since: Date
    /// 앞 글과의 간격. 글이 빌 때는 간격도 남기지 않는다.
    var leading: CGFloat = 0

    var body: some View {
        TimelineView(.periodic(from: since, by: 60)) { _ in
            if let text = WorkTime.text(Date.now.timeIntervalSince(since)) {
                Text(text).font(.system(size: 9.5)).monospacedDigit().foregroundStyle(.notchSecondary).fixedSize()
                    .padding(.leading, leading)
                    .accessibilityLabel("\(text)째 작업 중")
            }
        }
    }
}

/// 세션 줄 사이의 얇은 선. 상태 카드의 구분선과 같은 밝기.
struct RowDivider: View {
    var body: some View { Rectangle().fill(.white.opacity(0.09)).frame(height: 0.5).allowsHitTesting(false).accessibilityHidden(true) }
}

/// 날개에 놓는 작은 퍼센트 고리. 가운데에 기호를 넣을 수 있다.
struct GaugeRing: View {
    let percent: Double
    let color: Color
    var size: CGFloat = 13
    var symbol: String?

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 2)
            Circle().trim(from: 0, to: min(max(percent, 0), 100) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
            if let symbol { Image(systemName: symbol).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(color) }
        }
        .padding(1)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
