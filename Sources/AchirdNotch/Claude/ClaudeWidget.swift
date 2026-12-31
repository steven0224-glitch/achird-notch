import AchirdCore
import AppKit
import SwiftUI

/// 펼친 노치의 Claude 페이지(폭 440). 선택한 요청 카드, 답을 기다리는 세션, 전체 세션과 한도를 보여 준다.
/// 높이는 `WidgetHeights.claude` 이고 뷰는 같은 `WidgetHeights.claude…` 값으로 칸을 고정해 그린다.
@MainActor @Observable
final class ClaudeWidget: ChatHosting {
    let id = WidgetID.claude
    let preferredWidth = ClaudeCardFit.pageWidth
    var preferredHeight: CGFloat {
        let request = center.displayedRequest
        let content = reply != nil || desktopWait != nil ? H.claudeReplyHeight
            : request.map(ClaudeCardFit.height(of:)) ?? listHeight
        let height = activeContext != nil ? H.claudeReadingHeight
            : activeAnswer.map { row in
                let followUp = showsFollowUp(for: row)
                return H.claudeReading(body: answerHeight + (followUp ? ClaudeAnswerView.followUpGap : 0), followUp: followUp)
            } ?? (activeToday ? H.claudeDayHeight : content)
        return height + (undoOffer == nil ? 0 : H.claudeButtonsHeight)
    }

    private var listHeight: CGFloat {
        let list = H.claude(rows: listedRows.count, card: nil)
        return isDone ? list : chat.height(work: list)
    }
    /// "모두 답했습니다" 화면이 보이는 중.
    fileprivate var isDone: Bool { showsDone && center.waitingRows.isEmpty && center.pending.isEmpty }

    let chat: AgentChat
    fileprivate let center: ClaudeCenter
    fileprivate var showsAllSessions = false
    fileprivate var showsAwayQuestions = false
    fileprivate var showsWaitingList: Bool { !showsAllSessions && !center.waitingRows.isEmpty }
    fileprivate var listedRows: [SessionRow] {
        guard showsWaitingList else { return center.rows }
        if showsAwayQuestions, !center.questionsWhileAway.isEmpty { return center.questionsWhileAway }
        return center.waitingRows
    }
    private let log: (String, [String: String]) -> Void
    private let sendReply: @MainActor (SessionRow, String) async throws -> Void
    private let setReading: @MainActor (String?) -> Void
    private let setHold: @MainActor (NotchHold, Bool) -> Void
    private let followUpFailed: @MainActor (_ title: String) -> Void
    private let collapseAfterAnswers: @MainActor () -> Void
    private let shrinkToContent: @MainActor () -> Void
    @ObservationIgnored private var completionTask: Task<Void, Never>?
    /// "모두 답했습니다" 화면. 접히는 동안 목록이 겹쳐 나오지 않게 다 접힌 뒤에 내린다.
    fileprivate private(set) var showsDone = false
    fileprivate struct UndoOffer: Equatable {
        let row: SessionRow
        let deadline: ContinuousClock.Instant
    }
    /// "이어서"를 보내고 세션이 받기를 기다리는 세션.
    fileprivate private(set) var resuming: Set<String> = []
    fileprivate private(set) var undoOffer: UndoOffer?
    @ObservationIgnored private var undoTimer: Task<Void, Never>?
    @ObservationIgnored private var closeWhenUndoExpires = false
    fileprivate private(set) var reply: ClaudeReplyDraft?
    @ObservationIgnored private var parkedReplies: [String: ClaudeReplyDraft] = [:]
    private var questionDrafts: [UUID: ClaudeQuestionDraft] = [:]
    fileprivate var contextQuestion: ClaudeContextQuestion?
    fileprivate var activeContext: ClaudeContextQuestion? {
        guard let contextQuestion else { return nil }
        switch contextQuestion {
        case let .reply(id, since, preview):
            guard let reply, !reply.sending, reply.row.id == id, reply.row.waitingSince == since,
                  reply.row.questionPreview == preview, isWaiting(reply.row) else { return nil }
        case .request(let id):
            guard reply == nil, center.displayedRequest?.id == id else { return nil }
        }
        return contextQuestion
    }
    /// 노치에서 읽는 중인 답. 읽는 사이 다음 턴이 시작돼도 닫히지 않게 누른 때의 줄을 그대로 둔다.
    fileprivate var openedAnswer: SessionRow? {
        didSet {
            guard openedAnswer?.id != oldValue?.id else { return }
            setReading(openedAnswer?.id)
            if let answer = openedAnswer?.answer { answerHeight = ClaudeCardFit.answer(ClaudeAnswerText.formatted(answer)) }
            composing = false
            if openedAnswer == nil { setHold(.claudeReply, reply != nil) }
        }
    }
    /// 읽는 답의 글 높이. 열 때 한 번 잰다.
    private var answerHeight: CGFloat = 0
    /// 이어서 시킬 일. 읽던 답을 닫았다 열어도 쓰던 글이 남는다.
    private var followUps: [String: ClaudeReplyDraft] = [:]
    /// 이어서 시킬 일을 쓰거나 보내는 중.
    private var composing = false
    @ObservationIgnored private var resetTask: Task<Void, Never>?
    /// 답할 일이 생기면 그쪽이 먼저다. 쓰는 중이면 입력칸을 치우지 않고 다 쓴 뒤 대기 목록을 보인다.
    fileprivate var activeAnswer: SessionRow? {
        if composing, reply == nil { return openedAnswer }
        return reply == nil && center.displayedRequest == nil && desktopWait == nil && !showsWaitingList ? openedAnswer : nil
    }
    fileprivate var opensToday = false
    /// 오늘의 기록. 답할 일이 생기면 그쪽이 먼저다.
    fileprivate var activeToday: Bool {
        opensToday && openedAnswer == nil && reply == nil && center.displayedRequest == nil && desktopWait == nil && !showsWaitingList
    }
    private var selectedDesktopWait: SessionRow?
    fileprivate var desktopWait: SessionRow? {
        guard let selected = selectedDesktopWait else { return nil }
        return center.waitingRows.first { $0.id == selected.id && $0.waitingSince == selected.waitingSince && $0.status == selected.status }
    }

