import AchirdCore
import SwiftUI

private typealias H = WidgetHeights

/// Antigravity `PreToolUse`·Codex `PermissionRequest` 승인 카드. `ClaudeRequestCard` 와 같은 높이 규격과 0.35초 무장 지연을 쓴다.
struct GeminiApprovalCard: View {
    let request: GeminiPendingRequest
    let row: GeminiSessionRow?
    let center: GeminiCenter
    let openApp: () -> Void
    let showList: () -> Void
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: H.cardSpacing) {
            // 답 없이 앱으로 넘어가기 전 30초부터 남은 시간을 보인다.
            TimelineView(.explicit([.now] + (0...30).map { request.deadline.addingTimeInterval(Double($0 - 30)) })) { context in
                header(left: request.deadline.timeIntervalSince(context.date))
            }
            ClaudeApprovalBody(bodyText: request.summary.body, edit: request.summary.editComparison.map { ($0.before, $0.after) },
                               titleLines: ClaudeCardFit.titleLines(ClaudeCardFit.heading(title: request.summary.title, detail: request.summary.detail).title),
                               prompt: request.isShell ? center.brand.attention : nil, diff: request.summary.isDiff)
            HStack(spacing: 0) {
                if allowsForSession {
                    ClaudeCardButton(title: String(localized: "이 세션에서 계속 허용"), kind: .outline) {
                        center.choose(request.id, .allowForSession)
                    }
                    .disabled(!armed)
                }
                ClaudeCardButton(title: String(localized: "앱에서 결정"), kind: .text) {
                    center.choose(request.id, .askInApp)
                    openApp()
                }
                .disabled(!armed)
                .help("답하지 않고 112초가 지나도 \(center.brand.appName) 앱의 승인 창으로 넘어갑니다")
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    ClaudeCardButton(title: String(localized: "거절"), kind: .outline) {
                        center.choose(request.id, .deny)
                    }
                    .disabled(!armed)
                    ClaudeCardButton(title: String(localized: "이번만 허용"), kind: .filled) {
                        center.choose(request.id, .allowOnce)
                    }
                    .disabled(!armed)
                }
            }
            .padding(.leading, !allowsForSession ? -ClaudeCardButton.textInset : 0) // 글자 단추가 제목과 같은 줄에 선다.
            .frame(height: H.claudeButtonsHeight)
        }
        .padding(H.cardPadding)
        .geometryGroup() // `ClaudeRequestCard` 와 같은 이유.
        .cardArming(until: center.armedAt(request.id), armed: $armed)
    }

    /// Codex 는 샌드박스 밖 명령만 물어 도구째로 계속 허용하면 너무 넓다. 그 선택은 앱의 승인 창에 있다.
    private var allowsForSession: Bool { center.brand == .gemini && request.event.toolName != nil }

    private func header(left: TimeInterval) -> some View {
        let s = request.summary
        let folder = request.event.workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent }
        let session = row?.title ?? folder ?? center.brand.name
        let what = ClaudeCardFit.heading(title: s.title, detail: s.detail)
        let twin = center.rows.contains { $0.id != row?.id && $0.title == session }
        let waiting = center.pending.count
        let seconds = Int(left.rounded(.up))
        return CardHeader(state: String(localized: "승인 대기"), title: what.title,
                          note: seconds <= 30 ? [what.note, String(localized: "\(max(0, seconds))초 뒤 앱으로 넘어감")].compactMap { $0 }.joined(separator: " · ") : what.note,
                          place: what.path ?? s.place ?? (twin && folder != session ? folder : nil),
                          list: waiting > 1 ? String(localized: "대기 \(waiting)") : String(localized: "세션 목록"), showList: showList) {
            Button(action: openApp) { Text(verbatim: session).lineLimit(1) }
                .buttonStyle(.plain)
                .accessibilityHint("\(center.brand.appName) 앱 열기")
                .help([session, request.event.workspacePath, request.event.modelName.map(CodexApp.modelName)].compactMap { $0 }.joined(separator: "\n"))
        }
    }
}
