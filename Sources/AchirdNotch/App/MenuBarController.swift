import AchirdCore
import AppKit

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    /// 메뉴바 메뉴. 열릴 때마다(`menuNeedsUpdate`) 다시 채워 잠자기 방지 상태·남은 시간이 낡지 않는다.
    private let statusMenu = NSMenu()
    private let services: Services
    private let showSettings: @MainActor (SettingsPaneID?) -> Void
    private let showFaceTest: @MainActor () -> Void
    private let redrawNotch: @MainActor () -> Void
    var startTour: @MainActor () -> Void = {}
    /// 위성에서 고른 세션의 답 기다림 알림을 지운다(노치의 Claude 페이지에서 5초 동안 되돌릴 수 있다).
    var closeWaiting: @MainActor (SessionRow) -> Void = { _ in }
    private var conflicts: [String] = []
    private var runningApps: RunningAppsObserver?

    init(services: Services, showSettings: @escaping @MainActor (SettingsPaneID?) -> Void, redrawNotch: @escaping @MainActor () -> Void,
         showFaceTest: @escaping @MainActor () -> Void) {
        self.services = services
        self.showSettings = showSettings
        self.showFaceTest = showFaceTest
        self.redrawNotch = redrawNotch
        super.init()
        statusMenu.delegate = self
        statusItem.menu = statusMenu

        runningApps = RunningAppsObserver { [weak self] in self?.refreshConflicts() }
        observeContinuously({ [weak self] in
            _ = self?.services.settings.settings.warnOtherNotchApps
            _ = self?.services.settings.settings.presentationMode
            _ = self?.services.settings.settings.menuBarIconVisible
        }, onChange: { [weak self] in self?.rebuild() })
        refreshConflicts()
    }

    private var showsWarning: Bool { !conflicts.isEmpty && services.settings.settings.warnOtherNotchApps }

    /// 메뉴바 메뉴와 노치 우클릭 메뉴가 함께 쓰는 메뉴. 항목과 동작은 여기 한 곳에만 있다.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        fill(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    private func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        if showsWarning {
            let warn = NSMenuItem(title: String(localized: "다른 노치 앱 실행 중: ") + conflicts.joined(separator: ", "),
                                  action: #selector(explainConflicts), keyEquivalent: "")
            warn.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            warn.target = self
            menu.addItem(warn)
            menu.addItem(.separator())
        }
        let settings = NSMenuItem(title: String(localized: "설정…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        let redraw = NSMenuItem(title: String(localized: "노치 다시 그리기"), action: #selector(redraw), keyEquivalent: "")
        let hidden = services.settings.settings.presentationMode
        let hide = NSMenuItem(title: hidden ? String(localized: "노치 다시 보이기") : String(localized: "노치 숨기기"), action: #selector(toggleHidden), keyEquivalent: "")
        let face = NSMenuItem(title: String(localized: "내 얼굴 인식 테스트…"), action: hidden ? nil : #selector(openFaceTest), keyEquivalent: "")
        face.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil)
        let tour = ClosureMenuItem(title: String(localized: "사용법 둘러보기")) { [weak self] in self?.startTour() }
        tour.isHidden = hidden
        let restart = NSMenuItem(title: String(localized: "다시 시작"), action: #selector(restart), keyEquivalent: "")
        let quit = NSMenuItem(title: String(localized: "종료"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        for item in [settings, face, redraw, hide, restart] { item.target = self }
        [settings, face, timerItem(), caffeinateItem(), .separator(), hide, redraw, tour, .separator(), restart, quit].forEach(menu.addItem)
        let showsIcon = services.settings.settings.menuBarIconVisible
        menu.insertItem(ClosureMenuItem(title: showsIcon ? String(localized: "메뉴바 아이콘 숨기기") : String(localized: "메뉴바 아이콘 보이기")) { [services] in
            services.settings.settings.menuBarIconVisible = !showsIcon
        }, at: menu.index(of: redraw))
        if services.settings.settings.hiddenBubbles.contains(where: { $0.value > .now }) {
            menu.insertItem(ClosureMenuItem(title: String(localized: "숨긴 위성 다시 보이기")) { [services] in
                services.settings.settings.hiddenBubbles = [:]
            }, at: menu.index(of: hide))
        }
    }

    private func timerItem() -> NSMenuItem {
        let item = NSMenuItem(title: [String(localized: "타이머"), services.timer.run?.statusText(at: .now)].compactMap { $0 }.joined(separator: " · "),
                              action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        item.submenu = makeTimerMenu()
        return item
    }

    /// 타이머 시간 메뉴. 도는 동안 고르면 지금부터 새로 잰다.
    func makeTimerMenu() -> NSMenu {
        let menu = NSMenu()
        if services.timer.run != nil {
            menu.addItem(ClosureMenuItem(title: String(localized: "+5분")) { [services] in services.timer.extend(by: 5 * 60) })
            menu.addItem(.separator())
        }
        for duration in NotchTimer.choices {
            menu.addItem(ClosureMenuItem(title: KeepAwake.durationText(duration)) { [services] in services.timer.start(duration) })
        }
        menu.addItem(ClosureMenuItem(title: String(localized: "직접 입력…")) { [weak self] in Task { await self?.askTimerDuration() } })
        if services.timer.run != nil {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: String(localized: "타이머 끄기")) { [services] in services.timer.stop() })
        }
        return menu
    }

    private var askingTimer = false

    /// 타이머 시간을 글로 받는다. 알아볼 수 없으면 적은 글을 남긴 채 다시 묻는다.
    private func askTimerDuration() async {
        guard !askingTimer else { return }
        askingTimer = true
        defer { askingTimer = false }
        let previous = NSWorkspace.shared.frontmostApplication
        defer { previous?.activate() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = String(localized: "예: 40분, 1시간 30분")
        field.setAccessibilityLabel(String(localized: "타이머 시간"))
        var retry = false
        while true {
            let alert = NSAlert()
            alert.messageText = String(localized: "타이머 시간")
            alert.informativeText = retry ? String(localized: "1분부터 24시간까지, 40분이나 1시간 30분처럼 적어 주세요.") : String(localized: "숫자만 적으면 분입니다.")
            alert.addButton(withTitle: String(localized: "시작"))
            alert.addButton(withTitle: String(localized: "취소"))
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            guard await alert.runModalAfterActivating() == .alertFirstButtonReturn else { return }
            if let duration = NotchTimer.duration(from: field.stringValue) { return services.timer.start(duration) }
            retry = true
        }
    }

    /// 잠자기 방지 하위 메뉴: 기간(시한이 도는 동안은 "+15분" 연장), 무기한, 켜져 있을 때만 끄기.
    private func caffeinateItem() -> NSMenuItem {
        let state = services.caffeinate.state
        let now = Date()
        let item = NSMenuItem(title: [String(localized: "잠자기 방지"), state.statusText(at: now)].compactMap { $0 }.joined(separator: " · "),
                              action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "cup.and.saucer", accessibilityDescription: nil)
        item.submenu = makeCaffeinateMenu()
        return item
    }

    private func makeCaffeinateMenu() -> NSMenu {
        let state = services.caffeinate.state
        let now = Date()
        let submenu = NSMenu()
        for (index, duration) in KeepAwake.choices.enumerated() {
            let choice = NSMenuItem(title: state.choiceTitle(duration, now: now), action: #selector(chooseCaffeinate(_:)),
                                    keyEquivalent: "")
            choice.tag = index
            choice.target = self
            if duration == nil, state == .indefinitely { choice.state = .on }
            submenu.addItem(choice)
        }
        if state.isOn(at: now) {
            let off = NSMenuItem(title: String(localized: "끄기"), action: #selector(stopCaffeinate), keyEquivalent: "")
            off.target = self
            [.separator(), off].forEach(submenu.addItem)
        }
        return submenu
    }

    /// 위성 거품 오른쪽 클릭 메뉴: 그 거품이 하는 일, 삭제(그 세션의 알림만), 숨기기(거품 전체, 고른 시간), 관련 설정.
    func makeBubbleMenu(_ kind: ActivityKind, open: @escaping @MainActor () -> Void, hide: @escaping @MainActor (BubbleHide) -> Void) -> NSMenu {
        let menu = switch kind {
        case .timer: makeTimerMenu()
        case .caffeine: makeCaffeinateMenu()
        default: NSMenu()
        }
        let pane: SettingsPaneID = switch kind {
        case .claude: .claude
        case .gemini: .gemini
        case .gpt: .gpt
        default: .activities
        }
        switch kind {
        case .claude:
            menu.addItem(ClosureMenuItem(title: String(localized: "Claude Code 펼치기"), handler: open))
        case .gemini: menu.addItem(ClosureMenuItem(title: String(localized: "Antigravity 펼치기"), handler: open))
        case .gpt: menu.addItem(ClosureMenuItem(title: String(localized: "Codex 펼치기"), handler: open))
        case .camera, .microphone:
            let text = services.privacyMonitor.activities.first { $0.kind == kind }.flatMap { SatelliteTooltip.text(for: $0, now: .now) }
            if let text { menu.addItem(NSMenuItem(title: text, action: nil, keyEquivalent: "")) }
        default: break
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        if let delete = deleteItem(kind) { menu.addItem(delete) }
        let hideItem = NSMenuItem(title: String(localized: "위성에서 숨기기"), action: nil, keyEquivalent: "")
        hideItem.submenu = NSMenu()
        for duration in BubbleHide.allCases {
            hideItem.submenu?.addItem(ClosureMenuItem(title: duration.title) { hide(duration) })
        }
        menu.addItem(hideItem)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: String(localized: "위성 설정…")) { [showSettings] in showSettings(pane) })
        return menu
    }

    /// 지울 것이 있을 때만: 답을 기다리는 세션(여럿이면 골라서), 없으면 끝나거나 멈춘 표시.
    private func deleteItem(_ kind: ActivityKind) -> NSMenuItem? {
        let title = String(localized: "위성에서 삭제")
        if kind == .claude {
            let center = services.claude
            let waiting = center.waitingRows.filter(center.canHide)
            if waiting.count == 1 { return ClosureMenuItem(title: title) { [closeWaiting] in closeWaiting(waiting[0]) } }
            if waiting.count > 1 {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let menu = NSMenu()
                for row in waiting { menu.addItem(ClosureMenuItem(title: row.title) { [closeWaiting] in closeWaiting(row) }) }
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(title: String(localized: "\(waiting.count)개 모두 삭제")) { for row in waiting { center.hideQuestion(row) } })
                item.submenu = menu
                return item
            }
        }
        let ended: AgentBubbleState
        let dismiss: () -> Void
        switch kind {
        case .claude: (ended, dismiss) = (services.claude.bubbleState, services.claude.dismissEnded)
        case .gemini: (ended, dismiss) = (services.gemini.bubbleState, services.gemini.dismissEnded)
        case .gpt: (ended, dismiss) = (services.gpt.bubbleState, services.gpt.dismissEnded)
        default: return nil
        }
        // 노치가 답을 쥔 승인·질문이 있으면 권하지 않는다. 점만 사라지고 위성은 남아 지워지지 않은 것처럼 보인다.
        guard ended.urgent != .attention, ended.dots.contains(where: { $0 == .failed || $0 == .done }) else { return nil }
        return ClosureMenuItem(title: title, handler: dismiss)
    }

    /// 새 노치 앱이 나타나면 노치 날개에 4초 경고를 한 번 띄운다(메뉴바 아이콘은 메뉴바 정리 앱에 가려질 수 있다).
    private func refreshConflicts() {
        let previous = conflicts
        conflicts = Coexistence.conflicts(running: NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if let title = Coexistence.notice(previous: previous, current: conflicts,
                                          warn: services.settings.settings.warnOtherNotchApps) {
            services.taskProgress.finish("coexistence", title: title, outcome: .failure, seconds: 4)
            services.eventLog.log("app", "otherNotchApp", ["count": String(conflicts.count)])
        }
        if conflicts != previous || statusItem.button?.image == nil { rebuild() }
    }

    private func rebuild() {
        fill(statusMenu)
        statusItem.button?.image = icon(warning: showsWarning)
        statusItem.isVisible = services.settings.settings.menuBarIconVisible
    }

    /// 경고 시 아이콘 오른쪽 위에 점(테두리를 비워 모양과 구분). 번들 없이 실행하면 그림 파일이 없어 시스템 기호를 쓴다.
    private func icon(warning: Bool) -> NSImage? {
        guard let base = NSImage(named: "MenuBarIconTemplate")
            ?? NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: nil) else { return nil }
        base.isTemplate = true
        base.accessibilityDescription = "achird notch"
        guard warning else { return base }
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            let d: CGFloat = 6
            let dot = NSRect(x: rect.maxX - d, y: rect.maxY - d, width: d, height: d)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = String(localized: "achird notch — 다른 노치 앱 실행 중")
        return image
    }

    @objc private func explainConflicts() {
        let alert = NSAlert()
        alert.messageText = String(localized: "다른 노치 앱이 실행 중입니다")
        alert.informativeText = String(localized: "\(conflicts.joined(separator: ", "))도 노치 자리에 그리기 때문에 화면이 겹칠 수 있습니다. ")
            + String(localized: "achird notch는 다른 앱을 종료하지 않습니다. 겹침이 불편하면 그 앱을 직접 종료하거나 ")
            + String(localized: "메뉴의 '노치 숨기기'를 쓰세요.")
        Task { _ = await alert.runModalAfterActivating() }
    }

    @objc private func openFaceTest() { showFaceTest() }

    @objc private func openSettings() { showSettings(nil) }

    @objc private func toggleHidden() { services.settings.settings.presentationMode.toggle() }

    @objc private func redraw() { redrawNotch() }

    @objc private func chooseCaffeinate(_ sender: NSMenuItem) {
        guard KeepAwake.choices.indices.contains(sender.tag) else { return }
        if !services.caffeinate.choose(KeepAwake.choices[sender.tag]) {
            services.taskProgress.finish("caffeinate", title: String(localized: "잠자기 방지 못 켬"), outcome: .failure, seconds: 4)
        }
    }

    @objc private func stopCaffeinate() { services.caffeinate.stop() }

    /// 이 프로세스가 끝나기를 기다렸다가 같은 앱을 여는 셸(`Relaunch`)을 먼저 띄우고 종료한다. 셸을 못 띄우면 종료하지 않는다.
    /// 사용자가 고른 자기 재실행이라 "설치한 앱 자동 실행 금지"(DMG 설치)와는 별개다.
    @objc private func restart() {
        guard let arguments = Relaunch.shellArguments(pid: ProcessInfo.processInfo.processIdentifier,
                                                      bundleURL: Bundle.main.bundleURL,
                                                      executableURL: Bundle.main.executableURL) else { return }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = arguments
        do {
            try shell.run()
        } catch {
            services.eventLog.log("app", "restartFailed")
            services.taskProgress.finish("restart", title: String(localized: "다시 시작 못 함"), outcome: .failure, seconds: 4)
            return
        }
        services.eventLog.log("app", "restart")
        NSApp.terminate(nil)
    }

}