    init(center: ClaudeCenter, chat: AgentChat, log: @escaping (String, [String: String]) -> Void,
         sendReply: @escaping @MainActor (SessionRow, String) async throws -> Void,
         setReading: @escaping @MainActor (String?) -> Void = { _ in },
         setHold: @escaping @MainActor (NotchHold, Bool) -> Void = { _, _ in },
         followUpFailed: @escaping @MainActor (_ title: String) -> Void = { _ in },
         collapseAfterAnswers: @escaping @MainActor () -> Void = {},
         shrinkToContent: @escaping @MainActor () -> Void = {}) {
        self.center = center
        self.chat = chat
        self.log = log
        self.sendReply = sendReply
        self.setReading = setReading
        self.setHold = setHold
        self.followUpFailed = followUpFailed
        self.collapseAfterAnswers = collapseAfterAnswers
        self.shrinkToContent = shrinkToContent
        center.onQuestionAnswered = { [weak self] in self?.showAfterAnswer() }
        center.onWaitingBegan = { [weak self] in self?.cancelCompletion() }
        observeContinuously({ [weak center] in _ = center?.pending }, onChange: { [weak self] in
            guard let self else { return }
            // 쓰는 동안 온 요청 카드는 보이지 않으니 누를 수 있게 되지도 않아야 한다.
            if composing || self.chat.typing, self.center.displayedRequest != nil { self.center.selectRequest(nil) }
            guard !questionDrafts.isEmpty else { return }
            let pending = Set(self.center.pending.map(\.id))
            questionDrafts = questionDrafts.filter { pending.contains($0.key) }
        })
        observeContinuously({ [weak center] in _ = center?.displayedRequest?.id }, onChange: { [weak self] in
            if self?.center.displayedRequest != nil { self?.chat.covered() }
        })
        observeContinuously({ [weak center] in _ = center?.waitingRows }, onChange: { [weak self] in
            guard let self else { return }
            if !parkedReplies.isEmpty { parkedReplies = parkedReplies.filter { self.isWaiting($0.value.row) || self.undoOffer?.row.id == $0.key } }
            // 데스크탑 앱에서 먼저 답해 열린 답장의 질문이 대기에서 빠졌다. 쓰던 글자가 없으면 승인 카드처럼 닫고
            // 다음 대기로 넘어가거나 접는다. 쓰던 글자가 있으면 지우지 않고 "더 이상 기다리지 않습니다" 안내를 둔다.
            if let draft = reply, !draft.sending, !isWaiting(draft.row),
               draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                reply = nil
                setHold(.claudeReply, false)
                showAfterAnswer()
            }
        })
    }

    /// 세션 목록에서만. 승인·질문·답장·답 읽기에서는 빈 곳을 잘못 눌러 화면이 바뀌지 않게 한다.
    var cardAction: NotchCardAction? {
        guard center.displayedRequest == nil, reply == nil, desktopWait == nil, activeContext == nil,
              activeAnswer == nil, !activeToday, !showsDone, chat.tab != .web else { return nil }
        return NotchCardAction(title: String(localized: "Claude 열기")) { [weak self] in self?.open(nil, allowAppFallback: true) }
    }

    func makeExpandedView() -> AnyView { AnyView(ClaudePageView(widget: self)) }
    func start() {
        chat.start()
        resetTask?.cancel()
        if center.displayedRequest != nil { parkReply() } // 접힌 사이 온 승인·질문 카드가 먼저다.
        if reply != nil { holdReply(NSApp.keyWindow is NotchPanel) }
    }
    func stop() {
        chat.stop()
        if composing { openedAnswer = nil } // 쓰던 답의 붙잡기는 바로 놓는다.
        // 접히는 동안(약 0.4초)은 보던 화면을 그대로 둔다. 그 사이 돌아오면 이어서 본다.
        resetTask?.cancel()
        resetTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(0.4)) } catch { return }
            self?.resetViews()
        }
        let done = showsDone
        cancelCompletion()
        if done {
            showsDone = true
            clearDoneAfterCollapse()
        }
        if reply != nil { setHold(.claudeReply, false) }
    }

    private func resetViews() {
        showsAwayQuestions = false
        contextQuestion = nil
        openedAnswer = nil
        opensToday = false
        showsAllSessions = false
        selectedDesktopWait = nil
    }

    fileprivate func open(_ host: String?, allowAppFallback: Bool = false) {
        ClaudeDesktop.open(hostSessionId: host, allowAppFallback: allowAppFallback, log: log)
    }

    func showWaitingList() {
        if !center.waitingRows.isEmpty { chat.show(.work) }
        resetViews()
        cancelCompletion()
        center.selectRequest(nil)
    }

    /// 다른 페이지에서 대기 목록을 열어도 작성 중인 답장은 같은 질문에서 이어 쓸 수 있다.
    func openWaitingSessions() {
        guard reply?.sending != true else { return }
        parkReply()
        showWaitingList()
    }

    fileprivate func beginReply(_ row: SessionRow) {
        guard reply == nil, isWaiting(row) else { return }
        showWaitingList()
        if let draft = parkedReplies.removeValue(forKey: row.id), isWaiting(draft.row) {
            reply = draft
        } else {
            reply = ClaudeReplyDraft(row: row)
        }
        holdReply(NSApp.keyWindow is NotchPanel)
    }

    /// 답장 칸은 노치가 키 입력을 받는 동안만 노치를 붙잡는다. 다른 앱을 누르면 보통처럼 접히고, 쓰던 글은 남는다.
    fileprivate func holdReply(_ typing: Bool) { setHold(.claudeReply, typing) }

    /// 답장 칸을 닫는다. 쓰던 글은 그 질문에 맡겨 두어 [답장]을 다시 누르면 이어 쓴다.
    private func parkReply() {
        guard let draft = reply, !draft.sending else { return }
        if !draft.text.isEmpty, isWaiting(draft.row) { parkedReplies[draft.row.id] = draft }
        reply = nil
        setHold(.claudeReply, false)
    }

    fileprivate func answerableRequest(for row: SessionRow) -> PendingRequest? {
        center.pending.first { $0.event.sessionId == row.id && $0.canAnswerInNotch }
    }

    fileprivate func questionDraft(for id: UUID) -> Binding<ClaudeQuestionDraft> {
        Binding { self.questionDrafts[id] ?? ClaudeQuestionDraft() } set: { draft in
            guard self.center.pending.contains(where: { $0.id == id }) else { return }
            self.questionDrafts[id] = draft
        }
    }

    private func showAfterAnswer() {
        showWaitingList()
        guard center.pageVisible else { return }
        if center.waitingRows.isEmpty && center.pending.isEmpty {
            setHold(.claudeAnswered, true)
            showsDone = true
            completionTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.completionTask = nil
                self.setHold(.claudeAnswered, false)
                if self.center.pageVisible && self.center.waitingRows.isEmpty && self.center.pending.isEmpty {
                    if self.undoOffer != nil { self.closeWhenUndoExpires = true }
                    else { self.collapseAfterAnswers() }
                }
                self.clearDoneAfterCollapse()
            }
            return
        }
        guard center.waitingRows.count == 1, let next = center.waitingRows.first else { return }
        if let request = answerableRequest(for: next) ?? center.pending.first(where: { $0.event.sessionId == next.id }) {
            center.selectRequest(request.id)
        } else if next.status == .replyNeeded {
            beginReply(next)
        } else if case .needsDesktop = next.status {
            selectedDesktopWait = next
        }
    }

    private func clearDoneAfterCollapse() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.4))
            if self?.completionTask == nil { self?.showsDone = false }
        }
    }

    private func cancelCompletion() {
        closeWhenUndoExpires = false
        showsDone = false
        guard let completionTask else { return }
        completionTask.cancel()
        self.completionTask = nil
        setHold(.claudeAnswered, false)
    }

    @discardableResult
    func cancelReply() -> Bool {
        if activeContext != nil {
            contextQuestion = nil
            return true
        }
        if activeAnswer != nil {
            openedAnswer = nil
            return true
        }
        if activeToday {
            opensToday = false
            return true
        }
        guard let reply else { return false }
        if !reply.sending {
            showWaitingList()
            parkReply()
        }
        return true
    }

    fileprivate func isWaiting(_ row: SessionRow) -> Bool {
        center.waitingRows.contains { $0.id == row.id && $0.status == .replyNeeded
            && $0.waitingSince == row.waitingSince && $0.questionPreview == row.questionPreview }
    }

    /// 카드 위쪽 단추로 화면을 바꾼다. 내용이 짧아지면 카드도 함께 줄어든다.
    fileprivate func switchView(_ change: () -> Void) {
        change()
        shrinkToContent()
    }

    fileprivate static let hideHelp = String(localized: "이 알림만 노치에서 지웁니다. 같은 세션이 다시 물으면 새로 알립니다.")

    fileprivate func hideQuestion(_ row: SessionRow) {
        let own = reply.map { $0.row.id == row.id && $0.row.waitingSince == row.waitingSince && $0.row.questionPreview == row.questionPreview } ?? false
        guard !(own && reply?.sending == true), center.hideQuestion(row) else { return }
        undoTimer?.cancel()
        let offer = UndoOffer(row: row, deadline: .now.advanced(by: .seconds(5)))
        undoOffer = offer // 노치를 붙잡지 않는다. 포인터가 나가면 접히고, 5초 안에 다시 펼치면 되돌릴 수 있다.
        undoTimer = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: offer.deadline) } catch { return }
            self?.finishUndo(offer, restore: false)
        }
        if own, let reply {
            if !reply.text.isEmpty { parkedReplies[row.id] = reply } // 되돌리면 쓰던 글도 돌아온다.
            cancelReply()
        }
    }

    /// 위성의 ✕·오른쪽 클릭 메뉴. 비우면 위성에 이름이 보이는 세션.
    func closeWaiting(_ row: SessionRow?) {
        guard let row = row ?? center.waitingRows.first else { return }
        hideQuestion(row)
        log("bubbleClosed", [:])
    }

    fileprivate func finishUndo(_ offer: UndoOffer, restore: Bool) {
        guard undoOffer == offer else { return }
        undoTimer?.cancel()
        undoTimer = nil
        undoOffer = nil
        if restore, .now < offer.deadline, center.unhideQuestion(offer.row) {
            cancelCompletion()
            showsAllSessions = false
        }
        if closeWhenUndoExpires {
            closeWhenUndoExpires = false
            if center.pageVisible && center.waitingRows.isEmpty && center.pending.isEmpty { collapseAfterAnswers() }
        }
    }

    fileprivate func openAnswer(_ row: SessionRow) {
        // 그 사이 새 답이 왔으면 새 답에 이어 쓴다. 쓰던 글은 옮긴다.
        let old = followUps[row.id]
        if old == nil || (old?.row.answeredAt != row.answeredAt && old?.sending != true) {
            let draft = ClaudeReplyDraft(row: row)
            draft.text = old?.text ?? ""
            followUps[row.id] = draft
        }
        openedAnswer = row
    }

    fileprivate func followUp(for row: SessionRow) -> ClaudeReplyDraft? { followUps[row.id] }
    fileprivate func showsFollowUp(for row: SessionRow) -> Bool { followUps[row.id] != nil && row.hostSessionId != nil && row.answeredAt != nil }

    /// 입력칸에 커서가 있는 동안 노치가 접히지 않게 붙잡는다.
    fileprivate func holdForFollowUp(_ typing: Bool) {
        guard reply == nil else { return }
        composing = typing && openedAnswer != nil
        setHold(.claudeReply, composing)
    }

    /// 읽던 답이 아직 그 세션의 마지막 답인가. 다음 턴이 시작됐으면 이어서 시킬 자리가 아니다.
    fileprivate func canFollowUp(_ row: SessionRow) -> Bool {
        row.answeredAt != nil && center.rows.contains { $0.id == row.id && $0.answeredAt == row.answeredAt }
    }

    fileprivate func submitFollowUp(_ draft: ClaudeReplyDraft) async {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard center.pageVisible, !draft.sending, !text.isEmpty, canFollowUp(draft.row) else { return }
        draft.error = nil
        draft.sending = true
        do {
            try await sendReply(draft.row, text)
            followUps[draft.row.id] = nil
            if openedAnswer?.id == draft.row.id { openedAnswer = nil }
        } catch {
            draft.sending = false
            draft.error = error.localizedDescription
            draft.failures += 1
            // 답 화면을 떠났거나 다시 쓸 수 없으면 오류 문구가 곧 사라진다. 그 밖에는 입력칸이 다시 커서를 잡고 노치를 붙잡는다.
            if activeAnswer?.id != draft.row.id || !canFollowUp(draft.row) || !(NSApp.keyWindow is NotchPanel) {
                followUpFailed(draft.row.title)
            }
        }
    }

    /// 오류로 멈춘 세션에 이어서 하라고 보낸다. 누를 때만 보내고 저절로 되풀이하지 않는다.
    fileprivate func resume(_ row: SessionRow) async {
        guard center.pageVisible, row.canResume, resuming.insert(row.id).inserted else { return }
        defer { resuming.remove(row.id) }
        do { try await sendReply(row, ClaudeReplyDelivery.resumeText) } catch { followUpFailed(row.title) }
    }

    fileprivate func submit(_ draft: ClaudeReplyDraft) async {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard center.pageVisible, activeContext == nil, reply === draft, !draft.sending,
              !text.isEmpty, isWaiting(draft.row) else { return }
        draft.error = nil
        draft.sending = true
        do {
            try await sendReply(draft.row, text)
            center.replyAccepted(for: draft.row)
            reply = nil
            showAfterAnswer()
            if reply == nil { setHold(.claudeReply, false) }
        } catch {
            draft.sending = false
            draft.error = error.localizedDescription
            draft.failures += 1
            // 보내는 사이 노치를 떠났으면 오류 문구를 못 본다. 붙잡기를 놓고 접힌 노치에 알린다.
            if !center.pageVisible || !(NSApp.keyWindow is NotchPanel) {
                holdReply(false)
                followUpFailed(draft.row.title)
            }
        }
    }
}

