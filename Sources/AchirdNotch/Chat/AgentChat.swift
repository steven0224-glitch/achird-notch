import AchirdCore
import AppKit
import Observation
import WebKit

/// AI 페이지의 화면 전환(대화 목록·코딩 작업·웹 채팅)과, 그 회사의 채팅 웹 화면(ChatGPT·Claude·Gemini). 로그인은 사용자가 화면에서 직접 하고, 앱은 화면의 내용이나 쿠키를 읽지 않는다.
/// 화면은 처음 볼 때 만들고, 접힌 채 `idleLimit` 이 지나면 내려 메모리를 돌려준다(다음에 보던 주소를 다시 연다).
@MainActor @Observable
final class AgentChat: NSObject {
    @ObservationIgnored private let ai: WidgetID
    @ObservationIgnored let site: ChatSite
    /// 앱에서 나눈 채팅 목록(ChatGPT·Gemini).
    @ObservationIgnored let threads: ChatThreads?
    @ObservationIgnored private let home: () -> AgentTab
    @ObservationIgnored private let setHold: (NotchHold, Bool) -> Void
    @ObservationIgnored private let shrinkToContent: () -> Void

    private(set) var web: ChatWebView?
    /// 첫 화면이 그려졌다.
    private(set) var ready = false
    private(set) var loading = false
    private(set) var problem: String?
    /// 화면 위에 잠깐 뜨는 안내.
    private(set) var note: String?
    /// 화면이 키 입력을 받는 중. 그동안 노치를 붙잡고 새 승인 카드로 덮지 않는다.
    private(set) var typing = false
    private(set) var active = false
    /// 사용자가 고른 화면. 접으면 설정에서 정한 첫 화면으로 돌아간다.
    private var chosen: AgentTab?

    @ObservationIgnored private var lastURL: URL?
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var reset: Task<Void, Never>?
    @ObservationIgnored private var noteTimer: Task<Void, Never>?
    private static let idleLimit: Duration = .seconds(600)

    /// 웹 채팅은 설정에서 첫 화면으로 고른 때만 있다.
    var tabs: [AgentTab] { (threads?.exists == true ? [.threads] : []) + [.work] + (home() == .web ? [.web] : []) }
    var tab: AgentTab {
        let tabs = tabs
        return [chosen, home()].lazy.compactMap { $0 }.first(where: tabs.contains) ?? .work
    }

    /// 탭과 페이지 머리에 쓰는 이름. 앱의 채팅과 웹 채팅이 함께 있으면 웹 쪽에 표시를 붙인다.
    func title(_ tab: AgentTab) -> String {
        switch tab {
        case .work: ai.title
        case .threads: ai.chatName
        case .web: threads?.exists == true ? String(localized: "\(ai.chatName) 웹") : ai.chatName
        }
    }

    init(_ ai: WidgetID, home: @escaping () -> AgentTab, setHold: @escaping (NotchHold, Bool) -> Void, shrinkToContent: @escaping () -> Void) {
        self.ai = ai
        site = ChatSite(ai)
        self.home = home
        threads = ChatThreads(ai)
        self.setHold = setHold
        self.shrinkToContent = shrinkToContent
    }

    /// 작업 목록은 `work` 에 전환 줄을 더한 높이.
    func height(work: CGFloat) -> CGFloat {
        switch tab {
        case .work: work + (tabs.count > 1 ? WidgetHeights.chatListBar : 0)
        case .threads: WidgetHeights.chatThreads(rows: threads?.rows.count ?? 0, hint: threads?.needsTitles == true)
        case .web: WidgetHeights.chat
        }
    }

    func start() {
        reset?.cancel()
        idle?.cancel()
        if !tabs.contains(.web) { unload() }
        threads?.refresh()
        active = true
    }

