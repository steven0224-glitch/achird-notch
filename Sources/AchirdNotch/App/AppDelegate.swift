import AchirdCore
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var services: Services?
    private var notch: NotchController?
    private var menuBar: MenuBarController?
    private var settingsWindow: SettingsWindowController?
    private var faceTest: FaceTestController?
    private var shelf: ShelfWidget?
    private var pendingShelfFiles: [URL] = []
    private var picker: ClipboardPickerController?
    private let pickerHotkey = HotkeySlot()
    private var expander: SnippetExpander?
    private var screenOCR: ScreenRegionOCR?
    private let ocrHotkey = HotkeySlot()
    private let notchHotkey = HotkeySlot()
    private var snippetsWereActive = false
    private var autoPasteWasEnabled = false
    private var terminateSignal: DispatchSourceSignal?
    private var claudeListener: ClaudeHookListener?
    private var claudeWatcher: SessionsWatcher?
    private var claudeTicker: Task<Void, Never>?
    private var agentWatchers: [AgentBrand: GeminiWatcher] = [:]
    private var agentTickers: [AgentBrand: Task<Void, Never>] = [:]
    private var screenStateObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var isScreenLocked = false
    private var isScreenAsleep = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        handleSIGTERMAsQuit()
        let tourMemory = TourMemory() // 설정을 읽기 전에.
        let services = Services()
        services.eventLog.prune()
        services.eventLog.log("app", "launch")
        let notch = NotchController(services: services)
        let faceTest = FaceTestController(settings: services.settings, progress: services.taskProgress)
        self.faceTest = faceTest
        let settingsWindow = SettingsWindowController(services: services, showFaceTest: { [weak faceTest] in faceTest?.show() })
        let menuBar = MenuBarController(services: services,
                                        showSettings: { [weak settingsWindow] in settingsWindow?.show(pane: $0) },
                                        redrawNotch: { [weak notch] in notch?.relayout() },
                                        showFaceTest: { [weak faceTest] in faceTest?.show() })
        notch.contextMenuProvider = { [weak menuBar] in menuBar?.makeMenu() ?? NSMenu() }
        notch.bubbleMenuProvider = { [weak menuBar] in menuBar?.makeBubbleMenu($0, open: $1, hide: $2) }
        menuBar.closeWaiting = { [weak notch] in notch?.onCloseWaiting?($0) }
        notch.timerMenuProvider = { [weak menuBar] in menuBar?.makeTimerMenu() ?? NSMenu() }
        let music = MusicWidget(coordinator: services.musicCoordinator, settings: services.settings,
                                audioCenter: services.audioEngine.center,
                                onReadingChanged: { [weak notch] in notch?.setHold(.lyrics, $0) })
        services.audioEngine.center.onSelectOutputFailed = {
            services.taskProgress.finish("audio-output", title: String(localized: "\($0)로 못 바꿈"), outcome: .failure, seconds: 4)
        }
        notch.register(widget: music)
        notch.register(activitySource: music)
        services.musicCoordinator.start()
        let system = SystemWidget(monitor: services.systemMonitor, settings: services.settings)
        notch.register(widget: system)
        notch.register(activitySource: system)
        let battery = BatteryWidget(monitor: services.batteryMonitor)
        notch.register(widget: battery)
        notch.register(activitySource: battery)
        let clipboard = ClipboardWidget(monitor: services.clipboardMonitor)
        clipboard.openSettings = { [weak settingsWindow] in settingsWindow?.show(pane: .clipboard) }
        notch.register(widget: clipboard)
        services.clipboardMonitor.start()
        setUpPickerAndSnippets(services)
        let shelf = ShelfWidget(store: services.shelfStore, eventLog: services.eventLog)
        notch.register(widget: shelf)
        notch.register(activitySource: shelf)
        notch.onDrop = { [weak shelf] in shelf?.accept($0) }
        clipboard.ignoredBundleIDs = { Set(services.settings.settings.clipboardIgnoredBundleIDs) }
        clipboard.canSendToShelf = { services.settings.settings.enabledWidgets.contains(.shelf) }
        clipboard.sendToShelf = { [weak shelf] in shelf?.acceptClipboard($0) }
        connectShelfForFileOpening(shelf)
        shelf.setHold = { [weak notch] in notch?.setHold($0, $1) }
        shelf.openSettings = { [weak settingsWindow] in settingsWindow?.show(pane: .shelf) }
        shelf.removeFailed = { services.taskProgress.finish("shelf-remove", title: String(localized: "선반에서 못 뺌"), outcome: .failure) }
        setUpOCR(services, shelf: shelf)
        setUpMediaTools(services, shelf: shelf)
        setUpDMGInstall(services, shelf: shelf)
        notch.register(widget: StorageWidget(controller: StorageDetailWindowController(model: services.storageCleanup)))
        notch.register(activitySource: services.taskProgress)
        notch.register(activitySource: PrivacyIndicatorSource(monitor: services.privacyMonitor))
        services.privacyMonitor.start()
        notch.register(activitySource: CaffeinateSource(caffeinate: services.caffeinate))
        notch.register(activitySource: TimerSource(timer: services.timer))
        notch.register(activitySource: services.earphones)
        services.earphones.start()
        services.folderInbox.onCapture = { [weak shelf] in shelf?.captured($0) }
        services.folderInbox.onDownload = { [weak shelf] in shelf?.downloaded($0) }
        notch.onWingClicked = { [weak shelf] in if $0 == .fileDrag { shelf?.takeShownDownload() } }
        services.folderInbox.start()
        services.timer.onFinish = { [weak notch] duration in
            services.taskProgress.finish("timer", title: String(localized: "\(KeepAwake.durationText(duration)) 타이머 끝"), seconds: 6)
            notch?.timerFinished()
            services.eventLog.log("timer", "finish", ["minutes": String(Int(duration / 60))])
            // 발표 중에는 노치도 숨어 있으므로 소리도 내지 않는다.
            if !services.settings.settings.presentationMode { NSSound(named: "Glass")?.play() }
        }
        let weather = WeatherWidget(service: services.weatherService, settings: services.settings)
        weather.openSettings = { [weak settingsWindow] in settingsWindow?.show(pane: .weather) }
        notch.register(widget: weather)
        services.weatherService.onWetSoon = { wet in
            services.eventLog.log("weather", "wetNotice", ["snow": wet.isSnow ? "yes" : "no"])
            services.taskProgress.finish("wet", title: wet.title(now: .now),
                                         outcome: .notice(symbol: wet.isSnow ? "cloud.snow.fill" : "cloud.rain.fill"), seconds: 8)
        }
        // 처음 켠 맥에서는 위치 권한 창이 둘러보기를 가리지 않게 끝난 뒤에 시작한다.
        if !tourMemory.isPending { services.weatherService.start() }
        setUpClaude(services, notch: notch)
        setUpGemini(services)
        setUpGPT(services)
        for brand in AgentBrand.allCases { setUpAgent(brand, services, notch: notch) }
        // 이벤트 종류만 남긴다(퍼센트·시각 등 값은 남기지 않는다).
        let eventLog = services.eventLog
        services.batteryMonitor.onEvent = { eventLog.log("battery", "event", ["kind": $0.logName]) }
        services.batteryMonitor.start()
        eventLog.log("battery", "start", ["present": services.batteryMonitor.info == nil ? "no" : "yes"])
        // 센서 읽기 한 번의 값 개수와 소요시간만 남긴다(값 자체는 남기지 않는다).
        Task {
            let snap = await services.systemMonitor.sampleOnce()
            services.eventLog.log("system", "sample", [
                "temps": String(snap.rawTemperatures.count),
                "dieTemp": snap.dieTemp == nil ? "no" : "yes",
                "gpu": snap.gpuUtilization == nil ? "no" : "yes",
                "ms": String(Int((snap.sampleDuration * 1000).rounded())),
            ])
        }
        self.services = services
        self.notch = notch
        self.menuBar = menuBar
        self.settingsWindow = settingsWindow
        applyNotchHotkey(services)
        observeContinuously({ _ = services.settings.settings.notchHotkey },
                            onChange: { [weak self] in self?.applyNotchHotkey(services) })
        setUpScreenPowerObservers(services, notch: notch)
        services.audioEngine.start()
        syncLaunchAtLogin(services)
        setUpTour(services, notch: notch, menuBar: menuBar, memory: tourMemory)
    }

    private func setUpTour(_ services: Services, notch: NotchController, menuBar: MenuBarController, memory: TourMemory) {
        menuBar.startTour = { [weak notch] in notch?.startTour() }
        notch.onTourEnded = {
            memory.finish()
            services.weatherService.start()
        }
        guard memory.isPending else { return }
        // 이 맥에 없는 AI 는 꺼 두고 둘러보기에서 고르게 한다.
        for (ai, presence) in AgentPresence.look() where !presence.app { services.settings.setAgent(ai, shown: false) }
        Task { [weak notch] in
            try? await Task.sleep(for: .seconds(1))
            notch?.startTour()
        }
    }

    func showSettings() { settingsWindow?.show() }

    /// 시스템 설정에서 권한을 바꾸고 돌아오면(설정 창·안내 창으로 앱이 활성화될 때) 상태를 다시 읽고,
    /// 스니펫 권한이 생겼으면 탭을 설치한다.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard let services else { return }
        services.permissions.refresh()
        services.folderInbox.retry()
        syncLaunchAtLogin(services)
        applyOCRHotkey(services, retryFailed: true)
        applyNotchHotkey(services, retryFailed: true)
        applyPickerAndSnippets(services, retryFailed: true)
        PermissionGuidance.resume(center: services.permissions)
    }

    /// AppKit 기본 SIGTERM 처리는 applicationWillTerminate 없이 프로세스를 끝내 어댑터(perl 자식)가 남았다(`pkill`, `scripts/install.sh`).
    /// SIGTERM 을 무시로 돌리고 디스패치 소스로 받아 일반 종료 경로(`NSApp.terminate`)로 보낸다.
    private func handleSIGTERMAsQuit() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // 메인 큐 블록 안에서 terminate 를 부르면 종료를 미루는 동안 메인 큐(남은 저장)가 돌지 않아, 런 루프로 넘겨 부른다.
        source.setEventHandler {
            MainActor.assumeIsolated {
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0, inModes: [.common])
            }
        }
        source.resume()
        terminateSignal = source
    }

    /// 로그인 항목의 실제 상태가 진실이다(시스템 설정에서 바뀔 수 있다). 시작할 때는 등록·해제를 하지 않고 설정 값만 맞춘다.
    private func syncLaunchAtLogin(_ services: Services) {
        services.launchAtLogin.refresh()
        let actual = services.launchAtLogin.isOn
        if services.settings.settings.launchAtLogin != actual { services.settings.settings.launchAtLogin = actual }
    }

    /// 선반 메뉴의 "글자 추출" 과 화면 영역 OCR 단축키(권한 없음 — 화면 기록 권한은 캡처할 때만 필요)를 설정에 맞춰 둔다.
    private func setUpOCR(_ services: Services, shelf: ShelfWidget) {
        let runner = OCRRunner(services: services)
        shelf.fileActions.append(ShelfFileAction(title: String(localized: "글자 추출"), applies: { TextRecognizer.supports(fileURL: $0) },
                                                 perform: { runner.extract(fromFile: $0) }))
        screenOCR = ScreenRegionOCR(runner: runner, eventLog: services.eventLog, permissions: services.permissions)
        applyOCRHotkey(services)
        observeContinuously({ _ = services.settings.settings.ocrHotkey },
                            onChange: { [weak self] in self?.applyOCRHotkey(services) })
    }

    /// 선반 메뉴의 "용량 줄이기"(JPEG·PNG·HEIC·PDF). 결과는 원본 옆 `-optimized` 파일이고 선반에도 들어간다.
    private func setUpMediaTools(_ services: Services, shelf: ShelfWidget) {
        let runner = MediaOptimizeRunner(services: services)
        shelf.fileActions.append(ShelfFileAction(title: String(localized: "용량 줄이기"), applies: { MediaOptimizer.supports(fileURL: $0) },
                                                 perform: { runner.optimize(fileAt: $0) }))
        for target in MediaOptimizer.imageTargets {
            shelf.fileActions.append(ShelfFileAction(title: String(localized: "형식 바꾸기 · \(target.preferredFilenameExtension?.uppercased() ?? "")"),
                                                     applies: { MediaOptimizer.canConvert(fileURL: $0, to: target) },
                                                     perform: { runner.convert(fileAt: $0, to: target) }))
        }
        shelf.mergePDFs = { runner.mergePDFs($0) }
    }

    /// 선반 메뉴의 "설치…"(.dmg). 확인 창에서 허락하면 `/Applications` 로 복사하고, 이미지는 어떤 경우에도 꺼낸다.
    private func setUpDMGInstall(_ services: Services, shelf: ShelfWidget) {
        let runner = DMGInstallRunner(services: services)
        shelf.fileActions.append(ShelfFileAction(title: String(localized: "설치…"), applies: { DMGInstaller.supports(fileURL: $0) },
                                                 perform: { runner.install(dmgAt: $0) }))
    }

    /// Claude Code 데스크탑 세션 연동: 거품·자동 펼침·승인 붙잡기·끝남 알림을 잇고, `claudeEnabled` 에 맞춰 서버·파일 감시·1초 틱을 켜고 끈다.
    /// 꺼지면 서버가 닫혀 훅은 연결에 실패한다(Claude Code 가 제 승인 창을 쓴다, R16).
    private func setUpClaude(_ services: Services, notch: NotchController) {
        let center = services.claude
        let replies = ClaudeReplyDelivery(currentRows: { center.acceptsRequests ? center.rows : [] })
        claudeListener = ClaudeHookListener(center: center, gemini: services.gemini, gpt: services.gpt, replies: replies,
                                            log: { services.eventLog.log("claude", $0, $1) })
        claudeWatcher = SessionsWatcher(directory: services.claudeDisk.sessionsDirectory,
                                        hasSessions: { !center.rows.isEmpty },
                                        onChange: {
            services.claudeDisk.refreshAsync { files, meta, tails in
                center.applyDiskSnapshot(allFiles: files, meta: meta, tails: tails)
            }
        })
        let widget = ClaudeWidget(center: center, chat: Self.chat(.claude, services, notch), log: { services.eventLog.log("claude", $0, $1) },
                                 sendReply: { try await replies.send($0, text: $1) },
                                 setReading: { replies.setReading($0) },
                                 setHold: { [weak notch] in notch?.setHold($0, $1) },
                                 followUpFailed: { services.taskProgress.finish("claude-follow-up", title: String(localized: "못 보냄 · \($0)"), outcome: .failure, seconds: 6) },
                                 collapseAfterAnswers: { [weak notch] in notch?.collapseAfterClaudeAnswers() },
                                 shrinkToContent: { [weak notch] in notch?.shrinkToContent() })
        notch.register(widget: widget)
        notch.onClaudeReplyEscape = { [weak widget] in widget?.cancelReply() ?? false }
        notch.register(activitySource: ClaudeActivitySource(center: center, settings: services.settings))
        // 붙잡기는 카드가 보이는 동안만 컨트롤러가 건다(다른 페이지에 펼친 노치는 붙잡지 않는다). 새 요청마다 안전 한도를 새로 잰다.
        center.onNeedsAttention = { [weak notch] in notch?.claudeRequestArrived() }
        center.onAnswered = { [weak notch] in notch?.answered(denied: $0) }
        // 데스크탑에서 허락한 순간을 아는 신호. 기다리는 카드가 있는 동안만 로그를 본다.
        let answers = DesktopPermissionWatcher { center.desktopAnswered($0) }
        center.onQueueEmptyChanged = { [weak notch] empty in
            if empty { answers.stop() } else { answers.start() }
            notch?.setClaudePending(!empty)
        }
        // 카드 무장(R18)은 Claude 페이지가 지금 페이지가 된 때부터 잰다(R19).
        notch.onClaudePageShownChanged = { center.pageVisible = $0 }
        notch.onClaudeWaitList = { [weak widget] in widget?.openWaitingSessions() }
        notch.onCloseWaiting = { [weak widget] in widget?.closeWaiting($0) }
        center.onNeedsFastTick = { [weak self] in self?.restartClaudeTicker() }
        center.onSessionDone = { sessionId, title in
            let s = services.settings.settings
            guard s.claudeEnabled, s.claudeDoneNotice else { return }
            services.taskProgress.finish("claude-done-\(sessionId)", title: String(localized: "끝남 · \(title)"), seconds: 5)
        }
        center.onLimitNear = { row in
            let s = services.settings.settings
            guard s.claudeEnabled, s.claudeLimitNotice else { return }
            services.taskProgress.finish("claude-limit-\(row.kind)", title: String(localized: "Claude Code \(row.label) 한도 \(Int(row.percent.rounded()))%"), outcome: .failure, percent: row.percent, seconds: 6)
        }
        center.onLimitReset = { label in
            let s = services.settings.settings
            guard s.claudeEnabled, s.claudeLimitNotice else { return }
            services.taskProgress.finish("claude-limit-reset-\(label)", title: String(localized: "Claude Code \(label) 한도 초기화됨"), seconds: 6)
        }
        applyClaude(services)
        observeContinuously({ _ = services.settings.settings.claudeEnabled },
                            onChange: { [weak self] in self?.applyClaude(services) })
        // 카드를 보일 페이지가 없으면 요청을 들지 않는다(R17).
        let acceptsRequests = { services.settings.settings.claudeEnabled && services.settings.settings.enabledWidgets.contains(.claude) }
        var lastAccepts = acceptsRequests()
        center.acceptsRequests = lastAccepts
        observeContinuously({ _ = acceptsRequests() }, onChange: {
            let next = acceptsRequests()
            guard next != lastAccepts else { return }
            lastAccepts = next
            center.acceptsRequests = next
            if !next { replies.reset() }
        })
    }

    private func setUpGemini(_ services: Services) {
        let center = services.gemini
        agentWatchers[.gemini] = GeminiWatcher {
            services.geminiDB.refreshAsync(showsUsage: center.pageVisible) { records, transcripts, usage in
                center.applyDBSnapshot(records, transcripts: transcripts, usage: usage)
            } failed: {
                if center.databaseReadFailed() { services.eventLog.log("gemini", "dbUnreadable", [:]) }
            }
            if let agy = GeminiQuota.executable(), center.beginQuotaRead() {
                Task {
                    let limits = await GeminiQuota.read(agy)
                    center.finishQuotaRead(limits)
                    services.eventLog.log("gemini", "quota", ["ok": limits == nil ? "no" : "yes"])
                }
            }
        }
    }

    private func setUpGPT(_ services: Services) {
        let center = services.gpt
        agentWatchers[.gpt] = GeminiWatcher {
            services.codex.refreshAsync { snap in
                center.selfReviewed = snap.selfReviewed
                center.applyDBSnapshot(snap.records, transcripts: snap.transcripts)
                for (event, at) in snap.events { center.receiveHook(event, requestId: UUID(), at: at) { _ in } }
                if let limits = snap.limits { center.finishQuotaRead(limits) }
            } failed: {
                if center.databaseReadFailed() { services.eventLog.log("gpt", "dbUnreadable", [:]) }
            }
        }
    }

    /// Gemini·GPT 가 함께 쓰는 배선: 페이지·거품·자동 펼침·끝남·한도 알림, 설정에 맞춘 켜고 끄기.
    private func setUpAgent(_ brand: AgentBrand, _ services: Services, notch: NotchController) {
        let center = services.agent(brand), key = brand.rawValue
        let settings = { services.settings.settings[agent: brand] }
        let widget = GeminiWidget(center: center, chat: Self.chat(brand.widget, services, notch), log: { services.eventLog.log(key, $0, $1) })
        widget.openSettings = { [weak self] in self?.settingsWindow?.show(pane: brand == .gpt ? .gpt : .gemini) }
        notch.register(widget: widget)
        notch.register(activitySource: GeminiActivitySource(center: center, settings: services.settings))
        center.onNeedsAttention = { [weak notch] in notch?.agentRequestArrived(brand) }
        center.onQueueEmptyChanged = { [weak self, weak notch] empty in
            notch?.setAgentPending(brand, !empty)
            if !empty { self?.restartAgentTicker(brand) }
        }
        center.onSessionDone = { conversationId, title in
            guard settings().enabled, settings().doneNotice else { return }
            services.taskProgress.finish("\(key)-done-\(conversationId)", title: String(localized: "끝남 · \(title)"), seconds: 5)
        }
        center.onLimitNear = { row in
            guard settings().enabled, settings().limitNotice else { return }
            services.taskProgress.finish("\(key)-limit-\(row.kind)", title: String(localized: "\(brand.name) \(row.label) 한도 \(Int(row.percent.rounded()))%"), outcome: .failure, percent: row.percent, seconds: 6)
        }
        center.onLimitReset = { label in
            guard settings().enabled, settings().limitNotice else { return }
            services.taskProgress.finish("\(key)-limit-reset-\(label)", title: String(localized: "\(brand.name) \(label) 한도 초기화됨"), seconds: 6)
        }
        applyAgent(brand, services)
        observeContinuously({ _ = settings().enabled }, onChange: { [weak self] in self?.applyAgent(brand, services) })
        let acceptsRequests = { settings().enabled && services.settings.settings.enabledWidgets.contains(brand.widget) }
        var lastAccepts = acceptsRequests()
        center.acceptsRequests = lastAccepts
        observeContinuously({ _ = acceptsRequests() }, onChange: {
            let next = acceptsRequests()
            guard next != lastAccepts else { return }
            lastAccepts = next
            center.acceptsRequests = next
        })
    }

    private static func chat(_ ai: WidgetID, _ services: Services, _ notch: NotchController) -> AgentChat {
        AgentChat(ai, home: { services.settings.settings[home: ai] },
                  setHold: { [weak notch] in notch?.setHold($0, $1) },
                  shrinkToContent: { [weak notch] in notch?.shrinkToContent() })
    }

    private func syncHookListener(_ services: Services) {
        let s = services.settings.settings
        if s.claudeEnabled || AgentBrand.allCases.contains(where: { s[agent: $0].enabled }) {
            claudeListener?.start()
        } else {
            claudeListener?.stop()
        }
    }

    /// 화면이 꺼지거나 잠긴 동안 주기 폴링을 쉬고, 깨어나면 즉시 재개한다.
    private func setUpScreenPowerObservers(_ services: Services, notch: NotchController) {
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        func add(_ nc: NotificationCenter, _ name: Notification.Name, _ handle: @escaping @MainActor () -> Void) {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handle() }
            }
            screenStateObservers.append((nc, token))
        }
        add(distributed, .init("com.apple.screenIsLocked")) { [weak self] in
            self?.isScreenLocked = true
            services.claude.screenLocked()
            self?.syncScreenPower()
        }
        add(distributed, .init("com.apple.screenIsUnlocked")) { [weak self, weak notch] in
            self?.isScreenLocked = false
            self?.isScreenAsleep = false // 풀었으면 화면도 켜져 있다.
            services.claude.screenUnlocked()
            notch?.relayoutSoon()
            self?.syncScreenPower()
        }
        add(workspace, NSWorkspace.screensDidSleepNotification) { [weak self] in
            self?.isScreenAsleep = true
            self?.syncScreenPower()
        }
        add(workspace, NSWorkspace.screensDidWakeNotification) { [weak self] in
            self?.isScreenAsleep = false
            self?.syncScreenPower()
        }
        add(workspace, NSWorkspace.willSleepNotification) { [weak self] in
            self?.isScreenAsleep = true
            self?.syncScreenPower()
        }
        add(workspace, NSWorkspace.didWakeNotification) { [weak self] in
            self?.isScreenAsleep = false
            self?.syncScreenPower()
        }
        // 잠긴 상태에서 앱을 업데이트해도 이후에 도착한 질문은 첫 잠금 해제 때 표시하고 폴링도 쉰다.
        let consoleSession = CGSessionCopyCurrentDictionary() as? [String: Any]
        if consoleSession?["CGSSessionScreenIsLocked"] as? Bool == true {
            isScreenLocked = true
            services.claude.screenLocked()
            syncScreenPower()
        }
    }

    private func syncScreenPower() {
        guard let services else { return }
        let inactive = isScreenLocked || isScreenAsleep
        services.clipboardMonitor.setPaused(inactive)
        services.musicCoordinator.setPaused(inactive)
        services.systemMonitor.setScreenActive(!inactive)
        services.weatherService.setPaused(inactive)
        claudeWatcher?.setPaused(inactive)
        agentWatchers.values.forEach { $0.setPaused(inactive) }
    }

    private func applyClaude(_ services: Services) {
        syncHookListener(services)
        if services.settings.settings.claudeEnabled {
            claudeWatcher?.start()
            claudeWatcher?.setPaused(isScreenLocked || isScreenAsleep)
            if claudeTicker == nil { startClaudeTicker(services.claude) }
        } else {
            stopClaudeWatcher()
        }
    }

    private func startClaudeTicker(_ center: ClaudeCenter) {
        claudeTicker?.cancel()
        claudeTicker = Task {
            while !Task.isCancelled {
                // 승인 마감·끝남 유예가 있을 때만 1초 주기로 돌고, 평상시에는 15초마다 상태 만료를 정리한다.
                let interval = center.needsFastTick ? 1 : 15
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                center.tick()
            }
        }
    }

    private func restartClaudeTicker() {
        guard let services, services.settings.settings.claudeEnabled else { return }
        startClaudeTicker(services.claude)
    }

    private func applyAgent(_ brand: AgentBrand, _ services: Services) {
        syncHookListener(services)
        if services.settings.settings[agent: brand].enabled {
            agentWatchers[brand]?.start()
            agentWatchers[brand]?.setPaused(isScreenLocked || isScreenAsleep)
            if agentTickers[brand] == nil { startAgentTicker(services.agent(brand)) }
        } else {
            stopAgentWatcher(brand)
        }
    }

    private func startAgentTicker(_ center: GeminiCenter) {
        agentTickers[center.brand]?.cancel()
        agentTickers[center.brand] = Task {
            while !Task.isCancelled {
                // 승인 요청 마감이 있을 때만 1초 주기로 돌고, 평상시에는 15초마다 완료·오래됨 만료를 정리한다.
                let interval = center.needsFastTick ? 1 : 15
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                center.tick()
            }
        }
    }

    private func restartAgentTicker(_ brand: AgentBrand) {
        guard let services, services.settings.settings[agent: brand].enabled else { return }
        startAgentTicker(services.agent(brand))
    }

    private func stopClaudeWatcher() {
        claudeWatcher?.stop()
        claudeTicker?.cancel()
        claudeTicker = nil
    }

    private func stopAgentWatcher(_ brand: AgentBrand) {
        agentWatchers[brand]?.stop()
        agentTickers.removeValue(forKey: brand)?.cancel()
    }

    private func stopClaude() {
        claudeListener?.stop()
        stopClaudeWatcher()
        AgentBrand.allCases.forEach(stopAgentWatcher)
    }

    private func applyOCRHotkey(_ services: Services, retryFailed: Bool = false) {
        guard let screenOCR else { return }
        ocrHotkey.apply(services.settings.settings.ocrHotkey, retryFailed: retryFailed,
                        report: { services.eventLog.log("ocr", "hotkey", ["ok": $0 ? "yes" : "no"]) },
                        handler: { screenOCR.begin() })
    }

    private func applyNotchHotkey(_ services: Services, retryFailed: Bool = false) {
        notchHotkey.apply(services.settings.settings.notchHotkey, retryFailed: retryFailed,
                          report: { services.eventLog.log("notch", "hotkeyRegistered", ["ok": $0 ? "yes" : "no"]) },
                          handler: { [weak self] in self?.notch?.toggleByKeyboard() })
    }

    /// 빠른 선택 단축키(권한 없음)와 스니펫(기본 꺼짐)을 설정에 맞춰 켜고 끈다. 설정이 바뀌면 다시 맞춘다.
    private func setUpPickerAndSnippets(_ services: Services) {
        let picker = ClipboardPickerController(monitor: services.clipboardMonitor, settings: services.settings,
                                               eventLog: services.eventLog, permissions: services.permissions,
                                               progress: services.taskProgress)
        let expander = SnippetExpander(settings: services.settings, eventLog: services.eventLog,
                                       clipboard: services.clipboardMonitor)
        self.picker = picker
        self.expander = expander
        // 시작할 때 이미 켜져 있으면 권한 창 없이 시도만 한다. 요청 창·안내 창은 사용자가 켜거나 첫 스니펫을 더하는 순간에만 띄운다.
        snippetsWereActive = services.settings.settings.snippetsActive
        autoPasteWasEnabled = services.settings.settings.pickerAutoPaste
        applyPickerAndSnippets(services)
        observeContinuously({
            let s = services.settings.settings
            _ = (s.pickerHotkey, s.snippetsEnabled, s.snippets, s.pickerAutoPaste)
        }, onChange: { [weak self] in self?.applyPickerAndSnippets(services) })
    }

    private func applyPickerAndSnippets(_ services: Services, retryFailed: Bool = false) {
        guard let picker, let expander else { return }
        let s = services.settings.settings
        pickerHotkey.apply(s.pickerHotkey, retryFailed: retryFailed,
                           report: { services.eventLog.log("picker", "hotkey", ["ok": $0 ? "yes" : "no"]) },
                           handler: { picker.toggle() })
        if s.snippetsActive {
            if !expander.isRunning {
                if SnippetExpander.hasPermissions { expander.start() }
                else if !snippetsWereActive { requestPermissions([.inputMonitoring, .accessibility], for: String(localized: "텍스트 스니펫"), services) }
            }
        } else {
            expander.stop()
        }
        if s.pickerAutoPaste, !autoPasteWasEnabled { requestPermissions([.accessibility], for: String(localized: "고른 뒤 바로 붙여넣기"), services) }
        snippetsWereActive = s.snippetsActive
        autoPasteWasEnabled = s.pickerAutoPaste
    }

    /// 사용자가 기능을 켜는 순간 필요한 권한을 요청한다. 시스템 프롬프트와 앱 안내 창이 동시에 겹치지 않게 한 번에 하나씩 진행한다.
    private func requestPermissions(_ kinds: [PermissionKind], for feature: String, _ services: Services) {
        services.permissions.refresh()
        // 미결정 권한이 있으면 시스템 요청 창만 먼저 한 개 띄운다(나머지는 앱으로 돌아왔을 때 이어서 안내).
        if let firstPrompt = kinds.first(where: { services.permissions.state($0) == .notDetermined }) {
            _ = services.permissions.need(firstPrompt, trigger: .userAction)
            return
        }
        let guided = kinds.filter { services.permissions.need($0, trigger: .userAction) == .guide }
        guard let first = guided.first else { return }
        let order = guided.count > 1 ? String(localized: "\"설정 열기\"는 \(first.title) 화면부터 열고, 이 앱으로 돌아오면 다음 화면을 열지 묻습니다. ") : ""
        PermissionGuidance.show(
            title: String(localized: "\(feature)에 권한이 필요합니다"),
            text: String(localized: "시스템 설정 > 개인정보 보호 및 보안 > \(guided.map(\.title).joined(separator: "·"))에서 achird notch를 켜 주세요. ")
                + order + (guided.compactMap(\.switchHint).first.map { "\($0). " } ?? "") + String(localized: "켠 뒤 이 앱의 설정 창으로 돌아오면 다시 확인합니다. 적용되지 않으면 앱을 다시 실행하세요."),
            open: guided, center: services.permissions)
    }

    // 클립보드 저장이 큐에 남아 있으면 잠깐(최대 1초) 끝내고 종료한다.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let monitor = services?.clipboardMonitor, monitor.hasPendingWrites else { return .terminateNow }
        monitor.whenSettled(timeout: 1) { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    // 종료할 때 시스템 Now Playing 어댑터(perl 자식 프로세스)를 남기지 않는다. 잠자기 방지 assertion 도 놓는다
    // (프로세스가 끝나면 시스템도 풀지만 기다리지 않는다).
    func applicationWillTerminate(_ notification: Notification) {
        screenStateObservers.forEach { $0.center.removeObserver($0.token) }
        screenStateObservers = []
        faceTest?.close()
        services?.caffeinate.stop()
        services?.musicCoordinator.stop()
        services?.clipboardMonitor.stop()
        // 기다리던 승인 요청에는 결정 없음으로 답하고 닫는다.
        stopClaude()
        expander?.stop()
        pickerHotkey.unregister()
        ocrHotkey.unregister()
        notchHotkey.unregister()
        services?.audioEngine.tearDownForQuit()
    }

    // 시작할 때의 open-documents 이벤트는 applicationDidFinishLaunching보다 먼저 올 수 있다.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if let shelf { shelf.acceptFiles(files) } else { pendingShelfFiles.append(contentsOf: files) }
    }

    func connectShelfForFileOpening(_ shelf: ShelfWidget) {
        self.shelf = shelf
        shelf.acceptFiles(pendingShelfFiles)
        pendingShelfFiles.removeAll()
    }

    // 메뉴바 아이콘이 가려져 있으면 메뉴로 되돌릴 수 없으므로, 앱을 다시 열어도 숨긴 노치가 돌아온다.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if services?.settings.settings.presentationMode == true { services?.settings.settings.presentationMode = false }
        return false
    }
}