/// 데스크탑 앱의 그 세션을 연다. 링크를 못 열거나 `local_` id 가 없으면 앱만 앞으로 가져온다. 결정은 보내지 않는다.
@MainActor
enum ClaudeDesktop {
    static func open(hostSessionId: String?, allowAppFallback: Bool, log: (String, [String: String]) -> Void) {
        if let url = hostSessionId.flatMap(ClaudeDeepLink.url(hostSessionId:)) {
            if NSWorkspace.shared.open(url) {
                log("open", ["link": "yes", "result": "ok"])
                return
            }
            log("open", ["link": "yes", "result": "failed"])
        }
        guard allowAppFallback else { return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ClaudeDeepLink.bundleId) else {
            log("open", ["link": "no", "result": "noApp"])
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        log("open", ["link": "no", "result": "app"])
    }
}

private typealias H = WidgetHeights

@MainActor @Observable
private final class ClaudeReplyDraft {
    let row: SessionRow
    var text = ""
    var sending = false
    var error: String?
    /// 보내기에 실패할 때마다 늘어 입력칸을 흔든다.
    var failures = 0

    init(row: SessionRow) { self.row = row }
}

private struct ClaudeReplyEditor: View {
    let widget: ClaudeWidget
    @Bindable var draft: ClaudeReplyDraft
    @FocusState private var focused: Bool

