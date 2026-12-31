import AchirdCore
import AppKit
import ScreenCaptureKit

// Adapted from cshariq/Sapphire @45341a6 Sapphire/App/PermissionsManager.swift, Sapphire/Utilities/Extensions.swift (AGPL-3.0):
//   화면 기록 권한을 `CGPreflightScreenCaptureAccess()` 로 조용히 확인하고 요청(`CGRequestScreenCaptureAccess()`)은 따로 부르는 나눔,
//   개인정보 보호 화면을 `x-apple.systempreferences:…?Privacy_ScreenCapture` 로 여는 방식(지금은 `SystemPermissions` 에 있다).
// 캡처 호출 형태(`SCContentFilter` + `SCStreamConfiguration` → `SCScreenshotManager.captureImage`)는 lo-cafe/nootch-oc @526ee98
//   NotchNook/components/BetterWindow.swift (PolyForm Noncommercial 1.0.0) 에서 읽기만 했고 코드는 새로 썼다.

/// ⌃⌥O: 전체 화면 반투명 오버레이에서 영역을 끌어 고르면 그 부분만 캡처해 글자를 읽는다.
/// 캡처 이미지는 메모리에서만 쓰고 디스크에 쓰지 않는다. 화면 기록 권한이 없으면 처음 한 번은 시스템 요청 창과 안내 창을,
/// 이미 요청한 뒤(시스템이 창을 더 띄우지 않음)에는 안내 창만 띄운다.
@MainActor
final class ScreenRegionOCR {
    private let runner: OCRRunner
    private let eventLog: EventLog
    private let permissions: PermissionCenter
    private var overlays: [(panel: RegionOverlayPanel, screen: NSScreen)] = []
    private var screenObserver: NSObjectProtocol?

    init(runner: OCRRunner, eventLog: EventLog, permissions: PermissionCenter) {
        self.runner = runner
        self.eventLog = eventLog
        self.permissions = permissions
    }

    var isSelecting: Bool { !overlays.isEmpty }

    /// 단축키를 누를 때마다 부른다. 선택 중에 다시 누르면 취소한다.
    func begin() {
        if isSelecting { endSelection(); return }
        // 권한이 없고 아직 요청한 적 없으면 여기서 시스템 요청 창이 뜬다.
        let response = permissions.need(.screenRecording, trigger: .featureUse)
        guard response == .proceed else {
            eventLog.log("ocr", "noPermission")
            // 단축키 핸들러 안에서 모달 창을 열지 않도록 한 박자 늦춘다.
            DispatchQueue.main.async { [weak self] in self?.showPermissionGuidance(justRequested: response == .prompt) }
            return
        }
        eventLog.log("ocr", "regionBegin", ["screens": String(NSScreen.screens.count)])
        overlays = NSScreen.screens.map { screen in
            let panel = RegionOverlayPanel(screen: screen)
            panel.selectionView.onSelect = { [weak self] rect in self?.finishSelection(rect, on: screen) }
            panel.selectionView.onCancel = { [weak self] in self?.endSelection() }
            return (panel, screen)
        }
        guard !overlays.isEmpty else { return }
        // 마우스가 있는 화면의 패널이 키 창이 되어 Esc 를 받는다(nonactivatingPanel 이라 앱을 활성화하지 않는다).
        let mouse = NSEvent.mouseLocation
        let keyIndex = overlays.firstIndex { $0.screen.frame.contains(mouse) } ?? 0
        for (i, overlay) in overlays.enumerated() where i != keyIndex { overlay.panel.orderFrontRegardless() }
        overlays[keyIndex].panel.makeKeyAndOrderFront(nil)
        // 첫 클릭 전에도 Esc 가 선택 뷰의 keyDown 으로 가도록(아니면 창이 첫 응답자라 경고음만 난다).
        for overlay in overlays { overlay.panel.makeFirstResponder(overlay.panel.selectionView) }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endSelection() }
        }
    }

    private func endSelection() {
        for overlay in overlays { overlay.panel.orderOut(nil) }
        // 마우스를 떼는 이벤트를 처리 중인 뷰가 그 자리에서 해제되지 않도록 한 박자 늦게 놓는다.
        let retired = overlays
        DispatchQueue.main.async { withExtendedLifetime(retired) {} }
        overlays = []
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }

    private func finishSelection(_ selection: CGRect, on screen: NSScreen) {
        endSelection()
        guard let rect = ScreenRegion.captureRect(forSelection: selection, screenSize: screen.frame.size) else { return }
        let scale = screen.backingScaleFactor
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        Task {
            do {
                let image = try await Self.capture(rect: rect, scale: scale, displayID: displayID)
                runner.extract(fromImage: image)
            } catch {
                handleCaptureError(error)
            }
        }
    }

    // MARK: 캡처

    private enum CaptureError: Error { case noDisplay }

    /// 선택한 영역만 캡처한다. 우리 앱의 창(노치·오버레이)은 제외한다.
    private static func capture(rect: CGRect, scale: CGFloat, displayID: CGDirectDisplayID?) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.noDisplay }
        let me = ProcessInfo.processInfo.processIdentifier
        let filter = SCContentFilter(display: display,
                                     excludingApplications: content.applications.filter { $0.processID == me },
                                     exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        let pixels = ScreenRegion.pixelSize(of: rect, scale: scale)
        config.width = pixels.width
        config.height = pixels.height
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func handleCaptureError(_ error: Error) {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.userDeclined.rawValue {
            eventLog.log("ocr", "noPermission")
            showPermissionGuidance(justRequested: false)
        } else {
            runner.reportFailure(error, source: "region")
        }
    }

    // MARK: 권한 안내

    /// `justRequested`: 방금 시스템 요청 창을 띄웠다(처음 한 번). 아니면 시스템이 이미 답을 기억해 창이 다시 뜨지 않는 경우다.
    private func showPermissionGuidance(justRequested: Bool) {
        let privacy = String(localized: "캡처한 화면은 저장하지 않고 이 Mac 안에서만 처리합니다.")
        PermissionGuidance.show(
            title: justRequested ? String(localized: "화면 기록 권한을 요청했습니다") : String(localized: "화면 기록 권한이 필요합니다"),
            text: justRequested
                ? String(localized: "방금 뜬 시스템 창에서 허용하면 화면 영역의 글자를 읽을 수 있습니다. 허용한 뒤에는 앱을 다시 실행해야 적용될 수 있습니다. 시스템 창이 보이지 않으면 \"설정 열기\"에서 화면 및 시스템 오디오 녹음의 achird notch를 켜 주세요. \(privacy)")
                : String(localized: "화면 영역의 글자를 읽으려면 시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹음에서 achird notch를 켜 주세요. 켠 뒤에는 앱을 다시 실행해야 적용될 수 있습니다. \(privacy)"),
            open: [.screenRecording], center: permissions)
    }
}