    func stop() {
        active = false
        // 다른 페이지로 넘어가면 글자를 더 받지 않는다. 쥔 채로 두면 노치가 접히지 않는다.
        if typing { web?.window?.makeFirstResponder(nil) }
        // 접히는 동안(약 0.4초)은 보던 화면을 그대로 둔다.
        reset?.cancel()
        reset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(0.4)) } catch { return }
            self?.chosen = nil
        }
        idle?.cancel()
        guard web != nil else { return }
        idle = Task { [weak self] in
            do { try await Task.sleep(for: Self.idleLimit) } catch { return }
            self?.unload()
        }
    }

    func show(_ next: AgentTab) {
        reset?.cancel()
        guard tab != next, tabs.contains(next) else { return }
        chosen = next
        if next == .threads { threads?.refresh() }
        shrinkToContent()
    }

    /// 승인·질문 카드가 채팅을 덮었다. 채팅 높이로 커진 채 두면 카드 아래가 크게 빈다.
    func covered() {
        if tab != .work { shrinkToContent() }
    }

    func load() {
        guard web == nil else { return }
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = ChatWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.onFocus = { [weak self] in self?.focusChanged($0) }
        self.web = web
        open(lastURL ?? site.home)
    }

    func newChat() { open(site.home) }

    func reload() {
        guard let web else { return load() }
        if problem == nil, web.url != nil { web.reload() } else { open(lastURL ?? site.home) }
    }

    func openInBrowser() { NSWorkspace.shared.open(web?.url ?? site.home) }

    private func open(_ url: URL) {
        problem = nil
        web?.load(URLRequest(url: url))
    }

    private func unload() {
        guard let web else { return }
        web.stopLoading()
        web.removeFromSuperview()
        self.web = nil
        (ready, loading, problem, note) = (false, false, nil, nil)
        focusChanged(false)
    }

    private func focusChanged(_ focused: Bool) {
        guard typing != focused else { return }
        typing = focused
        setHold(.chat, focused)
    }

    private func say(_ text: String) {
        note = text
        noteTimer?.cancel()
        noteTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.note = nil
        }
    }

    private func failed(_ error: any Error) {
        let e = error as NSError
        // 새 이동이 앞의 이동을 밀어냈거나(-999), 우리가 브라우저로 보내며 끊은 것(102)은 오류가 아니다.
        guard e.code != NSURLErrorCancelled, !(e.domain == "WebKitErrorDomain" && e.code == 102) else { loading = false; return }
        loading = false
        problem = e.localizedDescription
    }
}

extension AgentChat: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // 새 창은 `createWebViewWith` 에서, 안쪽 틀(보안 확인 등)은 그 페이지에 맡긴다.
        guard let url = action.request.url, let frame = action.targetFrame, frame.isMainFrame else { return action.request.url == nil ? .cancel : .allow }
        if action.shouldPerformDownload { return refuseDownload() }
        switch site.route(url) {
        case .inside: return .allow
        case .browser: NSWorkspace.shared.open(url)
        case .block: break
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.canShowMIMEType else { _ = refuseDownload(); return .cancel }
        return .allow
    }

    private func refuseDownload() -> WKNavigationActionPolicy {
        say(String(localized: "파일 받기는 기본 브라우저에서 할 수 있습니다."))
        return .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        ready = true
        problem = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        lastURL = webView.url
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { failed(error) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        unload()
        if active { load() }
    }
}

extension AgentChat: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = action.request.url else { return nil }
        if ChatSite.isSignIn(url) {
            say(String(localized: "Google·Apple 로그인 창은 여기서 열 수 없습니다. 이메일로 로그인하세요."))
            return nil
        }
        switch site.route(url) {
        case .inside: open(url)
        case .browser: NSWorkspace.shared.open(url)
        case .block: break
        }
        return nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
                 type: WKMediaCaptureType) async -> WKPermissionDecision {
        say(String(localized: "음성과 카메라는 기본 브라우저나 앱에서 쓸 수 있습니다."))
        return .deny
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        // 파일을 고르는 창이 키 입력을 가져가 채팅 붙잡기가 풀리므로, 닫힐 때까지 다른 창과 같은 이유로 붙잡는다.
        setHold(.quickLook, true)
        defer { setHold(.quickLook, false) }
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = parameters.allowsMultipleSelection
        picker.canChooseDirectories = parameters.allowsDirectories
        picker.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2) // 노치 패널보다 위.
        NSApp.activate()
        return await withCheckedContinuation { done in picker.begin { done.resume(returning: $0 == .OK ? picker.urls : nil) } }
    }
}

/// 노치 패널 안의 웹 화면. 키 입력을 받는지 알리고, 메뉴 없는 앱에서도 편집 단축키가 듣게 한다.
final class ChatWebView: WKWebView, OwnsContextMenu {
    var onFocus: (Bool) -> Void = { _ in }
    private var first = false
    private var observers: [any NSObjectProtocol] = []

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        appearance = NSAppearance(named: .darkAqua)
        underPageBackgroundColor = .black
        pageZoom = 0.85 // 폭 424 에서 회사들의 휴대폰 화면이 가장 읽기 좋게 담긴다.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            })
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func report() { onFocus(first && window?.isKeyWindow == true) }

    override func becomeFirstResponder() -> Bool {
        first = super.becomeFirstResponder()
        report()
        return first
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { first = false }
        report()
        return ok
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { first = false }
        report()
    }

    /// 파일 끌어 놓기는 노치의 드롭 존이 맡는다.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if first, let action = Self.edit(event) { return NSApp.sendAction(action, to: nil, from: self) }
        return super.performKeyEquivalent(with: event)
    }

    private static func edit(_ event: NSEvent) -> Selector? {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("a", .command): return #selector(NSText.selectAll(_:))
        case ("c", .command): return #selector(NSText.copy(_:))
        case ("x", .command): return #selector(NSText.cut(_:))
        case ("v", .command): return #selector(NSText.paste(_:))
        case ("z", .command): return Selector(("undo:"))
        case ("z", [.command, .shift]): return Selector(("redo:"))
        default: return nil
        }
    }
}
