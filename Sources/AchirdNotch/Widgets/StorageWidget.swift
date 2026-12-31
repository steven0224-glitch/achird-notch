import AchirdCore
import SwiftUI

// Adapted from ebullioscopic/Atoll @b685d25 DynamicIsland/managers/StatsManager.swift (GPL-3.0):
//   디스크 위젯이 쓰는 용량 키 조합(volumeTotalCapacity · volumeAvailableCapacityForImportantUsage)과 여유/전체로 사용률을 구하는 방식만 참고.
//   코드는 새로 썼다(볼륨 목록·이동식 볼륨 구분은 가져오지 않았다. 홈 폴더가 있는 볼륨 하나만 본다).

/// 저장공간 위젯(폭 180): 여유 용량과 종류별 색 막대, 많이 쓰는 셋. 막대에 올리면 그 칸의 크기를 큰 글자로 보인다. 누르면 정리 창을 연다.
@MainActor
final class StorageWidget: NotchWidget {
    let id = WidgetID.storage
    let preferredWidth: CGFloat = 180
    /// 용량을 읽었는지에 맞춘 높이(`WidgetHeights.storage`).
    var preferredHeight: CGFloat { WidgetHeights.storage(hasCapacity: controller.model.capacity != nil, hasKinds: controller.model.breakdown != nil || controller.model.isMeasuring) }

    private let controller: StorageDetailWindowController

    init(controller: StorageDetailWindowController) {
        self.controller = controller
    }

    var cardAction: NotchCardAction? {
        NotchCardAction(title: String(localized: "저장공간 정리 열기"), wholeCard: true) { [controller] in controller.show() }
    }

    func makeExpandedView() -> AnyView {
        AnyView(StorageWidgetView(model: controller.model))
    }

    func start() {
        controller.model.refreshCapacity()
        controller.model.refreshBreakdown()
    }
    func stop() {}
}

struct StorageWidgetView: View {
    let model: StorageCleanupModel
    @State private var hovering = false
    @State var focus: StorageKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let capacity = model.capacity {
                let breakdown = model.breakdown
                let parts = model.parts
                let shown = parts.first { $0.kind == focus }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    StorageAmount(bytes: shown?.bytes ?? capacity.availableImportant, size: 20)
                        .foregroundStyle(shown == nil ? levelColor(capacity.level) : .white)
                    Text(shown.flatMap { breakdown?.title($0.kind) } ?? String(localized: "여유")).font(.system(size: 11)).foregroundStyle(.notchSecondary)
                    Spacer(minLength: 4)
                    // 올린 동안은 긴 이름이 들어가도 큰 숫자가 줄지 않게 짧은 비율로 바꾼다.
                    Text(shown.map { "\(Int((Double($0.bytes) / Double(capacity.total) * 100).rounded()))%" } ?? "전체 \(CompactText.disk(capacity.total))")
                        .font(.system(size: 9.5)).monospacedDigit().foregroundStyle(.notchTertiary)
                }
                .lineLimit(1).minimumScaleFactor(0.7).frame(height: 24)
                .contentTransition(.opacity).animation(Ease.out(0.12), value: focus)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("여유 \(CompactText.disk(capacity.availableImportant)), 전체 \(CompactText.disk(capacity.total))")
                Spacer(minLength: 6)
                ZStack {
                    if let breakdown {
                        StorageKindBar(parts: parts, breakdown: breakdown, total: capacity.total, focus: $focus).transition(.opacity)
                    } else {
                        StorageUsageBar(capacity: capacity).transition(.opacity)
                    }
                }
                .frame(height: 14)
                ZStack(alignment: .topLeading) {
                    if let breakdown {
                        StorageTopKinds(parts: parts, breakdown: breakdown, focus: $focus).transition(.opacity)
                    } else if model.isMeasuring {
                        Text("종류별로 나누는 중…").font(.system(size: 9.5)).foregroundStyle(.notchTertiary).transition(.opacity)
                    }
                }
                .frame(height: 29, alignment: .top) // 나누는 중에도 같은 자리를 잡아 막대가 움직이지 않게.
                .padding(.top, 9)
                .animation(Ease.out(0.4), value: breakdown == nil)
                Spacer(minLength: 6)
            } else {
                Text("—").font(.system(size: 16, weight: .semibold)).accessibilityHidden(true)
                Text("용량을 읽지 못했습니다").font(.system(size: 9)).foregroundStyle(.notchTertiary)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                if model.capacity != nil, let change = model.change {
                    Text(StorageFormat.change(change)).font(.system(size: 10)).monospacedDigit()
                        .foregroundStyle(.notchSecondary).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                Text("정리").font(.system(size: 10.5, weight: .medium)).fixedSize()
                    .padding(.horizontal, 10).frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(hovering ? 0.22 : 0.14)))
                    .accessibilityLabel("정리하기")
            }
        }
        .foregroundStyle(.white)
        .padding(NotchLayout.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onHover { hovering = $0 }
        .onChange(of: focus) { model.hoveredKind = focus }
        .onDisappear { model.hoveredKind = nil }
    }

    private func levelColor(_ level: VolumeCapacity.Level) -> Color {
        switch level {
        case .critical: .red
        case .low: .orange
        case .plenty: .white
        }
    }
}
