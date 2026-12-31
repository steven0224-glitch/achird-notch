// Adapted from Lakr233/NotchDrop @e70b3d7 NotchDrop/NotchViewModel+Events.swift (MIT) — 단추를 누른 채면 햅틱 생략
import AchirdCore
import AppKit
import SwiftUI

/// 노치 패널·상태 기계·타이머·포인터 판정을 묶는다.
@MainActor
final class NotchController {
    /// 노치 우클릭 메뉴. 메뉴바 메뉴와 같은 구현을 쓴다(AppDelegate 가 연결).
    var contextMenuProvider: (@MainActor () -> NSMenu)?
    var timerMenuProvider: (@MainActor () -> NSMenu)?
    /// 거품 오른쪽 클릭 메뉴(종류, 펼치기, 숨기기).
    var bubbleMenuProvider: (@MainActor (ActivityKind, @escaping @MainActor () -> Void, @escaping @MainActor (BubbleHide) -> Void) -> NSMenu?)?
    /// 이름 캡슐의 ✕ 를 눌렀다: 이름이 보이는 세션(nil)이나 메뉴에서 고른 세션의 알림을 지운다.
    var onCloseWaiting: (@MainActor (SessionRow?) -> Void)?
    /// 드롭 존에 놓인 항목을 받는다(AppDelegate 가 선반에 연결).
    var onDrop: (@MainActor (NSPasteboard) -> Void)?
    /// Claude 페이지가 펼친 노치의 지금 페이지가 됐다(true)·아니게 됐다(false). 바뀔 때만(R19: 카드 무장은 이때부터 잰다).
    var onClaudePageShownChanged: (@MainActor (Bool) -> Void)?
    var onClaudeWaitList: (@MainActor () -> Void)?
    var onClaudeReplyEscape: (@MainActor () -> Bool)?
    /// 접힌 날개를 눌렀다(펼치기 직전).
    var onWingClicked: (@MainActor (ActivityKind) -> Void)?

    private let services: Services
    private let model: NotchViewModel
    private let panel = NotchPanel()
    private let contentView: NotchContentView
    private var machine = NotchMachine()
    private var widgets: [any NotchWidget] = []
    private var sources: [any ActivitySource] = []
    private var runningWidgets: [any NotchWidget] = []

    /// 상태 기계 타이머는 한 칸만 둔다. 새 타이머는 기존 것을 대체한다.
    private var pendingTimer: Task<Void, Never>?
    private var activityExpiry: Task<Void, Never>?
    private var dropWatchdog: Task<Void, Never>?
    private var relayoutDelay: Task<Void, Never>?
    private var menuRead: Task<Void, Never>?
    private var pageDragWatchdog: Task<Void, Never>?
    /// 붙잡기마다 끝 알림을 놓쳐도 풀어 주는 상한 타이머(`NotchHold.safetyLimit`).
    private var holdLimits: [NotchHold: Task<Void, Never>] = [:]

    private var monitors: [Any] = []
    /// 포인터 이동만 받는 감시. 멀리 있을 때 잠깐씩 뗀다(`restPointerIfFar`).
    private var pointerMonitor: Any?
    private var pointerRest: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var pointerInside = false
    /// 페이지를 넘긴 직후 포인터가 새(더 작은) 모양 밖에 남아도 접히지 않게 붙잡는다. 마지막으로 본 페이지·끌기 여부로 넘김을 알아챈다.
    private var pageHold = PageTurnHold()
    private var heldPage: Int?
    private var tabEcho = TabEcho()
    private var wasPageDragging = false
    private var collapsedAt: TimeInterval = -.infinity
    /// 마지막으로 보던 페이지의 첫 위젯. 페이지를 다시 나눠도 찾을 수 있게 번호 대신 위젯으로 적는다. 저장하지 않는다.
    private var lastWidget: WidgetID?
    private var wheel = WheelPager()
    /// 다른 앱 창을 끌고 노치에 들어온 포인터는 hover 진입으로 보내지 않는다.
    private var windowDrag = WindowDragGate()
    private var haptics = HapticThrottle()
    /// 펼친 동안 떠 있던 곡 변경 띠는 접힌 뒤에도 띄우지 않는다.
    private var peekGate = PeekGate()
    /// 위성 거품 도움말: 포인터가 거품 위에 머문 시간을 재고, 뜰 시각에 타이머로 다시 본다.
    private var tooltip = SatelliteTooltip()
    private var tooltipTimer: Task<Void, Never>?
    /// 도움말이 마지막으로 떠 있던 때.
    private var tooltipShownAt: TimeInterval = -.infinity
    /// Esc 로 닫은 직후 같은 자리에 남아 있는 포인터가 목록을 다시 열지 않도록 한다.
    private var lastOpenedWaitLabel: CGRect?
    private var isHidden = false
    private var tourStep: Task<Void, Never>?
    /// 둘러보기를 끝내거나 건너뛰었다.
    var onTourEnded: (@MainActor () -> Void)?
    /// 드롭 존·숨김 동안 온 Claude 펼침 요청. 끌기가 끝나거나 다시 보일 때 요청이 아직 기다리면 펼친다.
    private var claudeExpandDeferred = false
    /// Claude 대기열에 답을 기다리는 요청이 있다(AppDelegate 가 알린다). 붙잡기는 그 카드가 보일 때만 건다.
    private var claudePending = false
    /// 접혀 있던 노치를 요청이 스스로 펼쳤다(사용자가 펼친 노치는 클릭 모드에서 대신 접지 않는다).
    private var claudeAutoOpened = false
    private var claudeExpandGate = AutoExpandGate()
    /// 마지막으로 알린 "Claude 페이지가 지금 페이지" 값.
    private var claudePageShown = false
    /// 다른 것에 답하는 동안 온 요청(`isAnswering`).
    private var heldRequests: Set<ActivityKind> = []
    /// 채팅 화면에 먼저 넘긴 Esc 의 시각.
    private var chatEscape: TimeInterval?
    private struct AgentPage { var expandDeferred = false, pending = false, autoOpened = false, shown = false }
    private var agentPages = Dictionary(uniqueKeysWithValues: AgentBrand.allCases.map { ($0, AgentPage()) })
    /// 지연 반영(`asyncAfter`)이 그사이 바뀐 상태나 새 열기를 덮지 않게 전이마다 올린다.
    private var stateGeneration = 0
    /// 드롭 존 글자·빈 안내 글자 크기(고정 문구라 시작할 때 한 번 잰다).
    private let dropLabelSize = DropZoneView.Label.size()
    private let emptyLabelSize = ExpandedPagerView.EmptyLabel.size()

    /// 화면 좌표(원점 좌하단).
    private var notchRect = CGRect(origin: .zero, size: NotchGeometry.fallbackSize)
    private var screenFrame = CGRect.zero

