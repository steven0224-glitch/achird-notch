import AchirdCore
import AppKit
import SwiftUI

private typealias H = WidgetHeights

/// 펼친 노치의 Gemini(Antigravity)·GPT(Codex) 페이지(폭 440). AI 마다 하나씩 만든다. 승인 카드와 최근 대화 목록을 보여 준다.
@MainActor @Observable
final class GeminiWidget: ChatHosting {
    var id: WidgetID { center.brand.widget }
    let preferredWidth = ClaudeCardFit.pageWidth
    var preferredHeight: CGFloat {
        let request = center.displayedRequest
        guard let request, case let s = request.summary else { return chat.height(work: H.gemini(rows: center.rows.count, hasApproval: false)) }
        return ClaudeCardFit.approval(title: s.title, detail: s.detail, body: s.body, edit: s.editComparison.map { ($0.before, $0.after) }, shell: request.isShell)
    }

    var brand: AgentBrand { center.brand }
    var pendingApprovalCount: Int { center.pending.count }

    let chat: AgentChat
    fileprivate let center: GeminiCenter
    fileprivate private(set) var hooksInstalled = false
    @ObservationIgnored var openSettings: () -> Void = {}
    private let log: (String, [String: String]) -> Void

    init(center: GeminiCenter, chat: AgentChat, log: @escaping (String, [String: String]) -> Void) {
        self.center = center
        self.chat = chat
        self.log = log
        refreshHookStatus()
        // 채팅을 쓰는 동안 온 승인 카드로 입력칸을 덮지 않는다. 머리 줄의 대기 단추로 연다.
        observeContinuously({ [weak center] in _ = center?.pending }, onChange: { [weak self] in
            guard let self, self.chat.typing, self.center.displayedRequest != nil else { return }
            self.center.selectRequest(nil)
        })
        observeContinuously({ [weak center] in _ = center?.displayedRequest?.id }, onChange: { [weak self] in
            if self?.center.displayedRequest != nil { self?.chat.covered() }
        })
    }

    var cardAction: NotchCardAction? {
        guard center.displayedRequest == nil, chat.tab != .web else { return nil }
        if chat.tab == .threads {
            return NotchCardAction(title: String(localized: "\(center.brand.widget.chatName) 열기")) { [chat] in chat.threads?.open(nil) }
        }
        return NotchCardAction(title: String(localized: "\(center.brand.appName) 열기")) { [weak self] in self?.openApp() }
    }

    func makeExpandedView() -> AnyView { AnyView(GeminiPageView(widget: self)) }

    func start() {
        chat.start()
        refreshHookStatus()
    }

    func stop() { chat.stop() }

    func showApprovalCard(for id: UUID) {
        center.selectRequest(id)
    }

    func showSessionList() {
        center.selectRequest(nil)
    }

    func openApp(thread: String? = nil, isCLI: Bool = false) {
        center.brand.openApp(thread: thread, isCLI: isCLI, log: log)
    }

    private func refreshHookStatus() {
        switch center.brand {
        case .gemini: hooksInstalled = GeminiHookInstaller.analyze((try? Data(contentsOf: GeminiApp.hooksURL)) ?? Data()).isInstalled
        case .gpt: hooksInstalled = !HookInstaller.analyze((try? Data(contentsOf: CodexApp.hooksURL)) ?? Data(), hooks: CodexHook.hooks).oursInstalled.isEmpty
        }
    }
}