    var body: some View {
        let current = widget.isWaiting(draft.row)
        let editing = widget.center.pageVisible && widget.activeContext == nil && !draft.sending
        let canSend = editing && current && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: H.claudeSpacing) {
            HStack {
                ClaudeSessionLink(hostSessionId: draft.row.hostSessionId, open: { widget.open(draft.row.hostSessionId) }) {
                    Text(verbatim: draft.row.title).fontWeight(.semibold).lineLimit(1)
                }
                .buttonStyle(.plain) // 제목은 줄의 칩 모양을 받지 않는다.
                Spacer()
                if let since = draft.row.waitingSince, let preview = draft.row.questionPreview {
                    Button("앞 대화 보기") {
                        widget.contextQuestion = .reply(sessionID: draft.row.id, since: since, preview: preview)
                    }
                    .disabled(!current || draft.sending)
                }
                Button("알림 지우기") { widget.hideQuestion(draft.row) }
                    .disabled(!current || draft.sending)
                    .help(ClaudeWidget.hideHelp)
                Button("대기 목록") { widget.cancelReply() }.disabled(draft.sending)
            }
            .buttonStyle(.notchChip)
            Text(verbatim: draft.row.questionPreview ?? "")
                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            ClaudeReplyField(draft: draft, prompt: String(localized: "짧은 답장"), editing: editing, canSend: canSend, focused: $focused) {
                Task { await widget.submit(draft) }
            }
            if let message = draft.error ?? (!current && !draft.sending ? String(localized: "이 질문은 더 이상 답을 기다리지 않습니다.") : nil) {
                Text(verbatim: message).lineLimit(2).foregroundStyle(.orange).help(message).appears(.toast)
            }
        }
        .padding(H.claudePadding)
        .onChange(of: editing, initial: true) { _, editing in focused = editing && current }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if note.object is NotchPanel, !draft.sending { widget.holdReply(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if note.object is NotchPanel, widget.center.pageVisible { widget.holdReply(true) }
        }
    }
}

/// 한 줄 입력칸과 보내기 단추(답장 · 이어서 시키기).
private struct ClaudeReplyField: View {
    @Bindable var draft: ClaudeReplyDraft
    let prompt: String
    let editing: Bool
    let canSend: Bool
    var focused: FocusState<Bool>.Binding
    let send: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            TextField(prompt, text: $draft.text)
                .textFieldStyle(.plain)
                .accessibilityLabel(prompt)
                .focused(focused)
                .disabled(!editing)
                .padding(.horizontal, 8)
                .frame(height: H.claudeButtonsHeight)
                .background {
                    RoundedRectangle(cornerRadius: ClaudeCardButton.radius, style: .continuous).fill(.white.opacity(0.07))
                        .onTapGesture { if editing { focused.wrappedValue = true } }
                        .accessibilityHidden(true)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: ClaudeCardButton.radius, style: .continuous)
                        .strokeBorder(draft.error != nil ? Color.orange : focused.wrappedValue && editing ? Color.accentColor : .white.opacity(0.2))
                        .animation(reduceMotion ? nil : Ease.out(0.15), value: draft.error)
                        .allowsHitTesting(false)
                }
                .shakes(on: draft.failures)
                .onSubmit {
                    guard canSend, let event = NSApp.currentEvent, event.type == .keyDown,
                          event.keyCode == 36 || event.keyCode == 76, !event.isARepeat,
                          event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
                          (event.window as? NotchPanel)?.composingReturnTimestamp != event.timestamp,
                          (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
                    send()
                }
            ClaudeCardButton(title: draft.sending ? String(localized: "보내는 중…") : String(localized: "보내기"), kind: .filled, action: send).disabled(!canSend)
        }
    }
}

