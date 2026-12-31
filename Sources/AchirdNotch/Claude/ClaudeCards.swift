import AchirdCore
import SwiftUI

private typealias H = WidgetHeights

struct ClaudeQuestionDraft {
    var index = 0
    var selected: [String: Set<String>] = [:]
}

/// 선택된 요청의 카드. 칸 높이는 `ClaudeCardFit` 이 정하고 긴 내용은 칸 안에서 스크롤한다.
/// 결정 단추는 키 포커스를 받지 않는다(Return·Space 로 우연히 허용하지 않게). 데스크탑 단추는 링크만 열고 결정을 보내지 않는다.
struct ClaudeRequestCard: View {
    let request: PendingRequest
    let row: SessionRow?
    let center: ClaudeCenter
    let questionDraft: Binding<ClaudeQuestionDraft>
    let open: (String?, Bool) -> Void
    let showList: () -> Void
    var showContext: (() -> Void)? = nil
    /// 센터가 정한 무장 시각(`armedAt`: Claude 페이지가 지금 페이지가 된 뒤 `cardArmingDelay`)이 지나야 결정·선택 단추가 켜진다
    /// (R18·R19, 센터도 같은 시각으로 거른다). 페이지를 떠났다 돌아오면 센터가 시각을 새로 정하고 여기서도 다시 끈다.
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: H.cardSpacing) {
            switch request.summary.kind {
            case .approval: approval
            case .question: ClaudeQuestionCard(request: request, header: header, center: center, armed: armed,
                                               openDesktop: openDesktop, showContext: showContext, draft: questionDraft)
            case .summary: summary
            }
        }
        .padding(H.cardPadding)
        // 들어오는 동안 줄 하나만 제자리를 벗어나 남은 적이 있어(12-26), 카드 자리를 통째로 정한 뒤 안을 놓는다.
        .geometryGroup()
        .cardArming(until: center.armedAt(request.id), armed: $armed)
    }

    private func openDesktop() { open(row?.hostSessionId, true) }

    /// 같은 이름의 세션이 또 있을 때만 폴더를 붙인다(spec §5.5.2). 파일을 고치는 요청이면 경로를 쓴다. 폴더와 권한 모드는 도움말에 늘 있다.
    private func header(state: String, title: String, note: String?, path: String? = nil) -> CardHeader<some View> {
        let folder = request.event.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
        let session = row?.title ?? folder ?? "Claude Code"
        let twin = center.rows.contains { $0.id != request.event.sessionId && $0.title == session }
        let waiting = center.waitingRows.count
        return CardHeader(state: state, title: title, note: note, place: path ?? (twin && folder != session ? folder : nil),
                          list: waiting > 1 ? String(localized: "대기 \(waiting)") : String(localized: "대기 목록"), showList: showList) {
            ClaudeSessionLink(hostSessionId: row?.hostSessionId, open: { open(row?.hostSessionId, false) }) {
                Text(verbatim: session).lineLimit(1)
            }
            .buttonStyle(.plain)
            .help([session, request.event.cwd, request.event.permissionMode].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }

    // MARK: 승인

    @ViewBuilder private var approval: some View {
        let s = request.summary
        let what = ClaudeCardFit.heading(title: s.title, detail: s.detail)
        header(state: String(localized: "승인 대기"), title: what.title,
               note: s.editComparison?.replacesAll == true ? String(localized: "일치하는 곳 모두 변경") : what.note, path: what.path)
        ClaudeApprovalBody(bodyText: s.body, edit: s.editComparison.map { ($0.before, $0.after) },
                           titleLines: ClaudeCardFit.titleLines(what.title),
                           prompt: request.event.toolName == "Bash" ? ClaudeBubbleView.orange : nil)
        HStack(spacing: 8) {
            // 데스크탑 앱처럼 Claude Code 가 규칙을 제안한 요청에만 보인다.
            if request.event.permissionSuggestions != nil {
                ClaudeCardButton(title: String(localized: "이 세션에서 계속 허용"), kind: .outline) { center.choose(request.id, .allowForSession) }.disabled(!armed)
            }
            Spacer(minLength: 0)
            ClaudeCardButton(title: String(localized: "거절"), kind: .outline) { center.choose(request.id, .deny) }.disabled(!armed)
            ClaudeCardButton(title: String(localized: "이번만 허용"), kind: .filled) { center.choose(request.id, .allowOnce) }.disabled(!armed)
        }
        .frame(height: H.claudeButtonsHeight)
    }

    // MARK: 요약(노치에서 답할 수 없는 도구)

    @ViewBuilder private var summary: some View {
        let plan = ClaudeCardFit.plan(request)
        let body = plan ?? request.summary.body
        let what = ClaudeCardFit.heading(title: request.summary.title, detail: nil)
        header(state: String(localized: "데스크탑에서 답해야 함"), title: plan == nil ? what.title : String(localized: "계획 확인"), note: String(localized: "데스크탑에서 답해야 함"), path: what.note)
        ClaudeCodeBox(text: body, lines: ClaudeCardFit.codeLines(body))
        HStack {
            Spacer(minLength: 0)
            ClaudeCardButton(title: String(localized: "데스크탑에서 열기"), kind: .filled, action: openDesktop)
        }
        .frame(height: H.claudeButtonsHeight)
    }
}

/// 카드 머리: 하려는 일이나 질문 · 세션 줄. Claude 와 Gemini 카드가 함께 쓴다.
struct CardHeader<Session: View>: View {
    /// 화면에는 단추가 말하는 상태(승인 대기 등)를 VoiceOver 에 알린다.
    let state: String
    let title: String
    /// 도구 이름·고르는 방법. 세션 이름과 경로가 길어도 이 글은 줄지 않는다("샌드박스 없이 실행" 이 들어간다).
    let note: String?
    let place: String?
    let list: String
    let showList: () -> Void
    @ViewBuilder let session: Session

    var body: some View {
        let lines = ClaudeCardFit.titleLines(title)
        HStack(alignment: .top, spacing: H.cardSpacing) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: ClaudeCardFit.keepingWords(title))
                    .font(.system(size: lines > 2 ? 12 : 13, weight: .semibold))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(title)
                    .accessibilityLabel("\(state), \(title)")
                HStack(spacing: 8) {
                    session.foregroundStyle(.notchSecondary)
                    if let note, !note.isEmpty { Text(verbatim: note).lineLimit(1).layoutPriority(1) }
                    if let place { Text(verbatim: place).lineLimit(1).truncationMode(.middle).help(place) }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.notchTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(list, action: showList)
                .buttonStyle(.notchChip)
                .focusable(false)
                .fixedSize()
                .frame(height: 16)
        }
        .frame(height: H.cardHeader(titleLines: lines), alignment: .top)
    }
}

