// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/extensions/PanGesture.swift (GPL-3.0) — 끌기 문턱 4 pt
import CoreGraphics

/// 펼친 페이지를 가로로 이어 붙인 띠. 페이지마다 너비가 달라, 띠 위의 "보이는 가운데" 하나로 이동과 몸통 크기를 함께 정한다.
/// 이웃 페이지 사이에서는 몸통 크기를 직선 보간한다. 끌기 판정 값은 파일 끝.
public struct PageStrip: Equatable, Sendable {
    public var sizes: [CGSize]

    public init(sizes: [CGSize]) { self.sizes = sizes }

    public var totalWidth: CGFloat { sizes.reduce(0) { $0 + $1.width } }

    /// 띠 왼쪽 끝에서 `page` 가운데까지. 범위 밖 번호는 양 끝 페이지로 자른다.
    public func center(of page: Int) -> CGFloat {
        guard !sizes.isEmpty else { return 0 }
        let p = clamp(page)
        return sizes[..<p].reduce(0) { $0 + $1.width } + sizes[p].width / 2
    }

    /// 끄는 중 보이는 가운데. `translation` 은 포인터 가로 이동(음수 = 왼쪽 = 다음 페이지 쪽).
    /// 첫·끝 사이도 이웃 한 페이지까지 손가락을 따라간다. 한 페이지만 있으면 가장자리 저항만 보인다.
    public func center(page: Int, translation: CGFloat) -> CGFloat {
        guard !sizes.isEmpty else { return 0 }
        let p = clamp(page), start = center(of: p)
        guard translation.isFinite, translation != 0 else { return start }
        let step = translation < 0 ? 1 : -1
        if sizes.count == 1 {
            return start + CGFloat(step) * Self.rubberBand(abs(translation), dimension: sizes[p].width)
        }
        let next = adjacentPage(to: p, step: step, count: sizes.count)
        let distance = (sizes[p].width + sizes[next].width) / 2
        return start + CGFloat(step) * min(abs(translation), distance)
    }

    /// 띠를 한 바퀴 돌아도 마지막과 첫 페이지 사이에서 같은 비율로 몸통 크기를 보간한다.
    public func size(atCenter c: CGFloat) -> CGSize {
        guard let first = sizes.first, var previous = sizes.last else { return .zero }
        let width = totalWidth
        guard sizes.count > 1, c.isFinite, width > 0 else { return first }
        let remainder = c.truncatingRemainder(dividingBy: width)
        let position = remainder < 0 ? remainder + width : remainder
        var left = -previous.width / 2
        for next in sizes + [first] {
            let right = left + (previous.width + next.width) / 2
            if position <= right {
                let t = right > left ? (position - left) / (right - left) : 1
                return CGSize(width: previous.width + (next.width - previous.width) * t,
                              height: previous.height + (next.height - previous.height) * t)
            }
            left = right
            previous = next
        }
        return first
    }

    /// 끌기를 놓았을 때 갈 페이지. 끈 방향으로 거리(지금 페이지 너비 × `swipeDistanceFraction`)나
    /// 같은 방향 속도(`swipeVelocity`)를 넘으면 한 페이지, 아니면 제자리. 한 번에 한 페이지만.
    public func targetPage(from page: Int, translation: CGFloat, velocity: CGFloat) -> Int {
        guard !sizes.isEmpty else { return 0 }
        let p = clamp(page)
        guard translation.isFinite, translation != 0 else { return p }
        let v = velocity.isFinite ? velocity : 0
        let far = abs(translation) >= sizes[p].width * Self.swipeDistanceFraction
        let fast = abs(v) >= Self.swipeVelocity && (v < 0) == (translation < 0)
        guard far || fast else { return p }
        return adjacentPage(to: p, step: translation < 0 ? 1 : -1, count: sizes.count)
    }

    /// 범위 밖으로 `overshoot` 만큼 끌었을 때 실제로 움직이는 거리. 처음엔 약 0.55 배, 멀수록 `dimension` 에 다가간다.
    public static func rubberBand(_ overshoot: CGFloat, dimension: CGFloat) -> CGFloat {
        guard overshoot.isFinite, overshoot > 0, dimension.isFinite, dimension > 0 else { return 0 }
        return (1 - 1 / (overshoot * rubberBandCoefficient / dimension + 1)) * dimension
    }

    private func clamp(_ page: Int) -> Int { min(max(page, 0), sizes.count - 1) }
}

// MARK: - 값

extension PageStrip {
    /// 이보다 짧게 움직이면 끌기가 아니라 클릭(boringNotch extensions/PanGesture.swift:22 의 문턱 4).
    public static let dragMinimumDistance: CGFloat = 4
    /// 놓을 때 넘기는 거리: 지금 페이지 너비의 20%(512 pt 페이지면 약 102 pt).
    public static let swipeDistanceFraction: CGFloat = 0.2
    /// 놓을 때 넘기는 속도(pt/s). 끈 방향과 같아야 한다.
    public static let swipeVelocity: CGFloat = 300
    /// 러버밴드 계수(UIScrollView 와 같은 0.55).
    public static let rubberBandCoefficient: CGFloat = 0.55
}