private struct ClaudePageView: View {
    let widget: ClaudeWidget
    private var center: ClaudeCenter { widget.center }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.notchPageShown) private var pageShown

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                let covered = widget.activeContext != nil || widget.activeAnswer != nil || widget.activeToday
                // 가려진 목록이 짧은 답보다 크면 카드를 밀어 머리 줄이 잘린다. 자리는 내주지 않는다.
                content.frame(height: covered ? 0 : nil, alignment: .top)
                    .animation(Ease.out(0.2)) { $0.opacity(covered ? 0 : 1) } // 덮는 화면과 겹치며 바뀐다.
                    .disabled(covered)
                    .accessibilityHidden(covered)
                    .environment(\.notchPageShown, pageShown && !covered)
                if let target = widget.activeContext {
                    ClaudeQuestionContextView(widget: widget, target: target).id(target).appears(.panel(from: 40))
                } else if let row = widget.activeAnswer, let answer = row.answer {
                    ClaudeAnswerView(widget: widget, row: row, answer: answer).id(row.id).appears(.panel(from: 40))
                } else if widget.activeToday {
                    ClaudeDayView(center: center) { widget.switchView { widget.opensToday = false } }.appears(.panel(from: 40))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onChange(of: widget.activeContext) { _, target in
                if target == nil { widget.contextQuestion = nil }
            }
            if let offer = widget.undoOffer {
                HStack(spacing: 8) {
                    Text("알림을 지웠습니다")
                    Button("되돌리기") { widget.finishUndo(offer, restore: true) }
                        .buttonStyle(.notchChip)
                        .accessibilityHint("\(offer.row.title)을 대기 목록에 다시 표시합니다")
                }
                .frame(maxWidth: .infinity)
                .frame(height: H.claudeButtonsHeight)
                .appears(.toast)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.9))
    }

    private var content: some View {
        Group {
            if widget.isDone {
                HStack(spacing: 7) {
                    SuccessCheck(size: 17)
                    Text("모두 답했습니다").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { if !reduceMotion { ConfettiBurst().accessibilityHidden(true) } }
                .appears(.skeletonReveal)
            } else if let draft = widget.reply {
                ClaudeReplyEditor(widget: widget, draft: draft).id(ObjectIdentifier(draft)).appears(.panel(from: 40))
            } else if let request = center.displayedRequest {
                ClaudeRequestCard(request: request, row: center.rows.first { $0.id == request.event.sessionId },
                                  center: center, questionDraft: widget.questionDraft(for: request.id),
                                  open: widget.open(_:allowAppFallback:), showList: widget.showWaitingList,
                                  showContext: { widget.contextQuestion = .request(request.id) })
                    .id(request.id)
                    .appears(.settle)
            } else if let row = widget.desktopWait, case .needsDesktop(let reason) = row.status {
                VStack(alignment: .leading, spacing: H.claudeSpacing) {
                    HStack {
                        ClaudeSessionLink(hostSessionId: row.hostSessionId, open: { widget.open(row.hostSessionId) }) {
                            Label(row.title, systemImage: "arrow.up.forward.app").fontWeight(.semibold).lineLimit(1)
                        }
                        Spacer()
                        if center.canHide(row) {
                            Button("알림 지우기") { widget.hideQuestion(row) }.buttonStyle(.notchChip).help(ClaudeWidget.hideHelp)
                        }
                        Button("대기 목록", action: widget.showWaitingList).buttonStyle(.notchChip)
                    }
                    Text(verbatim: reason ?? String(localized: "Claude에서 답해야 하는 요청입니다.")).lineLimit(2)
                }
                .buttonStyle(.borderless)
                .padding(H.claudePadding)
                .appears(.settle)
            } else {
                VStack(spacing: 0) {
                    AgentTabBar(chat: widget.chat)
                    ZStack(alignment: .top) {
                        if widget.chat.tab == .web { AgentChatScreen(chat: widget.chat).appears(.settle) } else { list.appears(.panel(from: -40)) }
                    }
                }
                .appears(.settle)
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: H.claudeSpacing) {
            HStack {
                // 단추는 그대로 두고 그 왼쪽만 제자리에서 바뀐다.
                ZStack(alignment: .leading) {
                    if widget.showsWaitingList { waitingHeader.appears(.settle) } else { limitsHeader.appears(.settle) }
                }
                if !center.waitingRows.isEmpty {
                    Button(widget.showsWaitingList ? "전체 세션" : "대기 목록") { widget.switchView { widget.showsAllSessions.toggle() } }
                        .buttonStyle(.notchChip)
                        .fixedSize()
                }
            }
            .frame(height: H.claudeLimitsHeight)
            // 두 목록은 나란한 두 쪽처럼 옆으로 밀리며 겹쳐 바뀐다. 나가는 목록이 새 줄로 다시 그려지지 않게 줄을 넘겨 둔다.
            let rows = widget.listedRows
            ZStack(alignment: .top) {
                if widget.showsWaitingList {
                    TimelineView(.periodic(from: .now, by: 60)) { tick in sessions(rows, waitingAt: tick.date) }
                        .appears(.panel(from: -40))
                } else {
                    sessions(rows, waitingAt: nil).appears(.panel(from: 40))
                }
            }
        }
        .padding(H.claudePadding)
    }

    private var waitingHeader: some View {
        HStack {
            Text("답을 기다리는 세션 \(widget.listedRows.count)개").fontWeight(.semibold)
            Spacer()
            if !center.questionsWhileAway.isEmpty {
                Button {
                    widget.switchView { widget.showsAwayQuestions.toggle() }
                } label: {
                    Label("자리 비운 사이 \(center.questionsWhileAway.count)", systemImage: widget.showsAwayQuestions ? "checkmark.circle.fill" : "clock")
                }
                .buttonStyle(.notchChip)
                .accessibilityValue(widget.showsAwayQuestions ? "선택됨" : "선택 안 됨")
                .help("화면을 잠근 동안 답을 기다리기 시작한 세션만 보기")
            }
        }
    }

    private var limitsHeader: some View {
        HStack {
            ClaudeLimitsView(limits: center.limits)
            Button { widget.opensToday = true } label: {
                Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 12, weight: .medium))
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .foregroundStyle(.notchDim(0.75))
            .padding(.trailing, -5)
            .help("기록")
            .accessibilityLabel("기록")
        }
    }

    @ViewBuilder private func sessions(_ rows: [SessionRow], waitingAt now: Date?) -> some View {
        if rows.isEmpty {
            Text("데스크탑 앱의 Claude Code 세션이 없습니다")
                .foregroundStyle(.notchTertiary)
                .frame(maxWidth: .infinity, minHeight: H.claudeRowHeight, maxHeight: H.claudeRowHeight)
        } else {
            ClaudeScrollView(reservesScrollbar: false, peek: rows.count > H.claudeMaxRows ? H.claudePadding : 0,
                             more: { String(localized: "\(max(1, Int(($0 / H.claudeRowHeight).rounded())))개 더") }) {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        let request = widget.answerableRequest(for: row)
                        ClaudeSessionRowView(row: row, request: request, waitingAt: now, widget: widget)
                            .overlay(alignment: .top) { if row.id != rows.first?.id { RowDivider() } }
                    }
                }
                // 급한 순서가 바뀌면 줄이 튀지 않고 제자리로 미끄러진다.
                .animation(reduceMotion ? nil : Ease.out(0.4), value: rows.map(\.id))
                .padding(.horizontal, H.claudeRowOutset)
            }
            .padding(.horizontal, -H.claudeRowOutset)
            .frame(height: H.claudeRowHeight * CGFloat(min(rows.count, H.claudeMaxRows)))
        }
    }
}

/// 끝난 턴의 마지막 답을 노치에서 읽는 화면.
private struct ClaudeAnswerView: View {
    /// 답의 마지막 줄이 입력칸에 붙지 않게 카드 간격에 더하는 틈.
    static let followUpGap: CGFloat = 4

