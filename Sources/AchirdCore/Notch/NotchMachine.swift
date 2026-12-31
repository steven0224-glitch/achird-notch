public enum NotchState: Equatable, Sendable {
    case idle, collapsed(ActivityKind), expanded(page: Int), dropZone
}

extension NotchState {
    public var isExpanded: Bool { if case .expanded = self { true } else { false } }
    public var isCollapsed: Bool { if case .collapsed = self { true } else { false } }
    /// 펼친 크기로 그리는 상태(펼침·드롭 존).
    public var isLarge: Bool { isExpanded || self == .dropZone }
    /// hover 진입을 재는 모양의 상태. 곡 변경 띠는 가만히 있는 포인터 위로 내려올 수 있어 띠를 뺀 음악 날개로 잰다
    /// (띠는 클릭을 받고, 누르면 펼친다).
    public var hoverShapeState: NotchState { self == .collapsed(.musicPeek) ? .collapsed(.music) : self }
}

public enum NotchEvent: Equatable, Sendable {
    case pointerEntered, pointerExited, clicked, clickedOutside, escapePressed
    case hoverDelayElapsed, collapseDelayElapsed
    /// 포인터가 위에 있어도 접을 수 있지만, 핀이나 다른 붙잡기는 존중한다.
    case collapseRequested
    case fileDragEntered, fileDragExited, fileDropped
    case activityChanged(ActivityKind?)
    /// 펼친 노치의 핀 단추를 눌렀다.
    case pinToggled
    /// 노치 위에 무언가 떠 있는 동안(메뉴 등) 펼친 노치를 붙잡는다.
    case holdBegan(NotchHold), holdEnded(NotchHold)
    /// 앱이 펼침을 요청한다(Claude 승인 카드·거품 클릭). 펼침 방식과 상관없이 그 종류의 페이지로 펼친다. 드롭 존에서는 버린다.
    case expandRequested(ActivityKind?)
}

/// 펼친 노치를 잠시 붙잡아 두는 이유. 이유마다 따로 켜고 끈다(같은 이유를 두 번 켜도 하나).
/// `quickLook` = 선반 항목 미리보기 창, `share` = 선반 항목 AirDrop 창, `claudeApproval` = 답을 기다리는 Claude 승인·질문 카드,
/// `chat` = 노치 안 채팅 웹 화면이 키 입력을 받는 동안, `tour` = 처음 켠 사람의 둘러보기, `keyboard` = 단축키로 펼침(포인터가 밖에 있어도 접지 않는다. 포인터가 들어오거나 바깥을 누르거나 접히면 저절로 풀린다).
public enum NotchHold: Hashable, Sendable {
    case menu, quickLook, share, lyrics, chat, claudeApproval, claudeReply, claudeAnswered, geminiApproval, gptApproval, keyboard, tour

    /// 끝 알림을 놓쳐 노치가 영영 열린 채 남지 않도록 컨트롤러가 이 시간(초) 뒤 스스로 푼다.
    /// AirDrop 창은 닫힘 알림이 확실하지 않아 짧게, 미리보기·메뉴는 읽는 동안 끊기지 않게 길게.
    /// Claude 승인은 자리를 비운 동안 카드가 화면을 가리지 않게 340초 뒤 접는다. 요청은 남아 거품을 누르면 다시 답할 수 있다(`HookInstaller.approvalWait`).
    public var safetyLimit: Double {
        switch self {
        case .share: 120
        case .geminiApproval, .gptApproval: 125
        case .claudeApproval: 340
        case .claudeAnswered: 5
        case .menu, .quickLook, .lyrics, .chat, .claudeReply, .keyboard, .tour: 1800
        }
    }
}

public enum NotchEffect: Equatable, Sendable { case startHoverTimer, startCollapseTimer, cancelTimers }

public struct NotchMachine {
    public var state: NotchState
    public var trigger: ExpandTrigger
    public var currentActivity: ActivityKind?
    public var initialPageProvider: (ActivityKind?) -> Int
    /// 마우스 올림·클릭·단축키로 펼칠 때 `initialPageProvider` 보다 먼저 묻는다(마지막으로 보던 페이지). `expandRequested` 는 정해진 페이지로 가므로 묻지 않는다.
    public var reopeningPageProvider: (ActivityKind?) -> Int? = { _ in nil }
    /// 핀 단추로 고정했다. 펼친 동안만 참이고(드롭 존을 거쳐도 남는다) 핀 단추·Esc·숨김(Esc)으로 풀린다. 저장하지 않는다.
    public private(set) var pinned = false
    /// 고정했거나 답을 기다리던(승인·질문 카드, 답장 칸) 노치가 드롭 존에 들어갈 때 보던 페이지. 드롭 존이 끝나면 이 페이지로 다시 펼친다.
    private var resumePage: Int?
    /// 지금 노치를 붙잡고 있는 이유들.
    public private(set) var holds: Set<NotchHold> = []
    /// 마지막으로 받은 포인터 진입·이탈. 창 끌기 게이트(`WindowDragGate`)가 막은 진입은 오지 않으므로 거짓으로 남는다.
    public private(set) var pointerInside = false