/// 승인 카드의 본문(변경 전·후 2열 비교 또는 명령 코드 칸). Claude 와 Gemini 승인 카드가 함께 쓴다.
struct ClaudeApprovalBody: View {
    let bodyText: String
    let edit: (before: String, after: String)?
    let titleLines: Int
    /// 셸 명령이면 앞에 붙는 `$` 의 색.
    var prompt: Color? = nil
    /// `-`·`+` 로 시작하는 줄이 바뀐 줄이다.
    var diff = false

    var body: some View {
        if let edit {
            let lines = ClaudeCardFit.editLines(edit.before, edit.after)
            HStack(alignment: .top, spacing: 8) {
                editColumn(String(localized: "변경 전"), text: edit.before, color: .red, lines: lines)
                editColumn(String(localized: "변경 후"), text: edit.after, color: .green, lines: lines)
            }
        } else {
            ClaudeCodeBox(text: bodyText, lines: ClaudeCardFit.codeLines(bodyText, prompt: prompt != nil),
                          visible: H.cardCommandLines(titleLines: titleLines), prompt: prompt, diff: diff)
        }
    }

    private func editColumn(_ title: String, text: String, color: Color, lines: Int) -> some View {
        let empty = text.isEmpty ? String(localized: " · 빈 문자열") : (text.allSatisfy(\.isWhitespace) ? String(localized: " · 공백만") : "")
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title + empty)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.notchTertiary)
                .frame(height: ClaudeCardFit.editCaption, alignment: .top)
            ClaudeCodeBox(text: text, lines: lines, tint: color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// 카드가 보이기 시작한 뒤 `armedAt` 시각이 지나야 결정 단추를 켠다.
    func cardArming(until armedAt: Date?, armed: Binding<Bool>) -> some View {
        task(id: armedAt) {
            armed.wrappedValue = false
            guard let armedAt else { return }
            try? await Task.sleep(for: .seconds(max(0, armedAt.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            armed.wrappedValue = true
        }
    }
}

/// 질문 카드: 질문을 차례로 보이고, 고른 답을 모아 보낸다. 질문 하나·하나 고르기면 고르는 즉시 보낸다.
/// 모든 질문에 답이 있어야 [보내기] 가 켜진다(센터도 모자란 답은 무시한다, R7). 답할 수 없는 모양이면 데스크탑 단추만.
private struct ClaudeQuestionCard<Session: View>: View {
    let request: PendingRequest
    let header: (_ state: String, _ title: String, _ note: String?, _ path: String?) -> CardHeader<Session>
    let center: ClaudeCenter
    let armed: Bool
    let openDesktop: () -> Void
    let showContext: (() -> Void)?
    @Binding var draft: ClaudeQuestionDraft

    var body: some View {
        if let questions = ClaudeQuestionForm.questions(request.event.toolInput) {
            let index = min(draft.index, questions.count - 1)
            let q = questions[index]
            // 질문마다 높이가 달라도 카드와 아래 줄은 움직이지 않는다. 고른 표시가 보인 채 흐려지며 다음 질문과 겹쳐 바뀐다.
            ZStack(alignment: .top) {
                VStack(alignment: .leading, spacing: H.cardSpacing) {
                    header(String(localized: "질문"), q.text, [questions.count > 1 ? "\(index + 1)/\(questions.count)" : nil,
                                           q.multiSelect ? String(localized: "여러 개 고르기") : nil].compactMap { $0 }.joined(separator: "  "), nil)
                    options(q, questions: questions)
                }
                .id(index)
                .appears(.settle)
            }
            .frame(height: ClaudeCardFit.questionBody(questions), alignment: .top)
            footer(questions)
        } else {
            header(String(localized: "질문"), String(localized: "데스크탑에서 답해야 하는 질문"), String(localized: "노치에서 답할 수 없음"), nil)
            ClaudeCodeBox(text: request.summary.body, lines: ClaudeCardFit.codeLines(request.summary.body))
            footer(nil)
        }
    }

    private func options(_ q: ClaudeQuestion, questions: [ClaudeQuestion]) -> some View {
        let nameWidth = ClaudeCardFit.optionNameWidth(q)
        return ClaudeScrollView(reservesScrollbar: false) {
            VStack(spacing: H.cardOptionSpacing) {
                ForEach(q.options, id: \.label) { option in
                    ClaudeOptionRow(option: option, nameWidth: nameWidth, multiSelect: q.multiSelect,
                                    isOn: draft.selected[q.text]?.contains(option.label) == true) {
                        pick(option.label, in: q, questions: questions)
                    }
                }
            }
        }
        .frame(height: ClaudeCardFit.optionsHeight(q, among: questions))
        .disabled(!armed)
        .animation(Ease.out(0.15)) { $0.opacity(armed ? 1 : 0.5) }
    }

    private func footer(_ questions: [ClaudeQuestion]?) -> some View {
        HStack(spacing: 0) {
            if let showContext { ClaudeCardButton(title: String(localized: "앞 대화 보기"), kind: .text, action: showContext) }
            if questions != nil { ClaudeCardButton(title: String(localized: "데스크탑에서 답하기"), kind: .text, action: openDesktop) }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if let questions, draft.index > 0 {
                    ClaudeCardButton(title: String(localized: "이전"), kind: .outline) { draft.index = min(draft.index, questions.count - 1) - 1 }
                }
                if let questions, draft.index < questions.count - 1 {
                    // 답을 고르면 채운 단추로 바뀐다. 고르지 않고 뒤 질문을 먼저 볼 수도 있다.
                    ClaudeCardButton(title: String(localized: "다음"), kind: draft.selected[questions[draft.index].text]?.isEmpty == false ? .filled : .outline) { draft.index += 1 }
                } else if let questions, ClaudeCardFit.needsSend(questions) {
                    let answers = ClaudeQuestionForm.answers(questions, selected: draft.selected)
                    ClaudeCardButton(title: String(localized: "보내기"), kind: .filled) { if let answers { center.choose(request.id, .answer(answers)) } }
                        .disabled(answers == nil || !armed)
                }
                if questions == nil { ClaudeCardButton(title: String(localized: "데스크탑에서 답하기"), kind: .filled, action: openDesktop) }
            }
        }
        .padding(.leading, -ClaudeCardButton.textInset) // 글자 단추가 제목과 같은 줄에 선다.
        .frame(height: ClaudeCardFit.questionFooter(questions))
    }

    private func pick(_ label: String, in q: ClaudeQuestion, questions: [ClaudeQuestion]) {
        if q.multiSelect {
            draft.selected[q.text, default: []].formSymmetricDifference([label])
            return
        }
        draft.selected[q.text] = [label]
        if !ClaudeCardFit.needsSend(questions), let answers = ClaudeQuestionForm.answers(questions, selected: draft.selected) {
            center.choose(request.id, .answer(answers))
        } else if draft.index < questions.count - 1 {
            draft.index += 1
        }
    }
}

/// 선택지 한 줄. 이름과 설명이 한 줄에 들면 설명을 이름 열 바로 옆에 맞추고, 하나라도 길면 모두 이름 아래에 둔다.
private struct ClaudeOptionRow: View {
    let option: ClaudeQuestion.Option
    let nameWidth: CGFloat?
    let multiSelect: Bool
    let isOn: Bool
    let pick: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ClaudeCardButton.radius, style: .continuous)
        Button(action: pick) {
            HStack(spacing: 8) {
                if multiSelect { DrawnCheckbox(isOn: isOn) }
                if let nameWidth {
                    HStack(alignment: .firstTextBaseline, spacing: ClaudeCardFit.optionGap) {
                        name.frame(width: nameWidth, alignment: .leading)
                        detail
                    }
                } else {
                    VStack(alignment: .leading, spacing: 1) { name; detail }
                }
                Spacer(minLength: 0)
                if isOn, !multiSelect {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).accessibilityHidden(true)
                }
            }
            .frame(height: nameWidth == nil ? H.cardTallOptionHeight : H.cardOptionHeight)
            .padding(.horizontal, ClaudeCodeBox.inset)
            .background(shape.fill(.white.opacity(isOn ? 0.2 : hovering && isEnabled ? 0.15 : 0.07)))
            .contentShape(shape)
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .focusable(false)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var name: some View {
        Text(verbatim: option.label).font(.system(size: 11.5, weight: .medium)).lineLimit(1).help(option.label)
    }

    @ViewBuilder private var detail: some View {
        if let d = option.description, !d.isEmpty {
            Text(verbatim: d).font(.system(size: 10.5)).foregroundStyle(.notchSecondary).lineLimit(1).help(d)
        }
    }
}

/// 요청 본문(명령·파일 내용·요약). `visible` 줄까지 보이고 넘치면 스크롤하며, 글자를 고를 수 있다.
struct ClaudeCodeBox: View {
    static let radius: CGFloat = 9
    nonisolated static let inset: CGFloat = 10

    let text: String
    let lines: Int
    var visible = H.cardCodeLines
    /// 변경 전·후 색.
    var tint: Color? = nil
    var prompt: Color? = nil
    var diff = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        let more = lines > visible ? H.cardMoreHeight : 0
        ClaudeScrollView(countedLine: 13) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if let prompt {
                    Text(verbatim: "$").foregroundStyle(prompt).frame(width: ClaudeCardFit.promptWidth, alignment: .leading).accessibilityHidden(true)
                }
                (diff ? Text(Self.colored(text)) : Text(verbatim: text.isEmpty ? " " : text))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
                .font(.system(size: 10.5, design: .monospaced))
                .padding(.leading, Self.inset)
                .padding(.vertical, 7)
        }
        .frame(height: H.cardCode(lines: lines, visible: visible) - more)
        .padding(.bottom, more)
        .background(shape.fill(tint.map { $0.opacity(0.14) } ?? Color.white.opacity(0.07)))
    }

    /// 빠진 줄은 붉게, 들어온 줄은 푸르게. 앞의 `-`·`+` 가 남아 있어 색을 구분하지 못해도 읽힌다.
    private static func colored(_ text: String) -> AttributedString {
        var all = AttributedString()
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var part = AttributedString((i > 0 ? "\n" : "") + line)
            if line.first == "-" { part.foregroundColor = Color.red.mix(with: .white, by: 0.45) }
            if line.first == "+" { part.foregroundColor = Color.green.mix(with: .white, by: 0.45) }
            all += part
        }
        return all
    }
}