    let widget: ClaudeWidget
    let row: SessionRow
    let answer: String
    @State private var copied = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: H.claudeSpacing) {
            HStack(spacing: 10) {
                Button { widget.switchView { widget.openedAnswer = nil } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.backward").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
                        Text("목록")
                    }
                }
                .foregroundStyle(.notchSecondary)
                .help("목록으로 돌아가기 (Esc)")
                Text(verbatim: row.title).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(answer, forType: .string)
                    copied = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10, weight: .semibold))
                            .frame(width: 12).appears(.iconSwap).id(copied).accessibilityHidden(true)
                        Text(copied ? "복사함" : "답 복사")
                    }
                }
                .buttonStyle(.notchChip)
                .fixedSize()
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.2))
                    copied = false
                }
                Button { widget.open(row.hostSessionId, allowAppFallback: true) } label: {
                    HStack(spacing: 4) {
                        Text("Claude에서 열기")
                        Image(systemName: "arrow.up.forward.app").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.notchChip)
                .fixedSize()
            }
            .foregroundStyle(.white)
            .buttonStyle(.borderless)
            .frame(height: H.claudeHeaderHeight)
            ClaudeScrollView {
                ClaudeAnswerText(answer: answer).equatable()
            }
            if widget.showsFollowUp(for: row), let draft = widget.followUp(for: row) {
                followUp(draft).padding(.top, Self.followUpGap)
            }
        }
        .padding(H.claudePadding)
        .onDisappear { widget.holdForFollowUp(false) }
    }

    private func followUp(_ draft: ClaudeReplyDraft) -> some View {
        let current = widget.canFollowUp(row)
        let canSend = current && !draft.sending && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 4) {
            if let message = draft.error ?? (!current && !draft.sending ? String(localized: "이 세션은 이미 다음 일을 시작했습니다.") : nil) {
                Text(verbatim: message).lineLimit(2).foregroundStyle(.orange).help(message).appears(.toast)
            }
            ClaudeReplyField(draft: draft, prompt: String(localized: "이어서 시킬 일"), editing: current && !draft.sending, canSend: canSend, focused: $focused) {
                Task { await widget.submitFollowUp(draft) }
            }
        }
        .onChange(of: draft.sending || (focused && current)) { _, composing in widget.holdForFollowUp(composing) }
        .onChange(of: draft.failures) { if NSApp.keyWindow is NotchPanel { focused = true } }
        // 다른 앱을 누르면 노치를 놓아준다. 쓰던 글은 초안에 남는다.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if note.object is NotchPanel { focused = false }
        }
    }
}

/// 답 본문. 입력칸에 글자를 칠 때마다 긴 답을 다시 변환하지 않게 떼어 둔다.
private struct ClaudeAnswerText: View, Equatable {
    let answer: String

    var body: some View {
        Text(Self.formatted(answer))
            .font(.system(size: ClaudeCardFit.answerSize))
            .lineSpacing(ClaudeCardFit.answerLineSpacing)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 문단 사이 빈 줄은 반 줄 높이면 충분하다.
    static func formatted(_ answer: String) -> AttributedString {
        var body = ClaudeAnswer.body(answer)
        var blanks: [Range<AttributedString.Index>] = []
        var previous: Character?
        for i in body.characters.indices {
            let c = body.characters[i]
            if c == "\n", previous == "\n" { blanks.append(i..<body.characters.index(after: i)) }
            previous = c
        }
        for blank in blanks { body[blank].font = .system(size: 4) }
        return body
    }
}

private struct ClaudeQuestionContextView: View {
    let widget: ClaudeWidget
    let target: ClaudeContextQuestion
    @State private var pair: ClaudeConversationPair?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: H.claudeSpacing) {
            HStack {
                Text("앞 대화").fontWeight(.semibold)
                Spacer()
                Button("Claude에서 열기") {
                    let id = widget.reply?.row.id ?? widget.center.displayedRequest?.event.sessionId
                    widget.open(widget.center.rows.first { $0.id == id }?.hostSessionId, allowAppFallback: true)
                }
                Button("질문으로") { widget.contextQuestion = nil }
            }
            .buttonStyle(.notchChip)
            if let pair {
                ClaudeScrollView {
                    VStack(alignment: .leading, spacing: H.claudeSpacing) {
                        Text("내 요청").foregroundStyle(.notchTertiary)
                        Text(verbatim: pair.user)
                        Text("Claude").foregroundStyle(.notchTertiary)
                        Text(verbatim: pair.assistant)
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(loading ? "대화를 읽는 중…" : "이 질문에 해당하는 앞 대화를 확인할 수 없습니다.")
                    .foregroundStyle(.notchTertiary)
            }
        }
        .padding(H.claudePadding)
        .task(id: target) {
            let result = await widget.center.conversation(for: target)
            guard !Task.isCancelled else { return }
            pair = result
            loading = false
        }
    }
}

/// 5시간·주간 두 칸을 나란히(Gemini 창도 쓴다). 측정이 없으면(mod 없음·아직 측정 전) 안내 한 줄.
struct ClaudeLimitsView: View {
    let limits: [LimitRow]

