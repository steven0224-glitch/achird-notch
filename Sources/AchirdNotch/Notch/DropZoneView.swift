import AchirdCore
import SwiftUI

/// 드롭 존: 파일·링크·글을 노치 근처로 끌고 오면 보인다. 놓으면 선반(`ShelfWidget.accept`)에 들어간다.
/// 크기는 글자(`Label`)에 맞춘 `NotchLayout.dropZoneSize` 이고 노치 모양이 잘라 보인다(NotchRootView).
struct DropZoneView: View {
    let size: CGSize
    let notchHeight: CGFloat
    /// 드롭 존은 접힌 동안에도 뷰가 남을 수 있어, 보일 때 카드를 펼치고 닫히면 도로 겹친다.
    let shown: Bool
    @State private var fanned = false

    /// 점선 안 글자. 고정 문구라 컨트롤러가 시작할 때 한 번 재서(`labelSize`) 드롭 존 크기를 정한다.
    struct Label: View {
        var fanned = false

        var body: some View {
            VStack(spacing: 4) {
                CardStack(fanned: fanned).padding(.bottom, 2)
                Text("여기에 놓기").font(.system(size: 14, weight: .semibold))
                Text("선반에 추가됩니다").font(.system(size: 11)).foregroundStyle(.notchSecondary)
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)
        }

        static func size() -> CGSize { NSHostingView(rootView: Label()).fittingSize }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
        // 모서리 16 + 여백 8 = 펼침 아래 반경 24(같은 중심).
        shape
            .fill(Color.accentColor.opacity(0.09))
            .overlay {
                shape.strokeBorder(Color.accentColor.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
            .overlay {
                Label(fanned: fanned)
            }
            .padding(.top, notchHeight + NotchLayout.contentTopGap)
            .padding([.horizontal, .bottom], NotchLayout.pagePadding)
            .frame(width: size.width, height: size.height)
            .onChange(of: shown, initial: true) { fanned = shown }
    }
}