/// 카드 칸 높이. 카드와 페이지 높이(`preferredHeight`)가 같은 값을 쓴다.
enum ClaudeCardFit {
    static let pageWidth: CGFloat = 440
    private static let width = pageWidth - 2 * H.claudePadding
    private static let cardWidth = pageWidth - 2 * H.cardPadding
    static let editCaption: CGFloat = 15
    static let optionGap: CGFloat = 12
    static let promptWidth: CGFloat = 14

    private static let fileVerbs = ["Edit": String(localized: "수정"), "edit_file": String(localized: "수정"), "NotebookEdit": String(localized: "수정"), "Write": String(localized: "쓰기"), "write_file": String(localized: "쓰기")]

    /// 하려는 일(설명)을 제목으로 올리고 도구 이름은 세션 줄로 내린다. 설명 자리에 경로가 오면 파일 요청이라 "이름 수정" 으로 쓰고 경로는 폴더만 남긴다.
    static func heading(title: String, detail: String?) -> (title: String, note: String?, path: String?) {
        if let tool = MCPToolName(title) { return (tool.tool, tool.note, nil) }
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else {
            return (["Bash", "run_command"].contains(title) ? String(localized: "명령 실행") : title, nil, nil)
        }
        if detail.hasPrefix("/") || detail.hasPrefix("~") {
            let path = detail as NSString
            let folder = (path.deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            guard let mark = title.range(of: " · "), let verb = fileVerbs[String(title[..<mark.lowerBound])] else {
                return (title, nil, path.abbreviatingWithTildeInPath)
            }
            return ("\(title[mark.upperBound...]) \(verb)", nil, folder)
        }
        return (detail, ["Bash", "run_command"].contains(title) ? nil : title, nil) // 셸 명령은 본문의 `$` 가 도구 이름을 대신한다.
    }

    /// 제목 줄 수(1~3). 세 줄이면 한 단계 작은 글자를 쓴다. 오른쪽 목록 단추 자리 58 을 비운다.
    static func titleLines(_ title: String) -> Int {
        min(3, lines(keepingWords(title), font: .systemFont(ofSize: 13, weight: .semibold), width: cardWidth - H.cardSpacing - 58))
    }

    /// 한글 낱말 가운데서 줄이 바뀌지 않게 글자 사이에 붙임표(U+2060)를 넣는다. 띄어쓰기에서만 바뀐다.
    static func keepingWords(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false).map { word in
            // 긴 주소·경로는 아무 데서나 끊겨야 한다.
            word.count > 16 ? String(word) : word.map(String.init).joined(separator: "\u{2060}")
        }.joined(separator: " ")
    }