    var body: some View {
        if limits.isEmpty {
            Text("한도 정보 없음 · achird mod를 설치하면 요금제 한도가 보입니다")
                .font(.system(size: 10))
                .foregroundStyle(.notchTertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            // 남은 시간을 분 단위로 다시 센다.
            TimelineView(.periodic(from: .now, by: 60)) { context in
                HStack(spacing: 18) {
                    ForEach(limits, id: \.kind) { cell($0, now: context.date) }
                }
            }
        }
    }

    private func cell(_ limit: LimitRow, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(limit.label).fontWeight(.semibold)
                ClaudeBar(percent: limit.percent)
                PopNumber("\(Int(limit.percent.rounded()))%", size: 11).fontWeight(.semibold)
            }
            // 단추가 옆에 서면 자리가 준다. 글자 가운데서 자르지 않고 덜 급한 뒷부분을 뺀다.
            ViewThatFits(in: .horizontal) {
                Self.reset(limit, now: now)
                Self.reset(limit, now: now, short: true)
            }
                .font(.system(size: 9.5))
                .foregroundStyle(.notchTertiary)
                .lineLimit(1)
                .help("소진 예상은 이 기간에 지금까지 쓴 평균 속도로 계산합니다")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// 초기화 전에 다 쓸 속도면 "오전 2:10쯤 소진 예상" 이 앞에 온다.
    /// "오전 3:19 초기화 · 3시간 36분 남음". 하루 넘게 남으면 날짜도. 오래된 측정이면 앞에 "오래된 값".
    private static func reset(_ limit: LimitRow, now: Date, short: Bool = false) -> Text {
        var parts: [String] = []
        if limit.isStale { parts.append(String(localized: "오래된 값")) }
        if let at = limit.resetsAt {
            let korean = AppLanguage.locale
            let within = at.timeIntervalSince(now) < 86_400
            let style = resetStyle(at, now: now)
            if let end = limit.runsOutAt(now: now) {
                // 소진과 초기화가 같은 날이면 날짜만으로는 어느 쪽이 먼저인지 모른다. 시각을 붙인다.
                if !within, Calendar.current.isDate(end, inSameDayAs: at) {
                    let base = Date.FormatStyle(locale: korean)
                    return Text("\(at.formatted(base.month().day())) \(end.formatted(base.hour()))쯤 소진 예상").foregroundStyle(.orange) + Text(short ? "" : " · \(at.formatted(base.hour())) 초기화")
                }
                let clock = end.timeIntervalSince(now) < 86_400 ? Date.FormatStyle(locale: korean).hour().minute()
                    : Date.FormatStyle(locale: korean).month().day().weekday(.abbreviated)
                let reset = within ? style : Date.FormatStyle(locale: korean).month().day()
                return Text("\(end.formatted(clock))쯤 소진 예상").foregroundStyle(.orange) + Text(short ? "" : " · \(at.formatted(reset)) 초기화")
            }
            parts.append(String(localized: "\(at.formatted(style)) 초기화"))
            let minutes = max(0, Int(at.timeIntervalSince(now) / 60))
            if within, !short { parts.append(minutes >= 60 ? String(localized: "\(minutes / 60)시간 \(minutes % 60)분 남음") : String(localized: "\(minutes)분 남음")) }
        }
        return Text(parts.isEmpty ? " " : parts.joined(separator: " · "))
    }

    /// 거품 상태 카드에 쓰는 짧은 글: "1시간 56분 뒤 초기화", "1월 2일 초기화". 초기화 전에 다 쓸 속도면 "오전 2:10쯤 소진"(`urgent`)이고, 자리가 되면 `more` 를 잇는다.
    static func shortReset(_ limit: LimitRow, now: Date) -> (text: String, urgent: Bool, more: String?)? {
        if limit.isStale { return (String(localized: "오래된 값"), false, nil) }
        let korean = Date.FormatStyle(locale: AppLanguage.locale)
        if let end = limit.runsOutAt(now: now) {
            let sameDay = limit.resetsAt.map { Calendar.current.isDate(end, inSameDayAs: $0) } ?? false
            return (String(localized: "\(end.formatted(end.timeIntervalSince(now) < 86_400 ? korean.hour().minute() : sameDay ? korean.month().day().hour() : korean.month().day()))쯤 소진"), true,
                    limit.resetsAt.map { String(localized: " · \($0.formatted($0.timeIntervalSince(now) < 86_400 ? korean.hour().minute() : sameDay ? korean.hour() : korean.month().day())) 초기화") })
        }
        guard let at = limit.resetsAt else { return nil }
        let minutes = max(0, Int(at.timeIntervalSince(now) / 60))
        if minutes >= 1440 { return (String(localized: "\(at.formatted(korean.month().day())) 초기화"), false, nil) }
        return (minutes >= 60 ? String(localized: "\(minutes / 60)시간 \(minutes % 60)분 뒤 초기화") : String(localized: "\(minutes)분 뒤 초기화"), false, nil)
    }

    static func resetStyle(_ at: Date, now: Date) -> Date.FormatStyle {
        let korean = Date.FormatStyle(locale: AppLanguage.locale)
        return at.timeIntervalSince(now) < 86_400 ? korean.hour().minute()
            : korean.month().day().weekday(.abbreviated).hour().minute()
    }
}

/// 가로 막대. `SessionBoard.warningPercent` 이상이면 주황, 거의 다 찼으면 빨강.
struct ClaudeBar: View {
    let percent: Double
    /// 세션 줄의 대화창. 요금제 한도보다 가늘고 옅게 그려 작업 진행률이나 한도로 읽히지 않게 한다.
    var minor = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            Capsule().fill(NotchTheme.barTrack)
                .overlay(alignment: .leading) {
                    Capsule().fill(percent >= 95 ? .red : percent >= SessionBoard.warningPercent ? .orange : .white.opacity(minor ? 0.5 : 0.8))
                        .frame(width: g.size.width * min(max(percent, 0), 100) / 100)
                        .animation(reduceMotion ? nil : Ease.out(0.5), value: percent)
                }
        }
        .frame(height: minor ? 3 : 5)
        .accessibilityHidden(true)
    }
}

/// 세션 한 줄: 이름 / 상태 · 시간 · 하는 일, 오른쪽에 대화창. 누르면 데스크탑 앱의 그 세션.
private struct ClaudeSessionRowView: View {
    let row: SessionRow
    let request: PendingRequest?
    let waitingAt: Date?
    let widget: ClaudeWidget
    @State private var hovering = false
    private var opensCard: Bool { request != nil }
    private var inWaitingList: Bool { waitingAt != nil }

