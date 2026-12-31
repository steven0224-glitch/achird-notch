import AchirdCore
import SwiftUI

/// 카드 그래프의 바탕 눈금과 선 자리. 값은 옆의 숫자가 말하므로 읽어 주지 않는다.
enum TrendLine {
    static let width: CGFloat = 1.5
    static let stroke = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)

    /// 점은 가로·세로 0…1(세로는 위가 1). 선 굵기의 절반만큼 위아래를 비워 0%·100% 에서도 선이 잘리지 않는다.
    static func place(_ points: [(x: Double, y: Double)], in size: CGSize) -> [CGPoint] {
        points.map { CGPoint(x: size.width * $0.x, y: width / 2 + (size.height - width) * (1 - $0.y)) }
    }

    /// `x`(0…1) 자리의 값. 점 사이는 곧은 선으로 잇는다.
    static func value(at x: Double, in points: [(x: Double, y: Double)]) -> Double? { trendValue(at: x, in: points) }

    /// 0 · 50 · 100% 눈금.
    static func grid(_ size: CGSize) -> some View {
        ForEach([0, 0.5, 1], id: \.self) { y in
            Rectangle().fill(.white.opacity(0.1)).frame(height: 0.5).offset(y: (size.height - 0.5) * y)
        }
    }
}

extension View {
    /// 포인터가 그래프의 가로 어디(0…1)에 있는지. 벗어나면 nil.
    func scrubs(_ at: Binding<Double?>) -> some View {
        GeometryReader { proxy in
            contentShape(Rectangle()).onContinuousHover { phase in
                switch phase {
                case let .active(point): at.wrappedValue = min(max(point.x / max(proxy.size.width, 1), 0), 1)
                case .ended: at.wrappedValue = nil
                }
            }
        }
    }
}

/// 훑는 자리의 세로선과 선 위의 점. uiarc `line-chart`(MIT, Elia Kuratli)의 십자선을 옮긴 것이다.
struct GraphCrosshair: View {
    let x: Double
    let marks: [(y: Double, tint: Color)]

    var body: some View {
        GeometryReader { proxy in
            let at = proxy.size.width * x
            Rectangle().fill(.white.opacity(0.35)).frame(width: 1, height: proxy.size.height).position(x: at, y: proxy.size.height / 2)
            ForEach(marks.indices, id: \.self) { i in
                let place = TrendLine.place([(x, marks[i].y)], in: proxy.size)[0]
                Circle().fill(marks[i].tint).frame(width: 6, height: 6)
                    .overlay(Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1).padding(-1))
                    .position(place)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 훑는 동안 축 이름표 자리에서 포인터를 따라가는 글. 양끝에서는 그래프 안에 머문다.
struct ScrubLabel: View {
    let x: Double
    let text: String
    @State private var width: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            Text(text).font(.system(size: 9.5, weight: .semibold)).monospacedDigit().foregroundStyle(.white).fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .offset(x: min(max(proxy.size.width * x - width / 2, 0), max(proxy.size.width - width, 0)))
        }
    }
}