    /// 계획 확인 요청이면 계획 전문. 첫 줄만으로는 무엇을 확인하라는지 알 수 없다.
    static func plan(_ request: PendingRequest) -> String? {
        guard request.event.toolName == "ExitPlanMode", let plan = request.event.toolInput?["plan"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !plan.isEmpty else { return nil }
        return plan
    }

    static func codeLines(_ text: String, prompt: Bool = false) -> Int {
        lines(text, font: .monospacedSystemFont(ofSize: 10.5, weight: .regular), width: cardWidth - ClaudeCodeBox.inset - (prompt ? promptWidth : 0) - answerScrollbar)
    }

    /// 변경 전·후 칸은 같은 높이로 둔다.
    static func editLines(_ before: String, _ after: String) -> Int {
        let column = (cardWidth - 8) / 2 - ClaudeCodeBox.inset - answerScrollbar
        return [before, after].map { lines($0, font: .monospacedSystemFont(ofSize: 10.5, weight: .regular), width: column) }.max() ?? 1
    }

    /// 승인 카드 높이. Claude 와 Gemini 가 함께 쓴다.
    static func approval(title: String, detail: String?, body: String, edit: (before: String, after: String)?, shell: Bool) -> CGFloat {
        let title = titleLines(heading(title: title, detail: detail).title)
        return H.card(header: H.cardHeader(titleLines: title),
               body: edit.map { editCaption + H.cardCode(lines: editLines($0.before, $0.after)) }
                   ?? H.cardCode(lines: codeLines(body, prompt: shell), visible: H.cardCommandLines(titleLines: title)),
               footer: H.claudeButtonsHeight)
    }

    static func height(of request: PendingRequest) -> CGFloat {
        let s = request.summary
        switch s.kind {
        case .approval:
            return approval(title: s.title, detail: s.detail, body: s.body, edit: s.editComparison.map { ($0.before, $0.after) }, shell: request.event.toolName == "Bash")
        case .question:
            guard let questions = ClaudeQuestionForm.questions(request.event.toolInput) else { fallthrough }
            return 2 * H.cardPadding + questionBody(questions) + H.cardSpacing + questionFooter(questions)
        case .summary:
            return H.card(header: H.cardHeader(titleLines: s.kind == .question || plan(request) != nil ? 1 : titleLines(heading(title: s.title, detail: nil).title)),
                          body: H.cardCode(lines: codeLines(plan(request) ?? s.body)), footer: H.claudeButtonsHeight)
        }
    }

    static func needsSend(_ questions: [ClaudeQuestion]) -> Bool { questions.count > 1 || questions[0].multiSelect }

    /// 채운 단추가 없으면 글자 높이만 쓴다.
    static func questionFooter(_ questions: [ClaudeQuestion]?) -> CGFloat {
        questions.map(needsSend) == false ? H.cardLinksHeight : H.claudeButtonsHeight
    }

    /// 머리 + 선택지. 질문이 여럿이면 가장 높은 질문에 맞춘다.
    static func questionBody(_ questions: [ClaudeQuestion]) -> CGFloat {
        questions.map { H.cardHeader(titleLines: titleLines($0.text)) + H.cardSpacing + optionsHeight($0, among: questions) }.max() ?? 0
    }

    static func optionsHeight(_ q: ClaudeQuestion, among questions: [ClaudeQuestion]) -> CGFloat {
        min(H.cardOptions(q.options.count, tall: optionNameWidth(q) == nil),
            H.cardBodyLimit(header: H.cardHeader(titleLines: titleLines(q.text)), footer: questionFooter(questions)))
    }

    /// 이름 열의 폭. 설명이 한 줄에 다 들지 않는 선택지가 있으면 nil(설명을 이름 아래에 둔다).
    static func optionNameWidth(_ q: ClaudeQuestion) -> CGFloat? {
        func text(_ s: String, _ font: NSFont) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1 }
        let names = q.options.map { text($0.label, .systemFont(ofSize: 11.5, weight: .medium)) }.max() ?? 0
        let details = q.options.map { text($0.description ?? "", .systemFont(ofSize: 10.5)) }.max() ?? 0
        // 줄 안쪽 여백과 체크 표시(20) 자리를 뺀다. 설명이 하나도 없으면 이름만 한 줄로 둔다.
        let room = cardWidth - 2 * ClaudeCodeBox.inset - 20
        if details <= 1 { return min(names, room) }
        return names + optionGap + details <= room ? names : nil
    }

