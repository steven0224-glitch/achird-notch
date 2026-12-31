import AchirdCore
import SwiftUI

/// 채팅을 띄울 수 있는 AI 페이지. 컨트롤러가 위성을 누르면 작업 목록으로 돌린다.
@MainActor protocol ChatHosting: NotchWidget { var chat: AgentChat { get } }

/// AI 페이지의 위쪽 줄: 화면 전환과 웹 채팅 단추. 화면이 하나뿐이면 없다.
struct AgentTabBar: View {
    let chat: AgentChat
    @Namespace private var chosen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if chat.tabs.count > 1 {
            HStack(spacing: 2) {
                ForEach(chat.tabs, id: \.self) { tab($0) }
                Spacer(minLength: 0)
                if chat.tab == .web {
                    if chat.loading { ProgressView().controlSize(.mini).padding(.trailing, 4).accessibilityLabel("불러오는 중") }
                    tool("square.and.pencil", "새 채팅", action: chat.newChat)
                    tool("arrow.clockwise", "다시 불러오기", action: chat.reload)
                    tool("safari", "기본 브라우저에서 열기", action: chat.openInBrowser)
                }
            }
            .animation(reduceMotion ? nil : NotchMotion.page, value: chat.tab)
            .padding(.horizontal, 6)
            .frame(height: WidgetHeights.chatBarHeight)
            .padding(.bottom, chat.tab == .web ? 0 : WidgetHeights.chatListBar - WidgetHeights.chatBarHeight)
        }
    }

    private func tab(_ tab: AgentTab) -> some View {
        let on = chat.tab == tab
        return Button { chat.show(tab) } label: {
            Text(verbatim: chat.title(tab))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(on ? 1 : 0.65))
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background {
                    if on { Capsule().fill(.white.opacity(0.17)).matchedGeometryEffect(id: "tab", in: chosen) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle(scale: 0.96))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tool(_ symbol: String, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.notchSecondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(Text(title))
        .accessibilityLabel(Text(title))
    }
}

/// 채팅 웹 화면. 페이지가 보인 뒤에 만든다(넘기다 지나치는 페이지는 만들지 않는다).
struct AgentChatScreen: View {
    let chat: AgentChat
    @Environment(\.notchPageShown) private var pageShown

    var body: some View {
        ZStack {
            Color.black.opacity(chat.ready ? 1 : 0)
            if let web = chat.web { WebHost(web: web).opacity(chat.ready && chat.problem == nil ? 1 : 0) }
            if let problem = chat.problem {
                VStack(spacing: 8) {
                    Text("채팅 화면을 열지 못했습니다").fontWeight(.semibold)
                    Text(verbatim: problem).font(.system(size: 10)).foregroundStyle(.notchSecondary).multilineTextAlignment(.center)
                    Button("다시 시도", action: chat.reload).buttonStyle(.notchChip)
                }
                .padding(24)
            } else if !chat.ready {
                Text("채팅 화면을 여는 중").foregroundStyle(.notchTertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if let note = chat.note {
                Text(verbatim: note)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: NotchTheme.innerCornerRadius, style: .continuous).fill(Color(white: 0.2)))
                    .padding(8)
                    .appears(.toast)
            }
        }
        .task(id: pageShown && chat.active) {
            guard pageShown, chat.active else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return } // 펼침이 끝난 뒤 만들어 움직임이 끊기지 않는다.
            chat.load()
        }
    }

    private struct WebHost: NSViewRepresentable {
        let web: ChatWebView
        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ view: NSView, context: Context) {
            guard web.superview !== view else { return }
            web.frame = view.bounds
            web.autoresizingMask = [.width, .height]
            view.addSubview(web)
        }
    }
}

/// ChatGPT·Gemini 앱에서 나눈 채팅. 코딩 작업 줄과 같은 모양이고, 누르면 앱에서 그 대화가 열린다.
struct ChatThreadList: View {
    let threads: ChatThreads
    /// 노치가 이 페이지를 펼쳐 두었다.
    let active: Bool
    @Environment(\.notchPageShown) private var pageShown
    private typealias H = WidgetHeights
    private var app: String { threads.ai.chatName }

    var body: some View {
        let rows = threads.rows
        VStack(spacing: 0) {
            if rows.isEmpty {
                Text("\(app) 앱에서 나눈 채팅이 여기에 나옵니다")
                    .foregroundStyle(.notchTertiary)
                    .frame(maxWidth: .infinity, minHeight: H.claudeRowHeight, maxHeight: H.claudeRowHeight)
            } else {
                ClaudeScrollView(reservesScrollbar: false, peek: rows.count > H.chatMaxRows ? H.claudePadding : 0,
                                 more: { String(localized: "\(max(1, Int(($0 / H.claudeRowHeight).rounded())))개 더") }) {
                    VStack(spacing: 0) {
                        ForEach(rows) { row in
                            Row(row: row, app: app) { threads.open(row) }
                                .overlay(alignment: .top) { if row.id != rows.first?.id { RowDivider() } }
                        }
                    }
                    .padding(.horizontal, H.claudeRowOutset)
                }
                .padding(.horizontal, -H.claudeRowOutset)
                .frame(height: H.claudeRowHeight * CGFloat(min(rows.count, H.chatMaxRows)))
                if threads.needsTitles {
                    Text(AXIsProcessTrusted() ? "Gemini 앱 창을 띄워 두면 제목을 읽어 옵니다" : "\(PermissionKind.accessibility.title) 권한을 허용하면 Gemini 제목을 읽어 옵니다")
                        .font(.system(size: 10)).foregroundStyle(.notchTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: H.chatHintHeight, alignment: .bottom)
                }
            }
        }
        .padding(H.claudePadding)
        .task(id: pageShown && active) {
            guard pageShown, active else { return }
            // 펼쳐 둔 동안 앱에서 새로 나눈 채팅이 따라온다. 파일이 그대로면 읽지 않는다.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                threads.refresh()
            }
        }
    }

    private struct Row: View {
        let row: ChatThread
        let app: String
        let open: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: open) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: row.title ?? String(localized: "\(app) 채팅")).fontWeight(.semibold).lineLimit(1)
                        Text(verbatim: ChatThread.when(row.updated)).font(.system(size: 10)).monospacedDigit().foregroundStyle(.notchTertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    OpeningChevron(active: hovering).foregroundStyle(.white.opacity(hovering ? 1 : 0.4))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.985))
            .accessibilityHint("\(app)에서 이 대화 열기")
            .frame(height: H.claudeRowHeight)
            .rowHighlight(hovering, outset: H.claudeRowOutset)
            .onHover { hovering = $0 }
        }
    }
}
