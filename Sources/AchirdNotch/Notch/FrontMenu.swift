import ApplicationServices

/// 앞 앱의 메뉴 막대가 어디까지 오는지 손쉬운 사용으로 잰다. 메뉴 이름은 읽지 않고 자리만 본다.
enum FrontMenu {
    /// `span`(화면 가로 좌표)과 `verticalSpan`(AX 세로 좌표) 안에서 시작하는 메뉴 중 가장 오른쪽 끝. 노치를 건너 오른쪽이나 다른 모니터에 놓인 메뉴는 세지 않는다.
    static func rightEdge(pid: pid_t, in span: ClosedRange<CGFloat>,
                          verticalSpan: ClosedRange<CGFloat>) async -> CGFloat? {
        guard AXIsProcessTrusted() else { return nil }
        // 멈춘 앱은 답을 늦게 주므로 메인 스레드에서 묻지 않는다.
        return await Task.detached(priority: .utility) {
            let deadline = ContinuousClock.now + .milliseconds(500)
            func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
                guard ContinuousClock.now < deadline else { return nil }
                AXUIElementSetMessagingTimeout(element, 0.1)
                var value: CFTypeRef?
                return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
            }
            guard let bar = read(AXUIElementCreateApplication(pid), kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
                  let items = read(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
            // 메뉴는 왼쪽부터 놓여 오른쪽 끝부터 보면 첫 번째로 맞는 것이 답이다.
            for item in items.reversed() {
                var (origin, size) = (CGPoint.zero, CGSize.zero)
                guard let p = read(item, kAXPositionAttribute), let s = read(item, kAXSizeAttribute),
                      CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
                      AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { continue }
                if size.width > 0, span.contains(origin.x), verticalSpan.contains(origin.y) { return origin.x + size.width }
            }
            return nil
        }.value
    }
}