    var body: some View {
        HStack(spacing: 6) {
            if row.answer != nil {
                Button { widget.openAnswer(row) } label: { sessionSummary }
                    .buttonStyle(PressStyle(scale: 0.985))
                    .accessibilityHint("노치에서 마지막 답 읽기")
                    .accessibilityActions {
                        Button("Claude에서 열기") { widget.open(row.hostSessionId, allowAppFallback: true) }
                    }
                    .contextMenu {
                        Button("Claude에서 열기") { widget.open(row.hostSessionId, allowAppFallback: true) }
                    }
            } else if row.hostSessionId.flatMap(ClaudeDeepLink.url(hostSessionId:)) != nil {
                Button { widget.open(row.hostSessionId) } label: { sessionSummary }
                    .buttonStyle(PressStyle(scale: 0.985))
                    .accessibilityHint("Claude 데스크탑에서 세션 열기")
            } else {
                sessionSummary.accessibilityElement(children: .combine)
            }
            if let request {
                let title = request.summary.kind == .question ? String(localized: "질문 열기") : String(localized: "승인 열기")
                rowAction(title) { widget.center.selectRequest(request.id) }
                    .accessibilityLabel("\(row.title) \(title)")
            } else if row.status == .replyNeeded {
                rowAction(String(localized: "답장"), symbol: "arrowshape.turn.up.left") { widget.beginReply(row) }
                    .accessibilityLabel("\(row.title)에 답장")
            } else if row.canResume, row.hostSessionId != nil {
                let sending = widget.resuming.contains(row.id)
                rowAction(sending ? String(localized: "보내는 중") : String(localized: "이어서"), symbol: "arrow.clockwise") { Task { await widget.resume(row) } }
                    .disabled(sending)
                    .accessibilityLabel("\(row.title) 이어서 시키기")
                    .help("이 세션에 “\(ClaudeReplyDelivery.resumeText)”를 보냅니다")
            } else if inWaitingList {
                Image(systemName: "arrow.up.forward.app").font(.caption).foregroundStyle(.notchTertiary).accessibilityHidden(true)
            } else {
                context.frame(width: H.claudeContextWidth, alignment: .trailing)
            }
            if inWaitingList, widget.center.canHide(row) {
                Button { widget.hideQuestion(row) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.notchDim(hovering ? 0.8 : 0.45))
                        .frame(width: 22, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.9))
                .padding(.trailing, -H.claudeRowOutset)
                .help(ClaudeWidget.hideHelp)
                .accessibilityLabel("\(row.title) 알림 지우기")
            }
        }
        .buttonStyle(.borderless)
        .frame(height: H.claudeRowHeight)
        .rowHighlight(hovering, outset: H.claudeRowOutset)
        .onHover { hovering = $0 }
        .contextMenu {
            if inWaitingList && widget.center.canHide(row) {
                Button("알림 지우기", systemImage: "xmark") { widget.hideQuestion(row) }
            }
        }
    }

    private var sessionSummary: some View {
        let showsQuestion = inWaitingList && row.questionPreview != nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(verbatim: row.title).fontWeight(.semibold).lineLimit(1)
                // 한 세션에 승인과 질문이 함께 있으면 누를 때 열리는 질문 카드에 맞춘다.
                if inWaitingList, opensCard || row.status != .replyNeeded {
                    ClaudeChip(status: showsQuestion && opensCard ? .question : row.status)
                }
                if let waitingAt, let elapsed = row.waitTimeText(at: waitingAt) {
                    Text(elapsed)
                        .font(.system(size: 9.5)).monospacedDigit()
                        .foregroundStyle(.notchSecondary)
                        .fixedSize()
                }
                // 누르면 노치 안에서 답이 열린다.
                if row.answer != nil { OpeningChevron(active: hovering).foregroundStyle(.notchSecondary) }
            }
            HStack(spacing: 0) {
                if !inWaitingList {
                    ClaudeChip(status: row.isCompacting ? .working : row.status)
                    if row.status == .working, let since = row.workingSince { WorkTimeText(since: since, leading: 6) }
                }
                Text(verbatim: sub)
                    .padding(.leading, inWaitingList ? 0 : 6)
                    .font(.system(size: showsQuestion ? 11 : 10))
                    .foregroundStyle(showsQuestion ? .notchDim(0.82) : .notchTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func rowAction(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).accessibilityHidden(true) }
                Text(verbatim: title).font(.system(size: 10.5, weight: .semibold))
                if symbol == nil { OpeningChevron(active: hovering) }
            }
            .foregroundStyle(.white.opacity(hovering ? 1 : 0.8))
            .padding(.horizontal, H.claudeRowOutset)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .fixedSize()
        .padding(.trailing, -H.claudeRowOutset) // 글자 끝을 줄 구분선 끝에 맞춘다.
    }

    private var sub: String {
        if inWaitingList { return row.questionPreview ?? (opensCard ? String(localized: "노치에서 응답") : String(localized: "데스크탑에서 응답")) }
        if row.isCompacting { return [String(localized: "대화 압축 중"), row.agentText].compactMap { $0 }.joined(separator: " · ") }
        switch row.status {
        case .failed(let at):
            let reset = row.failureLimit.flatMap { limit in
                limit.resetsAt.map { String(localized: "\(limit.label) 한도 \($0.formatted(ClaudeLimitsView.resetStyle($0, now: .now))) 초기화") }
            }
            return [row.failureReason, reset, at.formatted(date: .omitted, time: .shortened) ]
                .compactMap { $0 }.joined(separator: " · ")
        case .done(let at): return ([at.formatted(date: .omitted, time: .shortened)] + [row.took.flatMap(WorkTime.text).map { String(localized: "\($0) 걸림") }, row.agentText, row.answerPreview ?? row.stepText].compactMap { $0 })
            .joined(separator: " · ")
        default:
            return [row.agentText, row.answerPreview ?? row.stepText, row.tool].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// 창 크기·% 를 알 때만 막대와 %, 토큰만 알면 토큰만.
    @ViewBuilder private var context: some View {
        if let fill = row.context {
            let state = fill.percent.map { $0 >= 95 ? String(localized: ", 거의 가득 참") : (Double($0) >= SessionBoard.warningPercent ? String(localized: ", 높음") : "") } ?? ""
            // 글자는 제목 줄, 막대는 둘째 줄 높이에 놓는다.
            VStack(alignment: .trailing, spacing: 8) {
                Text(Self.contextText(fill)).font(.system(size: 9.5)).monospacedDigit().foregroundStyle(.notchSecondary).lineLimit(1)
                if let percent = fill.percent { ClaudeBar(percent: Double(percent), minor: true) }
            }
            .offset(y: -2)
            .help("이 대화가 쓴 컨텍스트 창")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("컨텍스트 \(Self.contextText(fill))\(state)")
        }
    }

    private static func contextText(_ fill: ContextFill) -> String {
        let tokens = fill.tokens.map { CompactText.count($0) + (fill.window.map { " / " + CompactText.count($0) } ?? "") }
        return [fill.percent.map { "\($0)%" }, tokens].compactMap { $0 }.joined(separator: " · ")
    }
}

/// 상태 칩: 점 + 글자.
struct ClaudeChip: View {
    let status: SessionStatus

    var body: some View {
        let (label, color) = Self.style(status)
        let calm = switch status { case .working, .done, .idle: true; default: false }
        StatusChip(label: label, base: color, needsYou: !calm, shimmers: status == .working)
    }

    static func style(_ status: SessionStatus) -> (String, Color) {
        switch status {
        case .approval: (String(localized: "승인 기다림"), ClaudeBubbleView.orange)
        case .question: (String(localized: "답 기다림"), ClaudeBubbleView.orange)
        case .replyNeeded: (String(localized: "본문 답변 대기"), ClaudeBubbleView.orange)
        case .needsDesktop: (String(localized: "데스크탑 답 필요"), ClaudeBubbleView.orange)
        case .working: (String(localized: "작업 중"), .blue)
        case .failed: (String(localized: "오류로 멈춤"), .red)
        case .done: (String(localized: "끝남"), .green)
        // 답을 30분 넘게 기다렸거나 노치에서 알림을 지운 세션. 데스크탑에서는 아직 답을 기다린다.
        case .idle(let stale): (stale ? String(localized: "답 미룸") : String(localized: "쉬는 중"), Color(white: 0.72))
        }
    }
}