private struct GeminiPageView: View {
    let widget: GeminiWidget
    private var center: GeminiCenter { widget.center }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let request = center.displayedRequest {
                GeminiApprovalCard(
                    request: request,
                    row: center.rows.first { $0.id == request.event.conversationId },
                    center: center,
                    openApp: { widget.openApp(thread: request.event.conversationId) },
                    showList: { widget.showSessionList() }
                )
                .id(request.id)
                .appears(.settle)
            } else {
                VStack(spacing: 0) {
                    AgentTabBar(chat: widget.chat)
                    // Claude 의 두 목록처럼 나란한 쪽이 옆으로 밀리며 겹쳐 바뀐다.
                    ZStack(alignment: .top) {
                        switch widget.chat.tab {
                        case .threads: widget.chat.threads.map { ChatThreadList(threads: $0, active: widget.chat.active) }.appears(.panel(from: -40))
                        case .work: work.padding(H.claudePadding).appears(.panel(from: widget.chat.tabs.first == .work ? -40 : 40))
                        case .web: AgentChatScreen(chat: widget.chat).appears(.settle)
                        }
                    }
                }
                .appears(.settle)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.9))
    }

    @ViewBuilder private var work: some View {
        if isBlank {
            blank
        } else {
            VStack(alignment: .leading, spacing: H.claudeSpacing) {
                summaryHeader
                    .frame(height: H.claudeLimitsHeight)
                sessions
            }
        }
    }

    private var isBlank: Bool { center.rows.isEmpty && center.limits.isEmpty && center.usage.weekly.totalTokens == 0 }

    /// 아직 보일 것이 없을 때: 무엇이 여기 나오는지와, 훅이 없으면 설치하러 가는 길.
    private var blank: some View {
        VStack(spacing: 3) {
            Text(emptyText).fontWeight(.semibold)
            if widget.hooksInstalled {
                Text("작업을 시작하면 여기에 나옵니다").font(.system(size: 10)).foregroundStyle(.notchTertiary)
            } else {
                HStack(spacing: 6) {
                    Text("훅을 설치하면 승인도 노치에서 할 수 있습니다").font(.system(size: 10)).foregroundStyle(.notchTertiary)
                    Button("설정 열기") { widget.openSettings() }.buttonStyle(.notchChip)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) { openButton }
    }

    private var emptyText: String {
        center.databaseUnreadable ? String(localized: "\(center.brand.appName) 대화 기록을 읽지 못했습니다") : String(localized: "최근 \(center.brand.name) 세션이 없습니다")
    }

    private var summaryHeader: some View {
        let usage = center.usage
        return HStack(spacing: 10) {
            if !center.limits.isEmpty || usage.weekly.totalTokens > 0 {
                Group {
                    if center.limits.isEmpty {
                        HStack(spacing: 18) {
                            usageCell(label: String(localized: "5시간"), window: usage.fiveHour)
                            usageCell(label: String(localized: "주간"), window: usage.weekly)
                        }
                    } else {
                        ClaudeLimitsView(limits: center.limits)
                            .help(center.brand == .gpt ? String(localized: "이 Mac의 Codex가 마지막으로 답을 받은 때의 값") : String(localized: "이 Mac에서 쓴 토큰\n") + tokenDetail(String(localized: "5시간"), usage.fiveHour) + "\n" + tokenDetail(String(localized: "주간"), usage.weekly))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Claude 창의 기록 단추 자리(27)만큼 비워 두 창의 칸이 같은 곳에서 시작한다.
                .padding(.trailing, 27)
                .overlay(alignment: .trailing) { openButton }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusHeadline(approvals: center.pending.count,
                                        working: center.rows.filter { $0.status == .working }.count))
                        .fontWeight(.semibold)
                    Text(widget.hooksInstalled
                         ? "승인도 노치에서 할 수 있습니다"
                         : "설정 > \(center.brand.name)에서 훅을 설치하면 승인도 노치에서 할 수 있습니다")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.notchTertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                openButton
            }
        }
    }

    private var openButton: some View {
        Button {
            widget.openApp()
        } label: {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 11, weight: .semibold))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.notchSecondary)
        .help("\(center.brand.appName) 열기")
        .accessibilityLabel("\(center.brand.appName) 열기")
        .fixedSize()
    }

    private func usageCell(label: String, window: GeminiUsageWindow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(label).fontWeight(.semibold)
                Text("\(CompactText.count(window.directTokens)) 토큰")
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            Text("출력 \(CompactText.count(window.outputTokens)) · 캐시 \(CompactText.count(window.cacheReadTokens))")
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.notchTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help(tokenDetail(label, window) + String(localized: "\nAntigravity CLI(agy)에 로그인하면 요금제 한도가 보입니다"))
    }

    private func tokenDetail(_ label: String, _ window: GeminiUsageWindow) -> String {
        String(localized: "\(label) 신규 입력 \(CompactText.count(window.inputTokens)) · 출력 \(CompactText.count(window.outputTokens)) · 캐시 \(CompactText.count(window.cacheReadTokens))")
    }

    private func statusHeadline(approvals: Int, working: Int) -> String {
        if approvals > 0 { return String(localized: "승인을 기다리는 요청 \(approvals)건") }
        if working > 0 { return String(localized: "진행 중인 \(center.brand.name) 세션 \(working)개") }
        return center.rows.isEmpty ? String(localized: "\(center.brand.name) 세션") : String(localized: "최근 \(center.brand.name) 세션 \(center.rows.count)개")
    }

    @ViewBuilder private var sessions: some View {
        let rows = center.rows
        if rows.isEmpty {
            Text(emptyText)
                .foregroundStyle(.notchTertiary)
                .frame(maxWidth: .infinity, minHeight: H.claudeRowHeight, maxHeight: H.claudeRowHeight)
        } else {
            ClaudeScrollView(reservesScrollbar: false, peek: rows.count > H.claudeMaxRows ? H.claudePadding : 0,
                             more: { String(localized: "\(max(1, Int(($0 / H.claudeRowHeight).rounded())))개 더") }) {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        let req = center.pending.first { $0.event.conversationId == row.id }
                        GeminiSessionRowView(row: row, request: req, widget: widget)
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

private struct GeminiSessionRowView: View {
    let row: GeminiSessionRow
    let request: GeminiPendingRequest?
    let widget: GeminiWidget
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if let request {
                    widget.showApprovalCard(for: request.id)
                } else {
                    widget.openApp(thread: row.id, isCLI: row.isCLI)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.title).fontWeight(.semibold).lineLimit(1)
                    HStack(spacing: 0) {
                        GeminiChip(status: row.status, brand: widget.brand, inApp: request == nil)
                        if let since = row.workingSince { WorkTimeText(since: since, leading: 6) }
                        Text(verbatim: subtitle)
                            .padding(.leading, 6)
                            .font(.system(size: 10))
                            .foregroundStyle(.notchTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.985))
            .accessibilityHint(request != nil ? "승인 카드 열기" : "\(widget.brand.appName) 앱 열기")

            if let request {
                Button {
                    widget.showApprovalCard(for: request.id)
                } label: {
                    HStack(spacing: 4) {
                        Text("승인 열기").font(.system(size: 10.5, weight: .semibold))
                        OpeningChevron(active: hovering)
                    }
                    .foregroundStyle(.white.opacity(hovering ? 1 : 0.82))
                    .padding(.horizontal, H.claudeRowOutset)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.97))
                .fixedSize()
                .padding(.trailing, -H.claudeRowOutset) // 글자 끝을 줄 구분선 끝에 맞춘다.
                .accessibilityLabel("\(row.title) 승인 열기")
            } else if let ctx = row.context {
                let state = ctx.usedPercent >= 95 ? String(localized: ", 거의 가득 참") : (Double(ctx.usedPercent) >= SessionBoard.warningPercent ? String(localized: ", 높음") : "")
                VStack(alignment: .trailing, spacing: 8) {
                    // Claude 창과 같은 꼴: 쓴 % · 쓴 양 / 창 크기.
                    Text("\(ctx.usedPercent)% · \(CompactText.count(ctx.usedTokens)) / \(CompactText.count(ctx.windowTokens))")
                        .font(.system(size: 9.5))
                        .monospacedDigit()
                        .foregroundStyle(.notchSecondary)
                        .lineLimit(1)
                    ClaudeBar(percent: Double(ctx.usedPercent), minor: true)
                }
                .offset(y: -2)
                .frame(width: H.claudeContextWidth, alignment: .trailing)
                .help("이 대화가 쓴 컨텍스트 창 \(CompactText.count(ctx.usedTokens)) / \(CompactText.count(ctx.windowTokens)) · 잔여 \(CompactText.count(ctx.remainingTokens))")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("컨텍스트 \(ctx.usedPercent)%, \(CompactText.count(ctx.usedTokens)) / \(CompactText.count(ctx.windowTokens))\(state)")
            }
        }
        .frame(height: H.claudeRowHeight)
        .rowHighlight(hovering, outset: H.claudeRowOutset)
        .onHover { hovering = $0 }
    }

    private var subtitle: String {
        var parts: [String] = []
        switch row.status {
        case .failed(let at):
            parts.append(at.formatted(date: .omitted, time: .shortened) )
        case .done(let at):
            parts.append(at.formatted(date: .omitted, time: .shortened) )
            if let took = row.took.flatMap(WorkTime.text) { parts.append(String(localized: "\(took) 걸림")) }
        case .idle:
            parts.append(Self.relativeTime(row.lastModified))
        default:
            break
        }
        // 지금 하는 일이 먼저다. 폴더 이름이 길면 뒤가 잘린다.
        if let tool = row.tool { parts.append(GeminiApp.workLabel(tool)) }
        if let ws = row.workspaceName, ws != row.title { parts.append(ws) }
        if row.isCLI { parts.append("CLI") }
        if let model = row.model { parts.append(CodexApp.modelName(model)) }
        return parts.filter { !$0.isEmpty }.prefix(3).joined(separator: " · ") // 더 길면 끝이 잘려 하나도 안 읽힌다.
    }

    private static func relativeTime(_ date: Date) -> String {
        guard date > .distantPast else { return "" }
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return String(localized: "방금") }
        if seconds < 3600 { return String(localized: "\(seconds / 60)분 전") }
        if seconds < 86_400 { return String(localized: "\(seconds / 3600)시간 전") }
        return String(localized: "\(seconds / 86_400)일 전")
    }
}

/// Gemini 상태 칩.
struct GeminiChip: View {
    let status: GeminiSessionStatus
    let brand: AgentBrand
    /// 노치에서 답을 못 받아 앱의 승인 창으로 넘어갔다. 앱에서 이미 답했는지는 다음 소식이 와야 안다.
    var inApp = false

    var body: some View {
        let (style, color) = Self.style(status, brand)
        let label = inApp && status == .approval ? String(localized: "앱에서 확인") : style
        let calm = switch status { case .working, .done, .idle: true; default: false }
        StatusChip(label: label, base: color, needsYou: !calm, shimmers: status == .working)
    }

    static func style(_ status: GeminiSessionStatus, _ brand: AgentBrand) -> (String, Color) {
        switch status {
        case .approval: (String(localized: "승인 기다림"), brand.attention)
        case .working: (String(localized: "작업 중"), brand.working)
        case .failed: (String(localized: "오류로 멈춤"), .red)
        case .done: (String(localized: "끝남"), .green)
        case .idle(let stale): (stale ? String(localized: "오래됨") : String(localized: "쉬는 중"), Color(white: 0.72))
        }
    }
}
