import SwiftUI

/// 카드 그래프의 바탕 눈금과 선 자리. 값은 옆의 숫자가 말하므로 읽어 주지 않는다.
enum TrendLine {
    static let width: CGFloat = 1.5
    static let stroke = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)

    /// 점은 가로·세로 0…1(세로는 위가 1). 선 굵기의 절반만큼 위아래를 비워 0%·100% 에서도 선이 잘리지 않는다.
    static func place(_ points: [(x: Double, y: Double)], in size: CGSize) -> [CGPoint] {
        points.map { CGPoint(x: size.width * $0.x, y: width / 2 + (size.height - width) * (1 - $0.y)) }
    }

    /// 0 · 50 · 100% 눈금.
    static func grid(_ size: CGSize) -> some View {
        ForEach([0, 0.5, 1], id: \.self) { y in
            Rectangle().fill(.white.opacity(0.1)).frame(height: 0.5).offset(y: (size.height - 0.5) * y)
        }
    }
}
