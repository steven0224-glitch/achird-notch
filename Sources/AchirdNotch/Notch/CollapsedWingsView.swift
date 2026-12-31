// Adapted from cshariq/Sapphire @45341a6 Sapphire/Notch/NotchActivityRegions.swift (AGPL-3.0) — 날개 왼쪽·오른쪽 칸을 따로 재는 구조
// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/ContentView.swift (GPL-3.0) — 날개 교체 비대칭 전환(`NotchMotion.wingSwap`)
import AchirdCore
import SwiftUI

/// 접힘 상태: 하드웨어 노치 양옆에 라이브 액티비티 날개 하나. 왼쪽·오른쪽 내용을 따로 재서 모델에 알리고,
/// 루트가 각 날개를 제 내용 + 여백만큼만 낸다(`NotchLayout.wingWidth`). 내용은 노치 쪽 가장자리에 붙는다.
/// 날개에 띠가 있으면(곡 변경 띠) 노치 아래 몸통 폭 안에 한 줄을 더 그린다.
struct CollapsedWingsView: View {
    let model: NotchViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            wings
            if let strip = model.wings?.strip { stripRow(strip).transition(.opacity) }
        }
    }

    private var wings: some View {
        HStack(spacing: 0) {
            side(model.wings?.leading, alignment: .trailing) { model.leftWingContent = $0 }
                .padding(.trailing, NotchLayout.wingInnerPadding)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Color.clear.frame(width: model.notchSize.width)
            side(model.wings?.trailing, alignment: .leading) { model.rightWingContent = $0 }
                .padding(.leading, NotchLayout.wingInnerPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: model.notchSize.height)
    }

    /// 띠는 지금 접힌 몸통(노치 + 양쪽 날개) 폭에 맞춘다. 날개가 좌우 다르면 몸통 가운데로 민다.
    private func stripRow(_ strip: (Bool) -> AnyView) -> some View {
        let m = model.metrics(for: .collapsed(.musicPeek))
        return strip(model.state == .collapsed(.musicPeek))
            .frame(width: max(0, m.width - 2 * NotchLayout.peekStripInset), height: NotchLayout.peekStripHeight)
            .offset(x: (m.right - m.left) / 2)
    }

    /// 이어서 온 알림(끝남 · A → 끝남 · B)과 진행 → 결과도 내용이 다르므로 교체 전환한다.
    private var contentID: String? {
        model.wingsActivity.map { $0.kind == .taskProgress ? "\($0.id)-\($0.expiresAt == nil)" : $0.kind.wingsIdentity.rawValue }
    }

    /// 상한 폭을 제안해 긴 글자는 말줄임되게 하고, 실제 그려진 너비를 잰다. 내용이 없으면 0 을 알린다.
    /// 활동 종류가 바뀌면(`wingsIdentity`) 내용을 교체 전환한다. 폭은 들어오는 쪽만 잰다(재는 층이 전환 안쪽이라
    /// 나가는 쪽은 크기가 그대로여서 다시 알리지 않는다).
    private func side(_ content: AnyView?, alignment: Alignment,
                      report: @escaping (CGFloat) -> Void) -> some View {
        (content ?? AnyView(Color.clear.frame(width: 0, height: 0)))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { report($0) }
            .id(contentID)
            .transition(NotchMotion.wingSwap(reduceMotion: reduceMotion))
            .frame(maxWidth: NotchLayout.wingMaxContentWidth, alignment: alignment)
    }
}