    public init(state: NotchState = .idle, trigger: ExpandTrigger = .hover,
                currentActivity: ActivityKind? = nil,
                initialPageProvider: @escaping (ActivityKind?) -> Int = { _ in 0 }) {
        self.state = state
        self.trigger = trigger
        self.currentActivity = currentActivity
        self.initialPageProvider = initialPageProvider
    }

    /// 포인터 이탈·접기 타이머·바깥 클릭으로는 접지 않는다. Esc·드롭 존은 그대로다.
    public var keepsOpen: Bool { pinned || !holds.isEmpty }
    /// 클릭 모드에서 포인터가 작은 노치 위에 있다(몸통이 살짝 부푼다). hover 모드는 곧 펼쳐져 보이지 않으므로 끈다.
    public var showsPrehover: Bool { trigger == .click && pointerInside && !state.isLarge }

    private var restState: NotchState { currentActivity.map(NotchState.collapsed) ?? .idle }
    /// 지금 펼치면 보일 페이지.
    public var openingPage: Int { reopeningPageProvider(currentActivity) ?? initialPageProvider(currentActivity) }
    private var expandedState: NotchState { .expanded(page: openingPage) }
    /// 고정이 풀렸을 때: hover 모드에서 포인터가 이미 밖이면 보통처럼 접기 타이머를 건다.
    private var releaseEffects: [NotchEffect] {
        trigger == .hover && !pointerInside && !keepsOpen ? [.startCollapseTimer] : []
    }

    /// 펼친 동안 지금 보이는 페이지를 알린다. 페이지는 컨트롤러가 넘기므로(휠·끌기·점) 상태의 페이지는 펼칠 때 값에 머문다.
    /// 전이가 아니라 기억만 바꾼다. 고정한 노치가 드롭 존에서 돌아올 때 이 페이지로 펼친다.
    public mutating func pageShown(_ page: Int) {
        if case .expanded = state { state = .expanded(page: page) }
    }

    public mutating func handle(_ e: NotchEvent) -> [NotchEffect] {
        if e == .pointerEntered { pointerInside = true } else if e == .pointerExited { pointerInside = false }
        let effects = transition(e)
        if !state.isLarge {
            pinned = false
            holds.remove(.keyboard)
        }
        return effects
    }

    private mutating func transition(_ e: NotchEvent) -> [NotchEffect] {
        let hover = trigger == .hover
        switch (state, e) {
        case (_, .fileDragEntered):
            if case .expanded(let page) = state,
               pinned || !holds.isDisjoint(with: [.chat, .claudeReply, .claudeApproval, .geminiApproval, .gptApproval, .tour]) { resumePage = page }
            state = .dropZone
            return [.cancelTimers]
        case (.dropZone, .fileDragExited), (.dropZone, .fileDropped):
            // 고정한 노치는 끌기가 지나가거나 파일을 놓아도 보던 페이지로 펼친 채 남는다(핀은 핀 단추·Esc 로만 풀린다).
            // 답을 기다리던 노치도 카드로 돌아온다. 그 사이 붙잡기가 풀렸고 포인터가 밖이면 보통처럼 접힌다.
            guard let page = resumePage else { state = restState; break }
            resumePage = nil
            state = .expanded(page: page)
            return releaseEffects
        case (.idle, .activityChanged(let k)), (.collapsed, .activityChanged(let k)):
            currentActivity = k
            state = restState
        case (_, .activityChanged(let k)):
            currentActivity = k
        case (.idle, .pointerEntered), (.collapsed, .pointerEntered):
            return hover ? [.startHoverTimer] : []
        // 전이표에 없는 행: 대기 중인 hover 타이머가 포인터 이탈 뒤 펼치지 않도록 취소.
        case (.idle, .pointerExited), (.collapsed, .pointerExited):
            return hover ? [.cancelTimers] : []
        case (.idle, .hoverDelayElapsed), (.collapsed, .hoverDelayElapsed):
            if hover { state = expandedState }
        case (.idle, .clicked), (.collapsed, .clicked):
            state = expandedState
        case (.idle, .expandRequested(let k)), (.collapsed, .expandRequested(let k)), (.expanded, .expandRequested(let k)):
            state = .expanded(page: initialPageProvider(k))
            return [.cancelTimers]
        case (.expanded, .pointerExited):
            return hover && !keepsOpen ? [.startCollapseTimer] : []
        case (.expanded, .pointerEntered):
            holds.remove(.keyboard) // 이제 마우스로 쓴다. 나가면 보통처럼 접는다.
            return hover ? [.cancelTimers] : []
        case (.expanded, .collapseDelayElapsed):
            if hover && !keepsOpen { state = restState }
        case (.expanded, .clickedOutside), (.expanded, .collapseRequested):
            if e == .clickedOutside { holds.remove(.keyboard) }
            if !keepsOpen { state = restState }
        case (.expanded, .escapePressed):
            state = restState
        case (.expanded, .pinToggled):
            pinned.toggle()
            return pinned ? [.cancelTimers] : releaseEffects
        case (_, .holdBegan(let h)):
            holds.insert(h)
            return state.isExpanded ? [.cancelTimers] : []
        case (_, .holdEnded(let h)):
            guard holds.remove(h) != nil, state.isExpanded else { return [] }
            return releaseEffects
        default:
            break
        }
        return []
    }
}