    init(services: Services) {
        self.services = services
        let model = NotchViewModel()
        self.model = model
        let hosting = NotchHostingView(rootView: NotchRootView(model: model))
        hosting.sizingOptions = []
        contentView = NotchContentView(hosting: hosting)
        panel.contentView = contentView
        panel.onUnusedEscape = { [weak self] in self?.handleEscape() }
        contentView.onPointerMoved = { [weak self] in self?.updatePointer() }
        contentView.onDrag = { [weak self] phase in self?.handleDrag(phase) }
        contentView.onDrop = { [weak self] pasteboard in self?.onDrop?(pasteboard) }
        model.togglePin = { [weak self] in self?.send(.pinToggled) }
        model.openFromAccessibility = { [weak self] in self?.open($0) }
        model.hideFromAccessibility = { [weak self] in self?.hideBubble($0, .hour) }
        model.closeFromAccessibility = { [weak self] in self?.onCloseWaiting?(nil) }
        model.openTimerMenu = { [weak self] in self?.showTimerMenu() }
        model.openWaitingSessions = { [weak self] in self?.openWaitingFromHeader() }
        for brand in AgentBrand.allCases { services.agent(brand).onAnswered = { [weak self] denied in self?.answered(denied: denied) } }

        applySettings()
        observeContinuously({ [weak self] in _ = self?.services.settings.settings },
                            onChange: { [weak self] in self?.applySettings() })
        observeContinuously({ [weak self] in
            _ = self?.services.claude.memoryBankWorking
            _ = self?.services.gemini.pending.count
            _ = self?.services.gpt.pending.count
        }, onChange: { [weak self] in self?.refreshActivity() })
        // 점 클릭·끌기로 페이지가 바뀌거나 날개 폭이 바뀌면 보이는 모양이 달라지므로 클릭 통과를 다시 판정한다.
        observeContinuously({ [weak self] in
            _ = self?.model.page
            _ = self?.model.pageDrag
            _ = self?.model.wingWidths
            _ = self?.services.claude.displayedRequest?.id
            _ = self?.services.gemini.displayedRequest?.id
            _ = self?.services.gpt.displayedRequest?.id
        }, onChange: { [weak self] in
            guard let self else { return }
            if self.model.pageDrag != nil { self.startPageDragWatchdog() }
            self.syncRunningWidgets()
            self.syncClaudePage()
            self.syncAgentPages()
            self.updatePointer()
        })
        // 펼친 동안 보이는 내용이 늘면(곡 시작·날씨 도착·항목 추가) 카드와 페이지를 키운다. 줄어드는 것은 다음 펼침에서.
        observeContinuously({ [weak self] in self?.model.widgets.values.forEach { _ = $0.preferredHeight } },
                            onChange: { [weak self] in
            guard let self, self.machine.state.isExpanded else { return }
            self.fitPages(growOnly: true)
        })

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        })
        // 잠자기·사용자 전환 뒤에는 화면 구성 알림 없이 자리가 어긋날 수 있다. 알림이 몇 개씩 겹쳐 와 모아서 부른다.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.relayoutSoon() }
            })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                           object: nil, queue: .main) { [weak self] note in
            let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                self?.readFrontMenu()
                self?.expandDeferredClaudeRequest(leftFor: app)
            }
        })
        observers.append(nc.addObserver(forName: .achirdActivitiesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshActivity() }
        })
        // 이 앱의 메뉴(노치 우클릭·선반 항목 메뉴)가 떠 있는 동안 펼친 노치를 접지 않는다.
        // 메뉴 추적 중에 포인터 이탈이 들어오는지는 실기 확인 전이라, 들어와도 접히지 않게 붙잡아 둔다.
        observers.append(nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setHold(.menu, true) }
        })
        observers.append(nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setHold(.menu, false) }
        })
        // 실행 직후(실측: idle 인데 키 창이 됨)나 상태를 바꾸지 않은 클릭으로 접힌 채 키 창이 되면 키 입력을 원래 앱에 돌려준다.
        observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: panel,
                                        queue: .main) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.machine.state.isLarge else { return }
                self.returnKeyFocus()
            }
        })
        if !isHidden { show() }
    }

    // MARK: - 공개 API

    func register(widget: any NotchWidget) {
        widgets.append(widget)
        rebuildPages()
    }

    func register(activitySource: any ActivitySource) {
        sources.append(activitySource)
        refreshActivity()
    }

    /// 노치 위에 뜬 창(메뉴·Quick Look·AirDrop) 동안 펼친 노치를 붙잡거나 놓는다.
    /// 끝 알림을 놓쳐도 노치가 영영 열린 채 남지 않게 `safetyLimit` 뒤 스스로 놓는다(다시 붙잡으면 새로 잰다).
    func setHold(_ hold: NotchHold, _ active: Bool) {
        holdLimits.removeValue(forKey: hold)?.cancel()
        send(active ? .holdBegan(hold) : .holdEnded(hold))
        guard active else { return openHeldRequest(after: hold) }
        holdLimits[hold] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(hold.safetyLimit))
            guard !Task.isCancelled else { return }
            self?.setHold(hold, false)
        }
    }

    /// Claude 대기열이 찼다(true)·비었다(false). 붙잡기는 카드가 보이는 동안만 건다(§5.5.1).
    /// 다른 곳(데스크탑)에서 답해 비었으면 접기 지연도 기다리지 않는다. 포인터가 노치 위면 읽는 중이니 둔다.
    func setClaudePending(_ pending: Bool) {
        claudePending = pending
        if !pending { claudeExpandGate.cleared() }
        syncClaudePage()
        if !pending, !pointerInside, claudeAutoOpened || machine.trigger == .hover { collapseAfterClaudeAnswers() }
    }

    /// 답이 난 순간 테두리를 한 번 켠다. 데스크탑에서 거절한 것은 구분할 수 없어 "처리됨"(민트)으로 보인다.
    func answered(denied: Bool) {
        guard machine.state.isExpanded else { return }
        model.pulse.fire(.flash(denied ? .white : .mint))
    }

    /// 타이머가 끝났다: 접혀 있어도 테두리를 세 번 켠다(글자는 작업 진행 날개가 보인다).
    func timerFinished() {
        Task { [weak self] in
            for _ in 0 ..< 3 {
                self?.model.pulse.fire(.flash(.white))
                try? await Task.sleep(for: .milliseconds(650))
            }
        }
    }

    /// 포인터 자리에 타이머 시간 메뉴를 띄운다. 메뉴가 닫힐 때까지 돌아오지 않으므로 누름 처리를 먼저 끝낸다.
    private func showTimerMenu() {
        // 메인 큐 블록 안에서 메뉴를 띄우면 닫힐 때까지 메인 큐가 멈춰 Claude 승인 요청도 받지 못한다.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                _ = self?.timerMenuProvider?().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
        }
    }

    func setAgentPending(_ brand: AgentBrand, _ pending: Bool) {
        agentPages[brand]?.pending = pending
        syncAgentPages()
        guard !pending, !pointerInside, agentPages[brand]?.autoOpened == true || machine.trigger == .hover, services.agent(brand).pending.isEmpty else { return }
        collapseAfterAnswers(on: brand.widget)
    }

    func agentRequestArrived(_ brand: AgentBrand) {
        endTour(finished: false)
        agentPages[brand]?.pending = true
        let s = services.settings.settings[agent: brand]
        if s.enabled, s.autoExpand {
            if isAnswering(besides: brand.approvalHold) { heldRequests.insert(brand.activity) } else { openAgentPage(brand, auto: true) }
        }
        syncAgentPages()
        if machine.holds.contains(brand.approvalHold) { setHold(brand.approvalHold, true) }
    }

    /// 답장을 쓰거나 가사를 읽거나 다른 AI 의 승인 카드를 보는 중이다. 새 요청이 와도 페이지를 옮기지 않고, 답하고 나면 연다(`openHeldRequest`).
    private func isAnswering(besides own: NotchHold? = nil) -> Bool {
        machine.holds.contains { $0 != own && [.chat, .claudeReply, .lyrics, .claudeApproval, .geminiApproval, .gptApproval].contains($0) }
    }

    /// 하던 답을 마쳤다. 그사이 온 요청이 아직 기다리면 하나를 연다. 사용자가 노치를 접었으면 거품에 맡긴다.
    private func openHeldRequest(after hold: NotchHold) {
        guard !heldRequests.isEmpty, !isAnswering() else { return }
        // 답하지 않고 다른 페이지로 넘긴 것이면 사용자가 고른 페이지에 둔다.
        let left = switch hold {
        case .claudeApproval: claudePending
        case .geminiApproval: agentPages[.gemini]?.pending == true
        case .gptApproval: agentPages[.gpt]?.pending == true
        default: model.pageDrag != nil
        }
        guard !left else { return }
        guard machine.state.isExpanded else { return heldRequests.removeAll() }
        if heldRequests.remove(.claude) != nil, claudePending {
            if hold == .chat { services.claude.selectRequest(services.claude.pending.first?.id) } // 쓰는 동안 물러나 있던 카드.
            autoOpenClaudePage()
            return syncClaudePage()
        }
        for brand in AgentBrand.allCases where heldRequests.remove(brand.activity) != nil && agentPages[brand]?.pending == true {
            if hold == .chat { services.agent(brand).selectRequest(services.agent(brand).pending.first?.id) }
            openAgentPage(brand, auto: true)
            return syncAgentPages()
        }
    }

    private func openAgentPage(_ brand: AgentBrand, auto: Bool = false) {
        guard machine.state != .dropZone, !isHidden else {
            agentPages[brand]?.expandDeferred = true
            return
        }
        if auto, !machine.state.isExpanded { agentPages[brand]?.autoOpened = true }
        machine.pageShown(model.page)
        send(.expandRequested(brand.activity))
        if !pointerInside { send(.pointerExited) }
    }

    /// 드롭 존·숨김 때문에 미룬 펼침. 아직 답을 기다리는 AI 만 연다.
    private func openDeferredAgentPages() {
        for brand in AgentBrand.allCases where agentPages[brand]?.expandDeferred == true {
            agentPages[brand]?.expandDeferred = false
            if agentPages[brand]?.pending == true { openAgentPage(brand, auto: true) }
        }
    }

    func collapseAfterClaudeAnswers() {
        guard services.claude.pending.isEmpty, services.claude.waitingRows.isEmpty else { return }
        collapseAfterAnswers(on: .claude)
    }

    private func collapseAfterAnswers(on widget: WidgetID) {
        guard !isHidden, currentPageShows(widget, pages: model.pages, page: model.page, expanded: machine.state.isExpanded),
              model.pageDrag == nil, NSEvent.pressedMouseButtons == 0 else { return }
        send(.collapseRequested)
    }

    /// 새 승인·질문 요청이 왔다: 연동·자동 펼침이 켜져 있으면 Claude 페이지로 펼친다(R16). 카드가 보이는 중이면 붙잡기 안전 한도를
    /// 이 요청 기준으로 새로 잰다. 자동 펼침이 꺼져 있고 다른 페이지에 펼쳐 있거나 접혀 있으면 붙잡지 않는다.
    func claudeRequestArrived() {
        endTour(finished: false) // 안내 카드가 승인 카드를 가리지 않게.
        claudePending = true
        // 이미 펼쳐 둔 노치는 Claude 앱이 앞이어도 그 카드로 옮긴다.
        if claudeExpandGate.arrived(front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) || machine.state.isExpanded {
            autoOpenClaudePage()
        }
        syncClaudePage()
        if machine.holds.contains(.claudeApproval) { setHold(.claudeApproval, true) }
    }

    /// Claude 앱을 보느라 미룬 요청이 아직 답을 기다리면 다른 앱으로 옮긴 지금 펼친다.
    private func expandDeferredClaudeRequest(leftFor app: String?) {
        guard claudeExpandGate.activated(app), claudePending else { return }
        autoOpenClaudePage()
        syncClaudePage()
    }

    private func autoOpenClaudePage() {
        let s = services.settings.settings
        guard s.claudeEnabled, s.claudeAutoExpand else { return }
        if isAnswering(besides: .claudeApproval) {
            heldRequests.insert(.claude)
            return
        }
        if !machine.state.isExpanded { claudeAutoOpened = true }
        openClaudePage()
    }

    /// 펼침 방식과 상관없이 Claude 페이지로 펼친다(자동 펼침·거품 클릭). 드롭 존·숨김이면 끝날 때까지 미룬다.
    private func openClaudePage() {
        guard machine.state != .dropZone, !isHidden else {
            claudeExpandDeferred = true
            return
        }
        // 넘긴 페이지는 기계가 모른다. 이미 펼친 채면 지금 페이지에서 옮긴다.
        machine.pageShown(model.page)
        send(.expandRequested(.claude))
        // R15: 붙잡기 없이 펼쳤는데 포인터가 밖이면 hover 모드는 보통처럼 접기 타이머를 건다(이미 펼친 채였던 경우도).
        // 펼침 요청이 지운 타이머를 다시 거는 것이다. 붙잡기·클릭 모드는 상태 기계가 무시한다.
        if !pointerInside { send(.pointerExited) }
    }

    /// 세션 소식(위성·끝남 알림)을 눌러 펼치면 채팅을 고른 AI 도 작업 목록부터 보인다.
    private func showWork(_ id: WidgetID) { (model.widgets[id] as? any ChatHosting)?.chat.show(.work) }

    /// 거품(nil = 노치 몸통)을 눌렀다.
    private func open(_ bubble: SatelliteBubble?) {
        guard !machine.state.isLarge else { return }
        switch bubble?.kind {
        case .claude: showWork(.claude); openClaudePage()
        case .gemini: showWork(.gemini); openAgentPage(.gemini)
        case .gpt: showWork(.gpt); openAgentPage(.gpt)
        case .timer: showTimerMenu()
        case nil:
            switch machine.currentActivity == .taskProgress ? model.wingsActivity?.agent : nil {
            case .claude: showWork(.claude); return openClaudePage()
            case .gemini: showWork(.gemini); return openAgentPage(.gemini)
            case .gpt: showWork(.gpt); return openAgentPage(.gpt)
            default: break
            }
            if let kind = machine.currentActivity { onWingClicked?(kind) }
            send(.clicked)
        default: send(.clicked)
        }
    }

    /// 거품을 숨긴다. 답을 기다리는 동안에도 나오지 않는다(2026-12-30 사용자 선택). 메뉴의 "숨긴 위성 다시 보이기"나 설정의 스위치로 되돌린다.
    private func hideBubble(_ kind: ActivityKind, _ duration: BubbleHide) {
        services.settings.settings.hiddenBubbles[kind] = duration.end(from: .now)
        services.eventLog.log("notch", "bubbleHidden", ["kind": kind.rawValue])
        refreshActivity()
    }

    /// 단축키: 접힌 노치를 펼치고 키 입력을 받는다. 펼친 노치는 Esc 처럼 접는다. 앱은 앞으로 나오지 않는다(nonactivating 패널).
    func toggleByKeyboard() {
        guard !isHidden, machine.state != .dropZone else { return }
        if machine.state.isExpanded {
            handleEscape()
        } else {
            send(.clicked)
            setHold(.keyboard, true)
            panel.makeKey()
        }
        services.eventLog.log("notch", "hotkey", ["open": machine.state.isExpanded ? "yes" : "no"])
    }

    private func handleEscape() {
        if claudePageShown, onClaudeReplyEscape?() == true { return }
        send(.escapePressed)
    }

    private func openWaitingList(at p: CGPoint, index: Int) {
        guard let page = model.pages.firstIndex(where: { $0.contains(.claude) }) else { return }
        let label = satelliteRects[index]
        lastOpenedWaitLabel = label
        // 거품이 펼친 페이지보다 왼쪽에 있어도, 포인터를 목록으로 옮기는 동안 메뉴바 높이의 통로를 유지한다.
        let pageEdge = CGRect(x: pageRect(page).minX + 1, y: label.minY, width: 1, height: label.height)
        pageHold.turned(from: label, to: pageEdge, pointer: p, wasInside: true)
        showClaudeWaitingSessions()
    }

    private func showClaudeWaitingSessions() {
        guard !isHidden, machine.state != .dropZone, model.waitingSessionCount > 0,
              !services.claude.waitingRows.isEmpty, model.pages.contains(where: { $0.contains(.claude) }) else { return }
        onClaudeWaitList?()
        openClaudePage()
    }

    private func openWaitingFromHeader() {
        guard !isHidden, machine.state != .dropZone, model.waitingSessionCount > 0 else { return }
        if !services.claude.waitingRows.isEmpty, model.pages.contains(where: { $0.contains(.claude) }) {
            showClaudeWaitingSessions()
        } else if let brand = AgentBrand.allCases.first(where: { b in
            !services.agent(b).pending.isEmpty && model.pages.contains { $0.contains(b.widget) }
        }), let request = services.agent(brand).displayedRequest ?? services.agent(brand).pending.first {
            services.agent(brand).selectRequest(request.id)
            openAgentPage(brand)
        }
    }

    private func syncVisibility() {
        let hidden = services.settings.settings.presentationMode
        guard hidden != isHidden else { return }
        if hidden {
            // 드롭 존을 먼저 끝낸다. 고정한 노치는 드롭 존에서 펼침으로 돌아오므로 그다음 Esc 가 접으며 핀을 푼다.
            if machine.state == .dropZone { send(.fileDragExited) }
            if machine.state.isExpanded { send(.escapePressed) }
            isHidden = true
            removeMonitors()
            cancelTimer()
            if pointerInside {
                pointerInside = false
                send(.pointerExited)
                syncWarm()
            }
            updateTooltip(over: nil)
            panel.orderOut(nil)
        } else {
            isHidden = false
            show()
            if claudeExpandDeferred {
                claudeExpandDeferred = false
                if claudePending { openClaudePage() }
            }
            openDeferredAgentPages()
        }
    }

    // MARK: - 둘러보기

    /// 노치를 펼쳐 둘러보기를 시작한다. 끝내거나 건너뛸 때까지 바깥을 눌러도 접히지 않는다(Esc 로 접으면 다시 펼칠 때 이어진다).
    func startTour() {
        guard !isHidden, machine.state != .dropZone, model.guide == nil else { return }
        let guide = TourGuide(tour: Tour(canTurn: model.pages.count > 1, canDrop: acceptsDrops), store: services.settings)
        guide.next = { [weak self] in self?.advanceTour() }
        guide.back = { [weak self] in self?.goBackInTour() }
        guide.skip = { [weak self] in self?.endTour(finished: false) }
        model.guide = guide
        updatePanelFrame()
        setHold(.tour, true)
        machine.pageShown(model.page)
        send(.expandRequested(nil))
        fitPages(growOnly: true)
        updatePointer()
        if pointerInside { tourDid(.open) }
        services.eventLog.log("tour", "start")
    }

    /// 지금 단계를 해냈으면 체크를 보이고 다음으로 넘어간다.
    private func tourDid(_ action: TourStep) {
        guard let guide = model.guide, guide.tour.did(action) else { return }
        haptic(.levelChange)
        guard !guide.tour.isReviewing else { return }
        tourStep = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.advanceTour()
        }
    }

    private func advanceTour() {
        tourStep?.cancel()
        guard let guide = model.guide else { return }
        guard guide.tour.advance() else { return endTour(finished: true) }
        showTourStep(guide)
    }

    private func goBackInTour() {
        tourStep?.cancel()
        guard let guide = model.guide else { return }
        guide.tour.goBack()
        showTourStep(guide)
    }

    private func showTourStep(_ guide: TourGuide) {
        // 놓은 파일이 바로 보이게 선반 페이지에서 기다린다. 드롭 존이 끝나면 보던 페이지로 돌아온다.
        if guide.tour.step == .drop, let shelf = model.pages.firstIndex(where: { $0.contains(.shelf) }) { model.selectTab(shelf) }
        fitPages(growOnly: true)
        updatePointer()
    }

    private func endTour(finished: Bool) {
        tourStep?.cancel()
        guard model.guide != nil else { return }
        services.eventLog.log("tour", finished ? "finish" : "skip")
        withAnimation(NotchMotion.reducedFade) { model.guide = nil }
        fitPages(growOnly: true)
        updatePointer()
        setHold(.tour, false)
        onTourEnded?()
    }

    /// 탭 줄 자리를 구하는 몸통. 둘러보기 카드는 탭 줄보다 아래에 있다.
    private func tabsRect(_ page: Int) -> CGRect {
        let r = pageRect(page), below = model.tourHeight
        return CGRect(x: r.minX, y: r.minY + below, width: r.width, height: max(0, r.height - below))
    }

    // MARK: - 설정·기하

    private func applySettings() {
        let s = services.settings.settings
        syncVisibility()
        machine.trigger = s.expandTrigger
        syncMachineFlags()
        model.showOutline = s.showWindowOutline
        model.glass = s.notchMaterial == .glass && NotchGlass.isSupported
        panel.sharingType = s.hideFromCapture ? .none : .readOnly
        relayout() // 페이지도 다시 나눈다(가용 폭이 화면에 따라 달라짐).
        refreshActivity()
    }

    private func targetScreen() -> NSScreen? {
        // .main = 메뉴바가 있는 화면(screens.first). NSScreen.main 은 키 창이 있는 화면이라 쓰지 않는다.
        if services.settings.settings.displayPreference == .builtIn,
           let builtIn = NSScreen.screens.first(where: { CGDisplayIsBuiltin($0.displayID) != 0 }) {
            return builtIn
        }
        return NSScreen.screens.first
    }

    /// 화면·노치 크기를 다시 재고 페이지·패널을 다시 맞춘다. 메뉴의 "노치 다시 그리기"도 이것을 부른다(잠자기·화면 변경 뒤 어긋남 복구).
    func relayout() {
        guard let screen = targetScreen() else { return }
        screenFrame = screen.frame
        notchRect = NotchGeometry.notchRect(screenFrame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
                                            leftAux: screen.auxiliaryTopLeftArea,
                                            rightAux: screen.auxiliaryTopRightArea).rect
        model.notchSize = notchRect.size
        model.dropZoneSize = NotchLayout.dropZoneSize(content: dropLabelSize, notch: notchRect.size,
                                                      maxWidth: NotchLayout.maxExpandedWidth(screenWidth: screenFrame.width))
        rebuildPages() // 패널 프레임·드롭 영역도 여기서 맞춘다.
        // 잠자기·화면 전환 뒤 패널이 뒤로 밀린 경우 앞으로 복구한다.
        if !isHidden { panel.orderFrontRegardless() }
        updatePointer()
        readFrontMenu()
    }

    /// 앞 앱의 메뉴가 노치 가까이 오면 바깥 거품을 숨기도록 메뉴 끝을 잰다. 손쉬운 사용 권한이 이미 있을 때만 하고 묻지 않는다.
    private func readFrontMenu() {
        menuRead?.cancel()
        guard !isHidden else { return }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let (middle, left) = (notchRect.midX, screenFrame.minX)
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? screenFrame.maxY
        let verticalSpan = NotchGeometry.menuBarAXVerticalSpan(screenFrame: screenFrame, primaryMaxY: primaryMaxY,
                                                               notchHeight: notchRect.height)
        menuRead = Task { [weak self] in
            // 막 켜진 앱은 메뉴를 조금 뒤에 채운다.
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            let edge = if let pid { await FrontMenu.rightEdge(pid: pid, in: left ... middle, verticalSpan: verticalSpan) } else { CGFloat?.none }
            guard let self, !Task.isCancelled else { return }
            let room = edge.map { middle - $0 }
            guard room != self.model.menuRoom else { return }
            self.model.menuRoom = room
            self.updateTooltip(over: nil)
            self.updatePointer()
        }
    }

    /// 0.5초 안에 겹친 요청을 한 번으로 모아 `relayout` 한다. 펼친 채면 `relayout` 이 페이지와 카드 크기를 지키므로(커지기만) 그대로 부른다.
    func relayoutSoon() {
        relayoutDelay?.cancel()
        relayoutDelay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.relayout()
        }
    }

    /// 패널은 나올 수 있는 가장 큰 모양(가장 큰 페이지·드롭 존·상한까지 찬 날개)과 드래그 감지 영역을 덮는 고정 크기.
    /// 상태·페이지·날개별 모양은 이 안에서 바뀐다. 몸통 밖으로 귀와 스프링 넘침·그림자 여유를 둔다(양옆 귀 + 여유, 아래 여유).
    private func updatePanelFrame() {
        let margin = NotchShapeGeometry.panelMargin
        let n = notchRect.size
        let wings = CGSize(width: n.width + 2 * NotchLayout.wingWidth(content: NotchLayout.wingMaxContentWidth),
                           height: NotchLayout.collapsedHeight(notch: n, activity: .musicPeek))
        // 위성 거품이 모두 가장 넓은 왼쪽 날개 옆에 서면 페이지(최대 640)보다 넓다.
        // 패널은 노치 가운데에 대칭이라 양쪽으로 잡는다. prehover(3.5)·나올 때 스프링 넘침은 아래 귀 + 여유가 덮는다.
        // 대기 거품은 지금 폭이 아니라 가장 넓은 폭으로 잡는다. 답하는 순간 거품이 사라지며 창이 줄면 닫히는 노치가 오른쪽으로 튄다(2026-12-28).
        let satellites = CGSize(width: 2 * SatelliteLayout.widestExtent(notch: n, waitingLabelWidth: WaitingSessionLabel.maxWidth + SatelliteLayout.closeWidth),
                                height: n.height)
        // 페이지 높이는 펼칠 때마다 내용에 맞춰 바뀌므로 가장 높은 카드(`WidgetHeights.tallest`)로 잡는다.
        // 둘러보기 카드는 넘기기·놓기 단계에서만 페이지 아래에 붙는다(둘의 높이는 같다).
        let tallestPage = CGSize(width: 0, height: NotchLayout.cardTop(n)
                                    + max(WidgetHeights.tallest, services.settings.settings.chatAgents.isEmpty ? 0 : WidgetHeights.chat)
                                    + NotchLayout.bottom(showsDots: model.pages.count > 1)
                                    + (model.guide == nil ? 0 : TourPanel.height(.turn) + NotchLayout.pagePadding))
        let large = (model.pageSizes + [model.dropZoneSize, tallestPage, satellites]).reduce(wings) {
            CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height))
        }
        let width = large.width + 2 * (NotchShapeGeometry.largeEarRadius + margin)
        let frame = CGRect(x: notchRect.midX - width / 2, y: notchRect.maxY - large.height - margin,
                           width: width, height: large.height + margin).union(dragZone)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        updateDropArea()
    }

    /// 화면 좌표의 펼친 페이지 몸통(끌기 보간 없이 그 페이지 크기).
    private func pageRect(_ page: Int) -> CGRect {
        let s = model.pageSizes.indices.contains(page) ? model.pageSizes[page] : .zero
        return CGRect(x: notchRect.midX - s.width / 2, y: notchRect.maxY - s.height, width: s.width, height: s.height)
    }

    /// 화면 좌표의 상태별 몸통(귀 제외). 그리는 모양과 같은 값(`model.metrics`)이라 줄어든 모양 밖은 아래 앱이 받는다.
    private func rect(for state: NotchState) -> CGRect {
        let m = model.metrics(for: state)
        return CGRect(x: notchRect.midX - m.left, y: notchRect.maxY - m.height, width: m.width, height: m.height)
    }

    /// 화면 좌표의 위성 거품. 그리는 자리와 같은 값(지금 몸통 왼쪽 끝)이고, 펼침·드롭 존에서는 숨기므로 없다.
    private var satelliteRects: [CGRect] {
        guard !machine.state.isLarge else { return [] }
        let satellites = model.satellites
        return SatelliteLayout.rects(widths: satellites.map(\.width), gaps: NotchViewModel.gaps(satellites),
                                     shapeLeft: model.metrics(for: machine.state).left, notchRect: notchRect)
    }

    /// 포인터 아래 거품 번호(`model.satellites` 순서). 클릭 통과·클릭·도움말이 같은 판정을 쓴다(넓히지 않는다).
    private func satelliteIndex(at p: CGPoint) -> Int? {
        SatelliteLayout.index(at: p, in: satelliteRects, inFront: model.satellites.map(\.needsAnswer))
    }

    private func onSatellite(_ p: CGPoint) -> Bool { satelliteIndex(at: p) != nil }

    /// 노치를 누른 자리인가: 지금 보이는 모양이나 위성 거품(거품은 노치의 일부로 친다).
    private func onNotch(_ p: CGPoint) -> Bool {
        hit(rect(for: machine.state), p) || onSatellite(p)
    }

    /// 파일 드래그를 감지하는 노치 주변 영역(가로 ±140, 아래로 +70).
    private var dragZone: CGRect {
        CGRect(x: notchRect.minX - 140, y: notchRect.minY - 70,
               width: notchRect.width + 280, height: notchRect.height + 70)
    }

    /// 드롭 존 모양이 감지 영역보다 작을 수 있어, 드롭 존에서는 감지 영역도 함께 받는다(들어오자마자 빠져나가 깜빡이지 않게).
    private var currentDropArea: CGRect {
        machine.state == .dropZone ? rect(for: .dropZone).union(dragZone) : dragZone
    }

    /// 받을 곳(선반)이나 파일 끌기 활동을 껐으면 드롭 존을 열지 않는다.
    private var acceptsDrops: Bool {
        let s = services.settings.settings
        return s.enabledActivities.contains(.fileDrag) && s.enabledWidgets.contains(.shelf)
    }

    private func updateDropArea() {
        guard acceptsDrops else { return contentView.dropArea = .zero }
        let r = currentDropArea
        contentView.dropArea = r.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
    }

    // MARK: - 위젯·액티비티

    private func rebuildPages() {
        let s = services.settings.settings
        var registered: [WidgetID: any NotchWidget] = [:]
        for w in widgets where registered[w.id] == nil { registered[w.id] = w }
        // 연동을 끈 AI 는 페이지도 숨긴다.
        let ids = s.widgetOrder.filter {
            s.enabledWidgets.contains($0) && registered[$0] != nil
                && ($0 != .claude || s.claudeEnabled)
                && ($0 != .gemini || s.geminiEnabled)
                && ($0 != .gpt || s.gptEnabled)
        }
        let pages = paginate(ids, widths: registered.mapValues { $0.preferredWidth },
                             available: NotchLayout.maxExpandedWidth(screenWidth: screenFrame.width)
                                - 2 * NotchLayout.pagePadding,
                             spacing: NotchLayout.widgetSpacing, groupByTask: s.keepsTaskPages)
        model.pages = pages
        model.widgets = registered
        model.page = min(model.page, max(pages.count - 1, 0))
        machine.initialPageProvider = { [weak self] kind in
            // 알림에 포인터를 대거나 누르면 그 알림의 페이지로 간다(끝남·한도 = 그 AI, 비·눈 = 날씨).
            if kind == .taskProgress, let wing = self?.model.wingsActivity {
                if let agent = wing.agent { return initialPage(for: agent, pages: pages) }
                if wing.id == "wet", let weather = pages.firstIndex(where: { $0.contains(.weather) }) { return weather }
            }
            return initialPage(for: kind, pages: pages)
        }
        machine.reopeningPageProvider = { [weak self] kind in
            guard let self, self.services.settings.settings.reopensLastPage else { return nil }
            return reopeningPage(last: self.lastWidget, activity: kind, pages: pages)
        }
        fitPages(growOnly: machine.state.isExpanded)
        updatePanelFrame()
        syncRunningWidgets()
        syncClaudePage()
        syncAgentPages()
    }

    /// 보이는 페이지의 위젯만 돌린다(`visibleWidgets`): 펼칠 때·페이지를 넘기거나 끌 때·페이지를 다시 나눌 때 맞추고, 접으면 모두 멈춘다.
    private func syncRunningWidgets() {
        let next = visibleWidgets(pages: model.pages, page: model.page, drag: model.pageDrag,
                                  expanded: machine.state.isExpanded).compactMap { model.widgets[$0] }
        for w in runningWidgets where !next.contains(where: { $0 === w }) { w.stop() }
        for w in next where !runningWidgets.contains(where: { $0 === w }) { w.start() }
        runningWidgets = next
    }

    /// Claude 페이지가 펼친 노치의 지금 페이지인지 보고 바뀌면 알린다(R19). 붙잡기는 답을 기다리는 요청이 있고
    /// 그 카드가 보일 때만 건다(§5.5.1): 다른 페이지에 펼친 노치는 붙잡지 않고, 페이지를 떠나면 놓는다.
    private func syncClaudePage() {
        let shown = !isHidden && currentPageShows(.claude, pages: model.pages, page: model.page, expanded: machine.state.isExpanded)
        if shown != claudePageShown {
            claudePageShown = shown
            onClaudePageShownChanged?(shown)
        }
        let hold = claudePending && shown && services.claude.displayedRequest != nil
        if hold != machine.holds.contains(.claudeApproval) { setHold(.claudeApproval, hold) }
    }

    private func syncAgentPages() {
        for brand in AgentBrand.allCases {
            let center = services.agent(brand)
            let shown = !isHidden && currentPageShows(brand.widget, pages: model.pages, page: model.page, expanded: machine.state.isExpanded)
            if shown != agentPages[brand]?.shown {
                agentPages[brand]?.shown = shown
                center.pageVisible = shown
            }
            let hold = agentPages[brand]?.pending == true && shown && center.displayedRequest != nil
            if hold != machine.holds.contains(brand.approvalHold) { setHold(brand.approvalHold, hold) }
        }
    }

    /// 사용자가 목록을 바꿔 내용이 줄었다. 포인터가 줄어든 카드 안에 넉넉히 남을 때만 바로 줄이고, 아니면 다음 펼침까지 둔다.
    func shrinkToContent() {
        guard machine.state.isExpanded, model.pageDrag == nil else { return }
        let (heights, sizes) = (model.cardHeights, model.pageSizes)
        fitPages(growOnly: false)
        if !pageRect(model.page).insetBy(dx: 12, dy: 12).contains(NSEvent.mouseLocation) {
            (model.cardHeights, model.pageSizes) = (heights, sizes)
        }
        updatePointer()
    }

    /// 카드 높이를 지금 보이는 내용으로 골라 페이지마다 몸통 크기를 맞춘다. 위젯이 없으면 안내 글자 한 장.
    /// `growOnly`(펼친 동안): 커진 카드만 받는다. 줄어든 모양 때문에 포인터가 밖으로 밀려 접히거나 클릭 통과가 흔들리지 않게.
    private func fitPages(growOnly: Bool) {
        let current = model.widgets.mapValues(\.preferredHeight)
        let heights = growOnly ? NotchLayout.grownHeights(current, keeping: model.cardHeights) : current
        let maxWidth = NotchLayout.maxExpandedWidth(screenWidth: screenFrame.width)
        let contents = model.pages.isEmpty ? [[emptyLabelSize]] : model.pages.map { page in
            page.compactMap { id in
                model.widgets[id].map { CGSize(width: $0.preferredWidth, height: heights[id] ?? 0) }
            }
        }
        var sizes = contents.map {
            NotchLayout.pageSize(widgets: $0, notch: notchRect.size, showsDots: model.pages.count > 1, maxWidth: maxWidth)
        }
        if let step = model.guide?.tour.step {
            let tabs = step != .open && model.pages.count > 1 ? NotchLayout.dotsHeight + NotchLayout.dotsBottomPadding : 0
            sizes = sizes.map {
                CGSize(width: step.coversPages ? TourPanel.width : max($0.width, TourPanel.width),
                       height: (step.coversPages ? NotchLayout.cardTop(notchRect.size) + tabs : $0.height) + model.tourHeight)
            }
        }
        // 같은 값을 다시 쓰면 관찰자가 깨어나므로 바뀐 때만 쓴다.
        if heights != model.cardHeights { model.cardHeights = heights }
        if sizes != model.pageSizes { model.pageSizes = sizes }
    }

    private func refreshActivity() {
        let s = services.settings.settings
        let showsClaude = s.claudeEnabled && s.enabledWidgets.contains(.claude)
        let agents = AgentBrand.allCases.filter { s[agent: $0].enabled && s.enabledWidgets.contains($0.widget) }.map(services.agent)
        let memoryBankWorking = showsClaude && services.claude.memoryBankWorking
        if model.memoryBankWorking != memoryBankWorking { model.memoryBankWorking = memoryBankWorking }
        let waitingCount = (showsClaude ? services.claude.waitingRows.count : 0)
            + agents.reduce(0) { $0 + $1.pending.count }
        if model.waitingSessionCount != waitingCount { model.waitingSessionCount = waitingCount }
        let flow = flowColors(claude: showsClaude, agents: agents)
        if model.flowColors != flow { model.flowColors = flow }
        if model.timer != services.timer.run {
            // 숨긴 것은 그때의 타이머다. 새로 켠 타이머는 보인다.
            if model.timer == nil, let end = s.hiddenBubbles[.timer], end != .distantFuture { services.settings.settings.hiddenBubbles[.timer] = nil }
            model.timer = services.timer.run
        }
        let now = Date()
        let all = sources.flatMap { src in src.activities.map { (activity: $0, source: src) } }
        let shown = peekGate.filter(all.map(\.activity), notchIsLarge: machine.state.isLarge)
        let display = selectDisplay(shown, priority: s.activityPriority, enabled: s.enabledActivities, now: now)
        let picked = display.wing
        let entry = picked.flatMap { p in all.first { $0.activity == p } }
        model.wings = entry.map { $0.source.makeWingsView(for: $0.activity) }
        if model.wingsActivity != picked { model.wingsActivity = picked }
        let bubbleKinds = model.satellites.map(\.kind)
        let bubbleWidths = model.satellites.map(\.width)
        var built = display.satellites.compactMap { a in
            all.first { $0.activity == a }?.source.makeSatelliteView(for: a)
        }
        // 함께 뜬 AI 는 나란히 세운다(페이지 순서가 뒤인 쪽이 노치에 가깝다). 원끼리는 살짝 겹친다(`SatelliteLayout.gaps`).
        let agentKinds = s.agentOrder.reversed().compactMap { ActivityKind(rawValue: $0.rawValue) }
        if let at = built.firstIndex(where: { agentKinds.contains($0.kind) }) {
            let group = agentKinds.compactMap { kind in built.first { $0.kind == kind } }
            built.removeAll { agentKinds.contains($0.kind) }
            built.insert(contentsOf: group, at: at)
        }
        for i in built.indices {
            switch built[i].kind {
            case .claude: built[i].needsAnswer = !services.claude.waitingRows.isEmpty
            case .gemini: built[i].needsAnswer = !services.gemini.pending.isEmpty
            case .gpt: built[i].needsAnswer = !services.gpt.pending.isEmpty
            default: break
            }
        }
        let hidden = services.settings.settings.hiddenBubbles.filter { $0.value > now }
        built.removeAll { hidden[$0.kind] != nil }
        for i in built.indices where built[i].closable { built[i].showsClose = model.allSatellites.contains { $0.kind == built[i].kind && $0.showsClose } }
        model.allSatellites = built

        // 만료로 선택이 바뀔 수 있으니 가장 이른 미래 만료 시각에 다시 고른다.
        activityExpiry?.cancel()
        if let next = (all.compactMap(\.activity.expiresAt) + hidden.values).filter({ $0 > now && $0 != .distantFuture }).min() {
            activityExpiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(next.timeIntervalSince(now) + 0.05))
                guard !Task.isCancelled else { return }
                self?.refreshActivity()
            }
        }
        if picked?.kind != machine.currentActivity { send(.activityChanged(picked?.kind)) }
        // 거품 수·순서·폭이 바뀌면 클릭 통과 경계와 포인터 아래 거품이 달라진다(날개 폭·상태 변화는 각자 다시 판정한다).
        if model.satellites.map(\.width) != bubbleWidths {
            updateTooltip(over: nil)
            updatePointer()
        } else if model.satellites.map(\.kind) != bubbleKinds { updatePointer() }
    }

    /// 테두리에 흐를 색: 일하는 쪽의 색. 여럿이 일하면 색이 섞이고, 아무도 일하지 않으면 재생 중인 앨범 색.
    private func flowColors(claude: Bool, agents: [GeminiCenter]) -> [Color] {
        var colors: [Color] = []
        if claude, services.claude.rows.contains(where: { $0.status == .working }) { colors.append(ClaudeBubbleView.orange) }
        colors += agents.filter { $0.bubble?.urgent == .working }.map(\.brand.accent)
        if colors.isEmpty, let song = services.musicCoordinator.current, song.isPlaying, !services.musicCoordinator.isStalled {
            colors.append(DecodedArtwork.tint(for: song.artworkData, luminance: ArtworkTint.barLuminance) ?? .white)
        }
        return colors
    }

    // MARK: - 상태 기계

    private func send(_ event: NotchEvent) {
        let before = machine.state
        let effects = machine.handle(event)
        // 포인터가 닿을 때 이미 고른 쪽을 연다(접히던 노치로 돌아왔으면 보던 쪽).
        if !before.isLarge, model.warm, event == .hoverDelayElapsed || event == .clicked { machine.pageShown(model.page) }
        let after = machine.state
        // 펼침에서 벗어나면(Esc·바깥 클릭·드롭 등) 남은 타이머가 다시 펼친 노치를 접지 못하게 지운다.
        if before.isExpanded && !after.isExpanded { cancelTimer() }
        perform(effects)
        if after != before { stateDidChange(from: before) }
        syncMachineFlags()
        // 펼치면(드롭 존 포함) 떠 있던 곡 변경 띠를 버린다. 접힐 때 남은 시간만큼 내려오지 않게 지금 다시 고른다.
        if after.isLarge && !before.isLarge { refreshActivity() }
    }

    /// 상태 기계의 핀·포인터 값을 뷰 모델로 옮긴다(핀 단추·그림자 진하기·prehover). 같은 값은 다시 쓰지 않는다.
    private func syncMachineFlags() {
        // 동작 줄이기에서는 모양을 부풀리지 않는다. 그리는 모양과 클릭 통과 판정이 같은 값을 쓰도록 여기서 정한다.
        let prehover = machine.showsPrehover && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if model.pinned != machine.pinned { model.pinned = machine.pinned }
        if model.hovering != machine.pointerInside { model.hovering = machine.pointerInside }
        if model.prehover != prehover { model.prehover = prehover }
    }

    /// 트랙패드를 한 번 톡 친다. 설정이 꺼졌거나 방금 쳤으면(`HapticThrottle`) 건너뛴다. 마우스에서는 아무 일도 없다.
    private func haptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard services.settings.settings.hapticsEnabled,
              haptics.allows(at: ProcessInfo.processInfo.systemUptime) else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .default)
    }

    private func perform(_ effects: [NotchEffect]) {
        let s = services.settings.settings
        for effect in effects {
            switch effect {
            case .startHoverTimer: schedule(.hoverDelayElapsed, after: s.hoverDelay)
            case .startCollapseTimer: schedule(.collapseDelayElapsed, after: s.collapseDelay)
            case .cancelTimers: cancelTimer()
            }
        }
    }

    private func schedule(_ event: NotchEvent, after seconds: Double) {
        pendingTimer?.cancel()
        pendingTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, seconds)))
            guard !Task.isCancelled, let self else { return }
            self.pendingTimer = nil
            self.send(event)
        }
    }

    private func cancelTimer() {
        pendingTimer?.cancel()
        pendingTimer = nil
    }

    private func presentState(opening: Bool) {
        model.state = machine.state
        if opening && machine.state.isExpanded { model.pulse.fire(.sweep) }
        syncWarm()
    }

    /// 포인터가 노치에 닿으면(펼치기 전 `hoverDelay` 동안) 보일 페이지를 미리 만들고, 접힌 채 떠나면 내린다.
    private func syncWarm() {
        let warm = pointerInside || machine.state.isLarge
        // 접히는 중(약 0.5초)에 돌아오면 보던 쪽을 그대로 둔다.
        if warm && !model.warm, ProcessInfo.processInfo.systemUptime - collapsedAt > 0.5 { model.page = machine.openingPage }
        if model.warm != warm { model.warm = warm }
    }

    /// 승인 카드 때문에 스스로 펼쳤다가 그 페이지에서 접히면 사용자가 고른 탭이 아니므로 기억하지 않는다.
    private func rememberPage() {
        guard model.pages.indices.contains(model.page) else { return }
        let shown = model.pages[model.page]
        let auto = claudeAutoOpened && shown.contains(.claude)
            || AgentBrand.allCases.contains { agentPages[$0]?.autoOpened == true && shown.contains($0.widget) }
        if !auto { lastWidget = shown.first }
    }

    private func stateDidChange(from before: NotchState) {
        stateGeneration &+= 1
        let generation = stateGeneration
        let after = machine.state
        if before.isExpanded && !after.isExpanded { rememberPage() }
        if before.isExpanded && !after.isLarge { collapsedAt = ProcessInfo.processInfo.systemUptime }
        // 펼칠 때 카드·페이지를 지금 내용에 맞춘다(펼친 동안은 커지기만). 상태와 같은 트랜잭션이라 열기 스프링이 새 크기로 간다.
        if after.isExpanded && !before.isExpanded { fitPages(growOnly: false) }
        // 전환 곡선(스프링·크로스페이드·동작 줄이기)은 뷰가 상태 변화를 보고 고른다(NotchRootView).
        if after.isLarge && !before.isLarge && !model.warm {
            // 포인터 없이 펼친다(승인 카드·단축키): 페이지를 만드는 한 턴을 먼저 보내고 스프링을 시작한다.
            // 메인 큐에 바로 넣으면 같은 턴에 그려지므로 타이머로 다음 턴을 잡는다.
            model.warm = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self] in
                guard let self, self.stateGeneration == generation else { return }
                self.presentState(opening: true)
            }
        } else {
            presentState(opening: !before.isLarge || !model.state.isLarge)
        }
        if !after.isLarge {
            claudeAutoOpened = false
            for brand in AgentBrand.allCases { agentPages[brand]?.autoOpened = false }
        }
        // 끄는 중 접히면(Esc 등) 끌기 끝 콜백이 오지 않을 수 있다. 다음 펼침이 밀린 채 열리지 않게 비운다.
        model.pageDrag = nil
        if after.isLarge {
            // 작은 상태에서 바로 펼침·드롭 존으로 갈 때는 이전 큰 내용이 비쳐 보이지 않게 크로스페이드하지 않는다.
            model.animatesDropZoneSwitch = before.isLarge
            model.showsDropZone = after == .dropZone
        }
        updateDropArea()

        if case .expanded(let page) = after {
            if before.isExpanded, page != model.page { wheel.consume() }
            model.page = page
        }
        // 클릭으로 펼치면 누름 자체가 느낌이라 건너뛴다(NotchDrop: 단추를 누른 채면 생략).
        if after.isExpanded && !before.isExpanded && NSEvent.pressedMouseButtons & 1 == 0 { haptic(.levelChange) }
        syncRunningWidgets()
        // 아래 포인터 이탈보다 먼저: AI 카드로 펼쳤으면 붙잡기가 이미 걸려 있어야 접기 타이머가 서지 않는다.
        syncClaudePage()
        syncAgentPages()

        if after == .dropZone {
            startDropWatchdog()
            haptic(.alignment)
        } else {
            dropWatchdog?.cancel()
            dropWatchdog = nil
        }
        // 감시·숨김 경로는 뷰를 거치지 않으므로 뷰의 드래그 상태도 비운다(뷰 경로에선 이미 비어 있어 무해).
        if before == .dropZone { contentView.resetDrag() }
        // 펼침·드롭 존에서 벗어나면(포인터 이탈·Esc·바깥 클릭·드롭) 키 입력을 원래 앱에 돌려준다.
        if before.isLarge && !after.isLarge { returnKeyFocus() }
        updatePointer()
        // 위성 거품처럼 hover 영역 밖에서 눌러 펼치면 위 판정이 이미 "밖"이라 이탈이 오지 않아 hover 모드에서 영영 안 접힌다.
        // 펼친 직후 포인터가 밖이면 이탈을 알린다(클릭 모드·핀·붙잡기는 상태 기계가 무시한다).
        if after.isExpanded && !before.isExpanded && !pointerInside { send(.pointerExited) }
        if before == .dropZone && after != .dropZone && claudeExpandDeferred {
            claudeExpandDeferred = false
            if claudePending { openClaudePage() }
        }
        if before == .dropZone && after != .dropZone { openDeferredAgentPages() }
    }

    /// 클릭으로 키 창이 된 패널이 접힌 뒤에도 키 입력을 가로채지 않게 키 상태를 내려놓는다.
    /// 실측(TextEdit): resignKey 와 orderOut+orderFront 는 입력이 원래 앱으로 돌아가고,
    /// 직전 앱 activate() 는 돌아가지 않는다. 깜빡임이 없는 resignKey 를 쓴다.
    private func returnKeyFocus() {
        guard panel.isKeyWindow else { return }
        panel.resignKey()
    }

    // MARK: - 드래그

    private func handleDrag(_ phase: DragPhase) {
        switch phase {
        case .entered:
            // 넘긴 페이지는 기계가 모르므로 알려 둔다. 고정한 노치가 드롭 존에서 돌아올 때 이 페이지로 펼친다.
            machine.pageShown(model.page)
            send(.fileDragEntered)
        case .exited: send(.fileDragExited)
        case .dropped:
            haptic(.levelChange)
            send(.fileDropped)
            tourDid(.drop)
        }
    }

    /// 페이지 끌기가 끝 콜백 없이 취소되면 `pageDrag` 가 남아 포인터가 늘 안으로 쳐진다(클릭 통과·이탈 접기가 멈춤).
    /// 버튼을 뗀 상태가 두 번 연속(0.5 초) 이어지면 비운다. 정상 종료는 그 전에 끌기 끝(onEnded)이 애니메이션과 함께 비운다.
    private func startPageDragWatchdog() {
        guard pageDragWatchdog == nil else { return }
        pageDragWatchdog = Task { [weak self] in
            var released = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.model.pageDrag != nil else { break }
                released = NSEvent.pressedMouseButtons & 1 == 0 ? released + 1 : 0
                if released >= 2 {
                    self.model.pageDrag = nil
                    self.updatePointer()
                    break
                }
            }
            self?.pageDragWatchdog = nil
        }
    }

    /// 드래그가 밖에서 끝나거나 취소돼 종료 콜백이 오지 않아도 드롭 존에 갇히지 않게 한다.
    private func startDropWatchdog() {
        dropWatchdog?.cancel()
        dropWatchdog = Task { [weak self] in
            var released = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled, self.machine.state == .dropZone else { return }
                // 버튼을 뗀 직후 오는 performDragOperation 을 앞지르지 않게 두 번 연속 확인.
                released = NSEvent.pressedMouseButtons & 1 == 0 ? released + 1 : 0
                if released >= 2 {
                    self.send(.fileDragExited)
                    return
                }
            }
        }
    }

    // MARK: - 포인터·이벤트

    private func show() {
        panel.orderFrontRegardless()
        installMonitors()
        updatePointer()
    }

    private func hit(_ r: CGRect, _ p: CGPoint) -> Bool {
        // 화면 맨 위 줄(y == maxY)도 포함.
        r.insetBy(dx: 0, dy: -1).contains(p)
    }

    /// 지금 보이는 모양(날개·페이지 크기 포함) 밖이면 클릭이 아래 앱으로 통과하게 한다. 드래그 중에는 드롭 영역도 받는다.
    /// 페이지를 끄는 동안은 포인터가 모양 밖으로 나가도 안으로 친다(끌기가 끊기거나 접히지 않게).
    /// 페이지를 넘긴 직후에는 `PageTurnHold` 가 옛·새 모양을 합친 영역까지 안으로 쳐서, 넘김만으로 접히지 않는다.
    private func updatePointer() {
        guard !isHidden else { return }
        let p = NSEvent.mouseLocation
        let dragging = NSEvent.pressedMouseButtons & 1 != 0
        // 접힌 상태에서 포인터가 패널 영역 아래면 모양·거품 계산을 건너뛰어 마우스 이동 부하를 줄인다.
        if !machine.state.isLarge, !pointerInside, !dragging, model.satelliteTooltip == nil, tooltipTimer == nil,
           lastOpenedWaitLabel == nil, heldPage == nil, !model.allSatellites.contains(where: \.showsClose), p.y < panel.frame.minY {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            return
        }
        if let lastOpenedWaitLabel, !lastOpenedWaitLabel.contains(p) { self.lastOpenedWaitLabel = nil }
        let shape = rect(for: machine.state).insetBy(dx: 0, dy: -1) // 화면 맨 위 줄(y == maxY)도 포함.
        let pageDragging = model.pageDrag != nil
        if machine.state.isExpanded {
            // 휠·점·끌기 중 어디서 넘겼든 여기서 알아챈다. 끌기를 놓은 것도(제자리 복귀 포함) 넘김으로 본다.
            if let held = heldPage, held != model.page || (wasPageDragging && !pageDragging) {
                if held != model.page {
                    haptic(.alignment)
                    tourDid(.turn)
                    tabEcho.turned(from: tabsRect(held), pointer: p, at: ProcessInfo.processInfo.systemUptime)
                }
                pageHold.turned(from: pageRect(held).insetBy(dx: 0, dy: -1), to: shape, pointer: p,
                                wasInside: pointerInside)
            }
            heldPage = model.page
        } else {
            pageHold.reset()
            heldPage = nil
        }
        wasPageDragging = pageDragging
        // 곡 변경 띠는 가만히 있는 포인터 위로 내려올 수 있어(탭 막대 등) hover 진입으로 치지 않는다. 띠를 누르면 펼친다.
        // 위성 거품도 같다: 클릭·도움말만 받고 hover 로 펼치지 않는다.
        let hoverShape = rect(for: machine.state.hoverShapeState).insetBy(dx: 0, dy: -1)
        let inside = pageDragging || pageHold.contains(p, shape: hoverShape)
        let hitSatellite = satelliteIndex(at: p)
        let ignores = !(inside || shape.contains(p) || hitSatellite != nil || (dragging && acceptsDrops && hit(currentDropArea, p)))
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
        let stateBefore = machine.state
        if inside != pointerInside {
            pointerInside = inside
            syncWarm()
            if !inside {
                send(.pointerExited)
            } else if windowDrag.allowsHoverEntry(buttonDown: dragging, dragCount: dragPasteboardCount) {
                send(.pointerEntered)
                tourDid(.open)
            }
        }
        // 위에서 보낸 사건이 상태를 바꿨을 수 있어 상태가 달라졌을 때만 거품을 다시 고른다(펼침·드롭 존이면 숨는다).
        let tooltipIndex = machine.state == stateBefore ? hitSatellite : satelliteIndex(at: p)
        syncClose(over: tooltipIndex.map { model.satellites[$0] }, dragging: dragging)
        // ✕ 위에서는 머물러도 대기 목록을 펼치지 않는다.
        updateTooltip(over: onClose(p) ? nil : tooltipIndex.map { model.satellites[$0].kind })
    }

    /// 포인터가 올라온 이름 캡슐에만 ✕ 를 내놓는다. 단추를 누른 채 들어온 포인터(끌기)에는 내놓지 않는다.
    private func syncClose(over bubble: SatelliteBubble?, dragging: Bool) {
        let kind = bubble.flatMap { $0.closable && (!dragging || $0.showsClose) ? $0.kind : nil }
        for i in model.allSatellites.indices where model.allSatellites[i].showsClose != (model.allSatellites[i].kind == kind) {
            model.allSatellites[i].showsClose.toggle()
        }
    }

    private func onClose(_ p: CGPoint) -> Bool {
        guard let i = satelliteIndex(at: p), model.satellites[i].showsClose else { return false }
        return p.x < satelliteRects[i].minX + SatelliteLayout.closeHitWidth
    }

    /// 포인터 아래 거품(nil = 없음)을 알린다. 다른 거품이 되면 앞 도움말을 바로 숨기고 머문 시간을 새로 잰다.
    private func updateTooltip(over kind: ActivityKind?) {
        let now = ProcessInfo.processInfo.systemUptime
        if model.satelliteTooltip != nil { tooltipShownAt = now }
        // 도움말을 보다가 옆 거품으로 옮기면 기다리지 않고 이어서 보인다(macOS 도움말과 같다).
        // 이름 캡슐은 머물면 노치가 펼쳐지므로 늘 처음부터 머물러야 한다.
        let opens = kind == .claude && model.satellites.contains { $0.kind == .claude && $0.waitingLabelWidth != nil }
        let follows = kind != nil && !opens && now - tooltipShownAt < 0.4
        guard tooltip.pointer(over: kind, at: follows ? now - SatelliteTooltip.dwell : now) else { return }
        tooltipTimer?.cancel()
        tooltipTimer = nil
        model.tooltipFollows = follows
        showTooltip()
    }

    /// 지금 보일 도움말을 모델에 옮긴다. 아직 머무는 중이면 뜰 시각에 다시 본다(포인터가 가만히 있으면 이동 이벤트가 오지 않는다).
    private func showTooltip() {
        let now = ProcessInfo.processInfo.systemUptime
        let shown = tooltip.shown(at: now)
        let point = NSEvent.mouseLocation
        if shown == .claude, lastOpenedWaitLabel == nil, NSEvent.pressedMouseButtons == 0,
           let index = satelliteIndex(at: point), model.satellites[index].waitingLabelWidth != nil {
            openWaitingList(at: point, index: index)
            return
        }
        if model.satelliteTooltip != shown {
            model.satelliteTooltip = shown
            if let shown { services.eventLog.log("notch", "tooltip", ["kind": shown.rawValue]) }
        }
        guard let wait = tooltip.untilShown(at: now) else { return }
        tooltipTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.tooltipTimer = nil
            self.showTooltip()
        }
    }

    /// 파일·항목 끌기 세션은 시작할 때 드래그 대지에 쓴다. 창 끌기는 쓰지 않는다(`WindowDragGate`).
    private var dragPasteboardCount: Int { NSPasteboard(name: .drag).changeCount }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp, .leftMouseDown, .rightMouseDown],
            handler: { [weak self] event in
                let type = event.type
                // 누른 자리는 이벤트 자신의 위치로 잰다(메인 스레드가 밀려 핸들러가 늦게 돌면 지금 커서는 이미 다른 자리다).
                // 창이 없는 이벤트(다른 앱으로 가는 이벤트)의 locationInWindow 는 화면 좌표(왼쪽 아래 원점)라 노치 모양(`rect(for:)`)과
                // 같은 기준이다. 창이 있으면 그 창 기준 좌표라 화면 좌표로 바꾼다.
                let location = event.locationInWindow
                MainActor.assumeIsolated {
                    self?.handleGlobal(type, at: event.window?.convertPoint(toScreen: location) ?? location)
                }
            }) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel],
            handler: { [weak self] event in
                let consumed = MainActor.assumeIsolated { self?.handleLocal(event) ?? false }
                return consumed ? nil : event
            }) {
            monitors.append(m)
        }
        watchPointer()
    }

    private func watchPointer() {
        guard pointerMonitor == nil else { return }
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updatePointer()
                self?.restPointerIfFar()
            }
        }
    }

    /// 접혀 있고 포인터가 노치에서 멀면 이동 감시를 떼었다가 곧 다시 붙인다. 붙일 때 지금 자리를 한 번 보므로, 쉬는 사이 멈춘 포인터도 놓치지 않는다.
    private func restPointerIfFar() {
        guard !machine.state.isLarge, !pointerInside, model.satelliteTooltip == nil, tooltipTimer == nil, let monitor = pointerMonitor,
              let wait = PointerRest.duration(from: NSEvent.mouseLocation, to: rect(for: machine.state).insetBy(dx: -Self.satelliteReach, dy: 0))
        else { return }
        NSEvent.removeMonitor(monitor)
        pointerMonitor = nil
        pointerRest = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.watchPointer()
            self.updatePointer()
        }
    }

    /// 노치 옆 위성 거품이 놓이는 폭(넉넉하게).
    private static let satelliteReach: CGFloat = 160

    /// 스크롤로 페이지 넘김(트랙패드 가로·세로, 마우스 휠). 한 동작(관성 포함)에 한 페이지(`WheelPager`).
    /// 포인터 아래 세로 목록이 그쪽으로 더 움직이면 목록이 먼저 받는다. 페이지 몫이면 이벤트를 삼킨다(true).
    private func handleScroll(_ event: NSEvent) -> Bool {
        guard machine.state.isExpanded, model.pages.count > 1 else { return false }
        let phase: WheelPager.Phase
        if !event.momentumPhase.isEmpty {
            phase = .momentum
        } else if event.phase.isEmpty {
            phase = .none
        } else if !event.phase.isDisjoint(with: [.began, .mayBegin]) {
            phase = .began
        } else if !event.phase.isDisjoint(with: [.ended, .cancelled]) {
            phase = .ended
        } else {
            phase = .changed
        }
        // scrollingDelta 는 시스템 "자연스러운 스크롤" 설정이 반영된 내용 이동 방향이다(음수 = 다음 페이지).
        switch wheel.feed(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                          phase: phase, time: event.timestamp, listCanScroll: listCanScroll(event)) {
        case .pass:
            return false
        case .hold:
            return true
        case .turn(let step):
            let target = adjacentPage(to: model.page, step: step, count: model.pages.count)
            model.turnPage(to: target, forward: step > 0)
            return true
        }
    }

    /// 포인터 아래 세로 목록(SwiftUI ScrollView 는 NSScrollView 로 그려진다)이 이 이벤트 방향으로 더 스크롤되는가.
    private func listCanScroll(_ event: NSEvent) -> Bool {
        guard event.scrollingDeltaY != 0, let hit = contentView.hitTest(event.locationInWindow) else { return false }
        // 채팅 화면은 끝에 닿아도 세로로는 페이지를 넘기지 않는다. 대화를 읽다 다른 탭으로 튀지 않게.
        if sequence(first: hit, next: \.superview).contains(where: { $0 is ChatWebView }) { return true }
        guard let scroll = (hit as? NSScrollView) ?? hit.enclosingScrollView, let document = scroll.documentView
        else { return false }
        return WheelPager.listCanScroll(visible: scroll.contentView.bounds, document: document.frame,
                                        flipped: document.isFlipped, deltaY: event.scrollingDeltaY)
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        pointerRest?.cancel()
        pointerRest = nil
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = nil
    }

    /// 다른 앱으로 가는 이벤트. 여기서 받는 클릭은 노치 바깥이다(패널이 아직 클릭 통과 상태일 때만 노치 위 누름도 온다).
    /// `location` = 이벤트가 일어난 화면 좌표(핸들러가 도는 순간의 커서가 아니다).
    private func handleGlobal(_ type: NSEvent.EventType, at location: CGPoint) {
        switch type {
        case .leftMouseDown, .rightMouseDown:
            // 커서를 옮긴 이동보다 누름이 먼저 오면 패널이 아직 통과 상태라 노치 위 누름도 여기로 온다. 노치 위 누름은 창 끌기가 아니다
            // (그렇게 기록하지 않으면 아래 갱신이 단추를 누른 채 안으로 쳐서 진입을 막고, 뗄 때 다시 묻지 않아 hover 펼침이 사라진다).
            if type == .leftMouseDown {
                windowDrag.pressed(inPanel: false, onNotch: onNotch(location), dragCount: dragPasteboardCount)
            }
            // 다음 누름부터는 노치가 받게 지금 맞춘다(누름을 먼저 기록해 둬야 창을 끌고 들어온 것을 hover 진입으로 치지 않는다).
            updatePointer()
            if machine.state.isExpanded, !onNotch(location) { send(.clickedOutside) }
        default:
            updatePointer()
        }
    }

    /// 패널로 온 이벤트. 소비했으면 true.
    private func handleLocal(_ event: NSEvent) -> Bool {
        // 설정 창처럼 이 앱의 다른 창에서 누른 것도 패널 밖 누름이다(그 창을 노치 쪽으로 끌 수 있다).
        if event.type == .leftMouseDown {
            windowDrag.pressed(inPanel: event.window === panel, dragCount: dragPasteboardCount)
        }
        guard event.window === panel else {
            // 전역 감시는 이 앱의 창을 누른 것을 받지 못한다. 노치 메뉴·팝오버는 붙잡기가 걸려 있어 접히지 않는다.
            if event.type == .leftMouseDown || event.type == .rightMouseDown, machine.state.isExpanded { send(.clickedOutside) }
            return false
        }
        // 위성 거품은 노치의 일부로 친다: 누르면 노치를 누른 것과 같다(지금 날개 활동의 페이지로 펼친다).
        // 카메라·마이크·잠자기 방지 거품은 맞는 위젯이 없어(`initialPage` 0) 거품마다 다른 페이지를 고를 근거가 없다.
        // Claude 거품만 Claude 페이지로 펼친다(자동 펼침 설정과 상관없이).
        let inside = onNotch(NSEvent.mouseLocation)
        switch event.type {
        case .keyDown where event.keyCode == 36 || event.keyCode == 76:
            panel.composingReturnTimestamp = (panel.firstResponder as? NSTextView)?.hasMarkedText() == true ? event.timestamp : nil
            return false
        case .keyDown where event.keyCode == 53: // Esc
            if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
            // 채팅 화면이 먼저 받는다(한글 조합 취소·대화 상자 닫기·답 멈추기). 화면이 쓰지 않은 키는 같은 시각으로 되돌아오고, 그때 접는다.
            // 화면이 Esc 를 써 버려도 1초 안에 한 번 더 누르면 접힌다.
            if panel.firstResponder is ChatWebView, !event.isARepeat, event.timestamp - (chatEscape ?? 0) > 1 {
                chatEscape = event.timestamp
                return false
            }
            handleEscape()
            return true
        case .keyDown where event.keyCode == 123 || event.keyCode == 124: // ← →
            guard machine.state.isExpanded, model.pages.count > 1, !(panel.firstResponder is NSTextView), !(panel.firstResponder is ChatWebView),
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return false }
            let step = event.keyCode == 124 ? 1 : -1
            model.turnPage(to: adjacentPage(to: model.page, step: step, count: model.pages.count), forward: step > 0)
            return true
        case .leftMouseDown:
            if machine.state.isExpanded,
               let tab = tabEcho.tab(at: NSEvent.mouseLocation, page: tabsRect(model.page), count: model.pages.count,
                                     now: ProcessInfo.processInfo.systemUptime) {
                if tab != model.page { model.selectTab(tab) }
                return true
            }
            if !inside {
                send(.clickedOutside)
            } else if !machine.state.isLarge {
                let point = NSEvent.mouseLocation
                if onClose(point) {
                    haptic(.alignment)
                    onCloseWaiting?(nil)
                    return true
                }
                // 기다리는 것이 승인·질문 하나뿐이면 목록을 거치지 않고 그 카드를 연다.
                if services.claude.waitingRows.count == 1, services.claude.pending.count == 1,
                   let index = satelliteIndex(at: point), model.satellites[index].kind == .claude {
                    services.claude.selectRequest(services.claude.pending[0].id)
                    openClaudePage()
                } else if let index = satelliteIndex(at: point), model.satellites[index].waitingLabelWidth != nil {
                    openWaitingList(at: point, index: index)
                } else {
                    open(satelliteIndex(at: point).map { model.satellites[$0] })
                }
            }
        case .scrollWheel:
            return handleScroll(event)
        case .rightMouseDown where inside:
            if !machine.state.isLarge, let index = satelliteIndex(at: NSEvent.mouseLocation) {
                let bubble = model.satellites[index]
                updateTooltip(over: nil)
                if let menu = bubbleMenuProvider?(bubble.kind, { [weak self] in self?.open(bubble) }, { [weak self] in self?.hideBubble(bubble.kind, $0) }) {
                    NSMenu.popUpContextMenu(menu, with: event, for: contentView)
                }
                return true
            }
            // 선반 항목이나 SwiftUI `contextMenu` 처럼 자기 메뉴가 있는 자리는 그 뷰가 메뉴를 띄운다.
            let hit = contentView.hitTest(event.locationInWindow)
            if sequence(first: hit, next: { $0?.superview }).prefix(while: { $0 != nil }).contains(where: { $0 is OwnsContextMenu }) || hit?.menu(for: event) != nil { return false }
            if let menu = contextMenuProvider?() {
                NSMenu.popUpContextMenu(menu, with: event, for: contentView)
                return true
            }
        default:
            updatePointer()
        }
        return false
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
