import CoreGraphics

/// 화면 영역 OCR 의 좌표 계산. AppKit 뷰는 원점이 왼쪽 아래, ScreenCaptureKit `sourceRect` 는 디스플레이 왼쪽 위다.
public enum ScreenRegion {
    /// 이보다 작은 선택(점)은 실수로 클릭한 것으로 보고 버린다.
    public static let minimumSide: CGFloat = 8

    /// 끌기 시작점과 현재점으로 만든 정규화한 사각형(어느 방향으로 끌어도 같다).
    public static func selection(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// 뷰 좌표(왼쪽 아래 원점, 점 단위) 선택 영역을 화면 크기로 자르고 왼쪽 위 원점 캡처 좌표로 바꾼다. 너무 작거나 화면 밖이면 nil.
    public static func captureRect(forSelection selection: CGRect, screenSize: CGSize) -> CGRect? {
        guard !selection.isNull, !selection.isInfinite else { return nil }
        let clipped = selection.intersection(CGRect(origin: .zero, size: screenSize))
        guard !clipped.isNull, clipped.width >= minimumSide, clipped.height >= minimumSide else { return nil }
        return CGRect(x: clipped.minX, y: screenSize.height - clipped.maxY, width: clipped.width, height: clipped.height)
    }

    /// 캡처 결과의 픽셀 크기(점 × 배율, 올림).
    public static func pixelSize(of rect: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        (Int((rect.width * scale).rounded(.up)), Int((rect.height * scale).rounded(.up)))
    }
}