    static let answerSize: CGFloat = 12
    static let answerLineSpacing: CGFloat = 3
    static let answerScrollbar: CGFloat = 10

    /// 읽을 답의 높이. 화면과 같은 글꼴로 잰다.
    static func answer(_ body: AttributedString) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = answerLineSpacing
        let measured = NSMutableAttributedString()
        // 상한을 넘는 긴 답은 앞부분만 재도 답이 같다.
        let sample = body[..<(body.characters.index(body.startIndex, offsetBy: 1500, limitedBy: body.endIndex) ?? body.endIndex)]
        for run in sample.runs {
            let intent = run.inlinePresentationIntent ?? []
            let font: NSFont = run.font != nil ? .systemFont(ofSize: 4)
                : intent.contains(.code) ? .monospacedSystemFont(ofSize: answerSize, weight: .regular)
                : .systemFont(ofSize: answerSize, weight: intent.contains(.stronglyEmphasized) ? .bold : .regular)
            measured.append(NSAttributedString(string: String(sample[run.range].characters), attributes: [.font: font, .paragraphStyle: paragraph]))
        }
        return measured.boundingRect(with: CGSize(width: width - answerScrollbar, height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
    }

    private static func lines(_ text: String, font: NSFont, width: CGFloat) -> Int {
        // 상한을 넘는 긴 글은 앞부분만 재도 답이 같다.
        let sample = String(text.prefix(800))
        let box = (sample as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let line = (String(localized: "가A") as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return max(1, Int((box.height / max(line.height, 1)).rounded(.up)))
    }
}

/// 카드 단추: 글자만 · 회색 · 채움. 키 포커스를 받지 않는다(기본 단추·Return 동작 없음).
struct ClaudeCardButton: View {
    enum Kind { case text, outline, filled }
    /// 글자 단추의 안쪽 여백. 글자가 본문 상자 안 글자와 같은 줄에 선다.
    static let textInset = ClaudeCodeBox.inset
    static let radius: CGFloat = 8

    let title: String
    let kind: Kind
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        Button(action: action) {
            Text(title)
                .font(.system(size: kind == .text ? 11 : 11.5, weight: kind == .text ? .medium : .semibold))
                .lineLimit(1)
                .padding(.horizontal, kind == .text ? Self.textInset : 14)
                .frame(height: H.claudeButtonsHeight)
                .foregroundStyle(textColor)
                .background(shape.fill(backgroundColor))
                .contentShape(shape)
                .animation(reduceMotion ? nil : Ease.out(0.15), value: isEnabled)
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .focusable(false)
        .fixedSize()
        .onHover { hovering = $0 }
    }

    /// 꺼진 단추도 글자는 읽혀야 한다: 채움을 빼고 글자를 남긴다.
    private var textColor: Color {
        guard isEnabled else { return .white.opacity(kind == .filled ? 0.8 : 0.6) }
        return kind == .filled ? .black : .white.opacity(kind == .text ? (hovering ? 1 : 0.78) : 0.94)
    }

    private var backgroundColor: Color {
        guard isEnabled else { return .white.opacity(kind == .filled ? 0.12 : kind == .text ? 0 : 0.07) }
        return switch kind {
        case .filled: .white.opacity(hovering ? 1 : 0.92)
        case .outline: .white.opacity(hovering ? 0.2 : 0.13)
        case .text: .white.opacity(hovering ? 0.1 : 0)
        }
    }
}

/// 누르면 데스크탑 세션을 여는 제목. 열 곳이 없으면 글자만 둔다(꺼진 단추로 두면 제목이 둘째 줄보다 흐려진다).
struct ClaudeSessionLink<Title: View>: View {
    let hostSessionId: String?
    let open: () -> Void
    @ViewBuilder let title: Title

    var body: some View {
        if hostSessionId.flatMap(ClaudeDeepLink.url(hostSessionId:)) != nil {
            Button(action: open) { title }.accessibilityHint("Claude 데스크탑에서 세션 열기")
        } else {
            title
        }
    }
}