// MARK: 오버레이

/// 한 화면을 덮는 투명 패널. 앱을 활성화하지 않고도 키 창이 될 수 있다.
private final class RegionOverlayPanel: NSPanel {
    let selectionView = RegionSelectionView()

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        contentView = selectionView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 드래그로 영역을 고르는 뷰. 선택 밖은 어둡게, 안은 밝게 둔다. 좌표는 뷰 좌표(왼쪽 아래 원점, 점 단위).
private final class RegionSelectionView: NSView {
    var onSelect: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    private var anchor: CGPoint?
    private var current: CGPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        current = anchor
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let anchor else { return }
        let rect = ScreenRegion.selection(from: anchor, to: convert(event.locationInWindow, from: nil))
        self.anchor = nil
        current = nil
        needsDisplay = true
        onSelect?(rect)
    }

    override func rightMouseDown(with event: NSEvent) { onCancel?() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let selection = anchor.flatMap { a in current.map { ScreenRegion.selection(from: a, to: $0) } }
        // 완전히 투명한 곳은 클릭이 아래 창으로 새므로 선택 안쪽도 거의 투명한 값으로 채운다.
        NSColor.black.withAlphaComponent(0.3).setFill()
        bounds.fill()
        guard let selection, selection.width > 0, selection.height > 0 else {
            drawHint(String(localized: "끌어서 글자를 읽을 영역 선택 · Esc 취소"))
            return
        }
        NSColor.black.withAlphaComponent(0.01).setFill()
        NSGraphicsContext.current?.cgContext.setBlendMode(.copy)
        selection.fill()
        NSGraphicsContext.current?.cgContext.setBlendMode(.normal)
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1
        border.stroke()
        drawLabel("\(Int(selection.width)) × \(Int(selection.height))", near: selection)
    }

    private func drawHint(_ text: String) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - 80), withAttributes: attrs)
    }

    private func drawLabel(_ text: String, near rect: CGRect) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                                                    .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attrs)
        let y = rect.minY - size.height - 6 >= 0 ? rect.minY - size.height - 6 : rect.maxY + 4
        text.draw(at: CGPoint(x: min(max(rect.minX, 4), bounds.maxX - size.width - 4), y: y), withAttributes: attrs)
    }
}
