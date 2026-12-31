import CoreGraphics

public enum NotchGeometry {
    public static let fallbackSize = CGSize(width: 185, height: 32)

    /// macOS 좌표계(원점 좌하단). 노치 = 두 보조 영역 사이 간격, 화면 상단에 붙인다.
    public static func notchRect(screenFrame: CGRect, safeAreaTop: CGFloat,
                                 leftAux: CGRect?, rightAux: CGRect?) -> (rect: CGRect, hasNotch: Bool) {
        if safeAreaTop > 0, let l = leftAux, let r = rightAux, r.minX > l.maxX {
            let rect = CGRect(x: l.maxX, y: screenFrame.maxY - safeAreaTop,
                              width: r.minX - l.maxX, height: safeAreaTop)
            return (rect, true)
        }
        let s = fallbackSize
        let rect = CGRect(x: screenFrame.midX - s.width / 2, y: screenFrame.maxY - s.height,
                          width: s.width, height: s.height)
        return (rect, false)
    }

    /// 다중 모니터에서 다른 화면의 메뉴바를 섞어 읽지 않도록 노치 화면의 AX 세로 범위(원점 주 화면 좌상단)를 계산한다.
    public static func menuBarAXVerticalSpan(screenFrame: CGRect, primaryMaxY: CGFloat,
                                             notchHeight: CGFloat) -> ClosedRange<CGFloat> {
        let top = primaryMaxY - screenFrame.maxY
        return (top - 4) ... (top + max(notchHeight, 44))
    }
}
