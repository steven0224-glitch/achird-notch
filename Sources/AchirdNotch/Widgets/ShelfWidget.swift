import AchirdCore
import AppKit
import QuickLook
import QuickLookUI
import SwiftUI

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Shelf/Views/ShelfItemView.swift (GPL-3.0):
//   SwiftUI 항목 위에 NSViewRepresentable 을 겹쳐 AppKit 이 마우스를 받게 하고(끌기 문턱 3pt 를 넘으면
//   `beginDraggingSession`, 오른쪽 클릭은 NSMenu), 항목을 파일 URL 로 pasteboard 에 싣는 구조.
// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Shelf/ViewModels/ShelfItemViewModel.swift,
//   Services/ShelfActionService.swift (GPL-3.0): 메뉴 항목 구성(열기·Finder 에서 보기·경로 복사·공유·빼기)과
//   `NSWorkspace.open` / `activateFileViewerSelecting` / 경로를 문자열로 복사하는 동작.
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Widgets/Dropbox/FileActionView.swift, FileTaskView.swift (AGPL-3.0):
//   항목 아이콘을 `NSWorkspace.icon(forFile:)` 로 그리는 방식과 AirDrop 을 `NSSharingService(named: .sendViaAirDrop)` 로 보내는 방식.
// Adapted from Lakr233/NotchDrop @e70b3d7 NotchDrop/TrayDrop+DropItemView.swift, EventMonitors.swift (MIT):
//   Option 을 누르고 있는 동안 항목마다 × 배지를 띄워 바로 빼는 동작과, 수정키를 `.flagsChanged` 전역 모니터로 읽는 방식.
// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Shelf/Services/QuickLookService.swift (GPL-3.0):
//   SwiftUI `.quickLookPreview` 에 미리보기 URL 을 묶고, 미리보기 창의 `willClose` 를 지켜 닫힘을 아는 방식.

/// 선반 메뉴에 파일 종류별로 붙는 동작(Task 14–16 이 "글자 추출"·"용량 줄이기"·"설치…" 를 더한다).
struct ShelfFileAction {
    let title: String
    let applies: (URL) -> Bool
    let perform: (URL) -> Void
}

/// 파일 선반 위젯(폭 268)이자 드롭 직후 "선반에 추가됨" 라이브 액티비티(`.fileDrag`, 2초) 제공자.
@MainActor
final class ShelfWidget: NotchWidget, ActivitySource {
    let id = WidgetID.shelf
    let preferredWidth: CGFloat = 268
    /// 항목 줄 수에 맞춘 높이(`WidgetHeights.shelf`). 두 줄을 넘으면 안에서 스크롤한다.
    var preferredHeight: CGFloat { WidgetHeights.shelf(itemCount: store.items.count) }
    var fileActions: [ShelfFileAction] = []
    /// 미리보기·AirDrop 창이 떠 있는 동안 펼친 노치를 붙잡는다(AppDelegate 가 `NotchController.setHold` 에 연결).
    var setHold: (@MainActor (NotchHold, Bool) -> Void)?
    /// 선반 설정 열기(AppDelegate 가 연결).
    var openSettings: (@MainActor () -> Void)?
    /// 파일을 골라 둔 채 빈 곳을 누르면 선택만 푼다.
    var cardAction: NotchCardAction? {
        guard viewState.selectedFiles.isEmpty else {
            return NotchCardAction(title: String(localized: "선택 해제")) { [weak self] in self?.viewState.selectedFiles = [] }
        }
        return NotchCardAction(title: String(localized: "선반 설정 열기")) { [weak self] in self?.openSettings?() }
    }
    /// 복사본을 휴지통으로 옮기지 못해 선반에 그대로 남았다(AppDelegate 가 알림에 연결).
    var removeFailed: (@MainActor () -> Void)?
    /// 여러 개 고른 PDF 를 선반에 보이는 순서대로 합친다(AppDelegate 가 연결).
    var mergePDFs: (@MainActor ([URL]) -> Void)?

    private let store: ShelfStore
    private let eventLog: EventLog
    /// 칸들이 함께 보는 상태(Option 배지).
    let viewState = ShelfViewState()
    /// 보이는 동안만 다는 수정키·Space 모니터.
    private var monitors: [Any] = []
    /// 포인터가 올라가 있는 항목(Space 미리보기 대상).
    private var hoveredID: UUID?
    private let shareWatcher = ShareWatcher()
    /// 보내기 중인 AirDrop 서비스. 메뉴 항목 클로저만 쥐고 있으면 메뉴가 풀릴 때 먼저 해제돼 끝 알림이 오지 않을 수 있다.
    private var activeShare: NSSharingService?
    private var previewCloseObserver: NSObjectProtocol?
    /// `.quickLook` 붙잡기를 쥐고 있다. 바인딩이 빈 채(hold=kept) 창이 willClose 없이 사라져도 `stop` 이 풀 수 있게 기억한다.
    private var holdsPreview = false
    private var lastDrop: (activity: LiveActivity, failed: Bool, added: Bool)?
    private static let dropActivitySeconds: TimeInterval = 2
    private static let downloadActivitySeconds: TimeInterval = 6
    /// 방금 끝난 다운로드. 날개에 잠깐 보이고, 담거나 10분이 지날 때까지 선반 머리 줄에 담기 단추가 남는다.
    private var download: (url: URL, activity: LiveActivity)?
    private var offerTask: Task<Void, Never>?
    private var missingCheck: Task<Void, Never>?
    private var sweepTask: Task<Void, Never>?

    init(store: ShelfStore, eventLog: EventLog) {
        self.store = store
        self.eventLog = eventLog
        shareWatcher.ended = { [weak self] in
            self?.activeShare = nil
            self?.setHold?(.share, false)
        }
        // 미리보기 붙잡기는 창이 실제로 닫힐 때만 푼다(Esc·닫기 단추·Space·`stop`). 풀어도 또 풀면 아무 일도 없다.
        previewCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard note.object is QLPreviewPanel else { return }
            MainActor.assumeIsolated { self?.previewPanelClosed() }
        }
        store.clearPromiseStaging()
        // 보관 시간이 지난 복사본 정리: 실행할 때와 한 시간마다(가장 짧은 보관 시간이 1시간). 선반을 펼칠 때도(`start`).
        sweepTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.sweepExpired()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    private func sweepExpired() {
        let counts = store.sweepExpiredCounts()
        if counts.removed > 0 || counts.failed > 0 {
            eventLog.log("shelf", "expired", ["count": String(counts.removed), "failed": String(counts.failed)])
        }
    }

    func makeExpandedView() -> AnyView { AnyView(ShelfWidgetView(widget: self, store: store, state: viewState)) }

    /// 선반이 보일 때: Option 상태를 읽고 바뀔 때마다 따라간다. 패널이 키 창이 아니어도(hover 로만 펼침) 오도록 전역 모니터도 단다
    /// (수정키만 보는 전역 모니터는 권한이 필요 없다).
    func start() {
        sweepExpired()
        refreshMissingCache()
        refreshModifiers()
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshModifiers() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handleLocal(event) ?? false }
            return consumed ? nil : event
        }) { monitors.append(m) }
    }

    /// 선반이 안 보이면 미리보기도 닫는다(그 창을 띄운 뷰가 사라진다). 제어를 잃은 창이 홀로 남지 않게 직접 닫는다.
    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        viewState.optionHeld = false
        hoveredID = nil
        setPreview(nil, via: .stop)
        // SwiftUI 가 이미 바인딩을 비웠으면 위 호출은 아무 일도 안 한다. 그래도 창은 닫는다.
        if Self.previewPanelVisible {
            QLPreviewPanel.shared()?.close()
        } else if holdsPreview {
            // 바인딩이 빈 뒤(hold=kept) 창이 willClose 없이 사라졌다. 여기서 놓지 않으면 상한(1800초)까지 노치가 열린 채 남는다.
            holdPreview(false)
            eventLog.log("shelf", "preview", ["on": "no", "via": PreviewSource.stop.rawValue, "hold": "off"])
        }
    }

    /// 두 번 클릭은 이미 "열기"라 미리보기는 Space 로 연다(Finder 처럼). 키는 키 창에만 오므로 노치를 한 번 누른 뒤
    /// (패널이 키 창일 때) 포인터가 올라간 항목에서 Space → 열기·닫기. 그 밖의 키는 그대로 보낸다.
    private func handleLocal(_ event: NSEvent) -> Bool {
        refreshModifiers()
        guard event.type == .keyDown, event.keyCode == 49, event.window is NotchPanel,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let item = store.items.first(where: { $0.id == hoveredID }), let url = previewURL(for: item)
        else { return false }
        // 누르고 있는 동안의 반복은 삼키기만 한다(열기·닫기와 붙잡기가 번갈아 깜빡이지 않게).
        if !event.isARepeat {
            // 바인딩이 먼저 비고 창만 남았으면(hold=kept) 같은 파일을 다시 여는 대신 창을 닫는다. willClose 가 붙잡기를 푼다.
            if viewState.previewURL == nil, Self.previewPanelVisible, QLPreviewPanel.shared()?.currentPreviewItem?.previewItemURL == url {
                QLPreviewPanel.shared()?.close()
            } else {
                setPreview(viewState.previewURL == url ? nil : url, via: .space)
            }
        }
        return true
    }

    func hover(_ item: ShelfItem, inside: Bool) {
        if inside {
            hoveredID = item.id
            refreshModifiers() // 전역 모니터가 놓친 Option 도 여기서 잡는다.
        } else if hoveredID == item.id {
            hoveredID = nil
        }
    }

    /// 미리보기를 연·닫은 길(로그용).
    enum PreviewSource: String { case menu, space, accessibility, binding, stop }

    /// 미리보기 창을 열거나(url) 닫는다(nil). 창이 떠 있는 동안 포인터가 노치를 떠나도 접히지 않게 붙잡는다.
    /// 붙잡기는 창의 실제 수명에 묶는다: 창이 보이면 willClose(`previewPanelClosed`)에서만 푼다.
    /// 앱이 활성화하지 않아 SwiftUI 가 창 제어를 잃으면 창을 띄운 채 바인딩에 nil 을 쓴다(`.binding`). 그때는 창을 그대로 둔다.
    func setPreview(_ url: URL?, via source: PreviewSource) {
        guard viewState.previewURL != url else { return }
        viewState.previewURL = url
        let hold: String
        if url != nil {
            hold = "on"
            holdPreview(true)
        } else if Self.previewPanelVisible {
            hold = "kept"
            if source != .binding { QLPreviewPanel.shared()?.close() } // willClose 가 붙잡기를 푼다.
        } else {
            hold = "off"
            holdPreview(false)
        }
        // 파일 이름·경로는 남기지 않는다.
        eventLog.log("shelf", "preview", ["on": url == nil ? "no" : "yes", "via": source.rawValue, "hold": hold])
    }

    private static var previewPanelVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.isVisible == true
    }

    private func holdPreview(_ on: Bool) {
        holdsPreview = on
        setHold?(.quickLook, on)
    }

    private func previewPanelClosed() {
        viewState.previewURL = nil
        holdPreview(false)
        eventLog.log("shelf", "preview", ["on": "no", "via": "close", "hold": "off"])
    }

    /// 미리보기할 수 있는 항목(있는 파일)의 URL. 복사본이 있으면 복사본.
    private func previewURL(for item: ShelfItem) -> URL? {
        guard case .file = item.content, !store.isMissing(item) else { return nil }
        return store.resolvedURL(item)
    }

    /// 전역 모니터가 놓친 경우를 위해 항목 위로 포인터가 들어올 때도 다시 읽는다.
    func refreshModifiers() {
        let held = NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]) == .option
        if viewState.optionHeld != held { viewState.optionHeld = held }
    }

    // MARK: 드롭

    /// 노치에 놓인 pasteboard 를 선반에 넣는다. 로컬 파일 URL·파일 약속·웹 링크·텍스트 순으로 처리한다.
    func accept(_ pasteboard: NSPasteboard) {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
        let promises = (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? []
        if ShelfDrop.prefersFilePromises(urls: urls, promiseFileTypes: promises.map(\.fileTypes)) {
            receivePromises(promises)
        } else if !urls.isEmpty {
            addURLs(urls)
        } else if let text = pasteboard.string(forType: .string), !text.isEmpty {
            let added = store.add(text: text)
            didReceive(files: 0, links: 0, texts: 1, failed: store.indexError != nil, added: added)
        }
    }

    private func receivePromises(_ promises: [NSFilePromiseReceiver]) {
        ShelfDrop.receivePromises(promises, into: store) { [weak self] outcome in
            guard let self else { return }
            self.refreshMissingCache()
            if outcome.failed > 0 {
                self.eventLog.log("shelf", "promiseFailed", ["count": String(outcome.failed)])
            }
            if outcome.cancelled > 0 {
                self.eventLog.log("shelf", "promiseCancelled", ["count": String(outcome.cancelled)])
            }
            // 취소만 일어난 드롭은 오류나 추가 알림 없이 조용히 끝낸다.
            if outcome.added > 0 || outcome.failed > 0 {
                self.didReceive(files: outcome.added, links: 0, texts: 0, failed: outcome.failed > 0)
            }
        }
    }

    /// 클립보드 카드 우클릭 메뉴에서 보낸 항목을 선반에 넣는다.
    func acceptClipboard(_ payload: ClipboardShelfPayload) {
        switch payload {
        case .text(let text):
            let added = store.add(text: text)
            didReceive(files: 0, links: 0, texts: 1, failed: store.indexError != nil, added: added)
        case .link(let url):
            addURLs([url])
        case .files(let urls):
            addURLs(urls)
        case .image(let png):
            Task { [weak self] in
                guard let self else { return }
                var failed = false
                do { _ = try await self.store.addImageData(png) }
                catch {
                    failed = true
                    self.eventLog.log("shelf", "addFailed", ["error": "\((error as NSError).domain)#\((error as NSError).code)"])
                }
                self.refreshMissingCache()
                self.didReceive(files: failed ? 0 : 1, links: 0, texts: 0, failed: failed)
            }
        }
    }

    /// 찍은 캡처를 담는다.
    func captured(_ url: URL) { addURLs([url]) }

    func downloaded(_ url: URL) {
        // 파일 이름은 남기지 않는다.
        eventLog.log("shelf", "download")
        download = (url, LiveActivity(kind: .fileDrag, id: "download-\(UUID().uuidString)",
                                      expiresAt: Date().addingTimeInterval(Self.downloadActivitySeconds)))
        viewState.offered = url
        offerTask?.cancel()
        offerTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(600)) } catch { return }
            self?.dropOffer()
        }
        NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil)
    }

    /// 날개에 다운로드가 보일 때 누르면 담는다.
    func takeShownDownload() {
        guard let expires = download?.activity.expiresAt, expires > .now else { return }
        takeOffered()
    }

    func takeOffered() {
        guard let url = viewState.offered else { return }
        dropOffer()
        addURLs([url])
    }

    private func dropOffer() {
        offerTask?.cancel()
        offerTask = nil
        download = nil
        viewState.offered = nil
        NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil)
    }

    func acceptFiles(_ supplied: [URL]) {
        guard !supplied.isEmpty else { return }
        let files = ShelfStore.explicitFiles(in: supplied)
        addURLs(files, rejected: supplied.count - files.count)
    }

    private func addURLs(_ urls: [URL], rejected: Int = 0) {
        let files = urls.filter(\.isFileURL).count
        let links = urls.count - files
        if urls.isEmpty {
            didReceive(files: 0, links: 0, texts: 0, failed: rejected > 0)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            var failed = rejected > 0
            var added = 0
            do { added = try await self.store.addAsync(urls: urls) }
            catch {
                failed = true
                self.eventLog.log("shelf", "addFailed", ["error": "\((error as NSError).domain)#\((error as NSError).code)"])
            }
            self.refreshMissingCache()
            self.didReceive(files: files, links: links, texts: 0, failed: failed, added: added > 0)
        }
    }

    func refreshMissingCache() {
        let checks: [(UUID, URL)] = store.items.compactMap { item in
            guard case .file = item.content, let url = store.resolvedURL(item) else { return nil }
            return (item.id, url)
        }
        missingCheck?.cancel()
        missingCheck = Task { [weak self] in
            let missing = await Task.detached(priority: .utility) { () -> Set<UUID> in
                var result = Set<UUID>()
                for (id, url) in checks where !FileManager.default.fileExists(atPath: url.path) {
                    result.insert(id)
                }
                return result
            }.value
            // 뒤에 시작한 확인이 있으면 그쪽 목록이 더 새것이다.
            guard let self, !Task.isCancelled else { return }
            if self.viewState.missingIDs != missing { self.viewState.missingIDs = missing }
        }
    }

    private func didReceive(files: Int, links: Int, texts: Int, failed: Bool, added: Bool = true) {
        // 내용·이름·경로는 남기지 않는다(종류별 개수만).
        eventLog.log("shelf", "drop", ["files": String(files), "links": String(links), "texts": String(texts)])
        lastDrop = (LiveActivity(kind: .fileDrag, id: "shelf-drop",
                                 expiresAt: Date().addingTimeInterval(Self.dropActivitySeconds)), failed, added)
        NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil)
    }

    // MARK: ActivitySource

    /// 담은 알림이 먼저, 그다음 끝난 다운로드. 지난 것은 내지 않는다.
    var activities: [LiveActivity] {
        [lastDrop?.activity, download?.activity].compactMap { $0 }.filter { ($0.expiresAt ?? .distantFuture) > .now }
    }

    func makeWingsView(for activity: LiveActivity) -> NotchWings {
        if let download, download.activity.id == activity.id {
            let name = download.url.lastPathComponent
            return NotchWings(
                leading: Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green)
                    .font(.system(size: 12, weight: .semibold)).accessibilityHidden(true),
                trailing: Text(verbatim: name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityLabel("다운로드 끝남, \(name)"))
        }
        let failed = lastDrop?.failed == true, known = lastDrop?.added == false
        return NotchWings(
            leading: Image(systemName: failed ? "exclamationmark.triangle.fill" : "tray.and.arrow.down.fill")
                .foregroundStyle(failed ? .yellow : .green)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true),
            trailing: Text(failed ? "일부 못 넣음" : known ? "이미 선반에 있음" : "선반에 추가됨")
                .foregroundStyle(.white)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1))
    }

    // MARK: 항목 동작

    func remove(_ item: ShelfItem) {
        do {
            try store.remove(item.id)
            viewState.selectedFiles.remove(item.id)
            eventLog.log("shelf", "remove", ["copy": item.copyURL == nil ? "no" : "yes"])
        } catch {
            removeFailed?()
            eventLog.log("shelf", "removeFailed", ["error": "\((error as NSError).domain)#\((error as NSError).code)"])
        }
    }

    func open(_ item: ShelfItem) {
        switch item.content {
        case .text(let text): copyString(text)
        case .file, .link:
            // 펼쳐 둔 사이 원본이 옮겨졌으면 칸을 "없음"으로 바꿔 왜 안 열리는지 보인다.
            guard !store.isMissing(item), let url = store.resolvedURL(item) else { refreshMissingCache(); return }
            NSWorkspace.shared.open(url)
        }
    }

    func select(_ item: ShelfItem, extending: Bool) {
        guard case .file = item.content, !store.isMissing(item) else {
            if !extending { viewState.selectedFiles.removeAll() }
            return
        }
        if !extending {
            viewState.selectedFiles = [item.id]
        } else if !viewState.selectedFiles.insert(item.id).inserted {
            viewState.selectedFiles.remove(item.id)
        }
    }

    func dragWriters(for item: ShelfItem) -> [NSPasteboardWriting] {
        switch item.content {
        case .file:
            if !viewState.selectedFiles.contains(item.id) { select(item, extending: false) }
            return (store.attachmentURLs(for: viewState.selectedFiles) ?? []).map { $0 as NSURL }
        case .link(let url): return [url as NSURL]
        case .text(let text): return [text as NSString]
        }
    }

    func menu(for item: ShelfItem) -> NSMenu {
        let menu = NSMenu()
        let url = store.resolvedURL(item)
        let missing = store.isMissing(item)
        func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
            let mi = ClosureMenuItem(title: title, handler: action)
            mi.isEnabled = enabled
            menu.addItem(mi)
        }
        if viewState.selectedFiles.count > 1, viewState.selectedFiles.contains(item.id) {
            if let urls = store.attachmentURLs(for: viewState.selectedFiles) {
                addAirDrop(to: menu, urls: urls, title: String(localized: "선택한 \(urls.count)개 AirDrop"))
                if urls.allSatisfy(MediaOptimizer.isPDF) { add(String(localized: "PDF \(urls.count)개 합치기")) { [weak self] in self?.mergePDFs?(urls) } }
            } else {
                add(String(localized: "선택한 파일 중 찾을 수 없는 항목이 있습니다"), enabled: false) {}
            }
            add(String(localized: "선택한 \(viewState.selectedFiles.count)개 선반에서 빼기")) { [weak self] in
                guard let self else { return }
                for item in self.store.items where self.viewState.selectedFiles.contains(item.id) { self.remove(item) }
            }
            add(String(localized: "선택 해제")) { [weak self] in self?.viewState.selectedFiles.removeAll() }
            return menu
        }
        switch item.content {
        case .file:
            if missing {
                add(String(localized: "원본 파일이 없습니다"), enabled: false) {}
            } else if let url {
                add(String(localized: "열기")) { NSWorkspace.shared.open(url) }
                add(String(localized: "미리보기")) { [weak self] in self?.setPreview(url, via: .menu) }
                add(String(localized: "Finder에서 보기")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                add(String(localized: "경로 복사")) { [weak self] in self?.copyString(url.path(percentEncoded: false)) }
                addAirDrop(to: menu, urls: [url])
                let extra = fileActions.filter { $0.applies(url) }
                if !extra.isEmpty {
                    menu.addItem(.separator())
                    for action in extra { add(action.title) { action.perform(url) } }
                }
            }
        case .link(let link):
            add(String(localized: "열기")) { NSWorkspace.shared.open(link) }
            add(String(localized: "링크 복사")) { [weak self] in self?.copyString(link.absoluteString) }
            addAirDrop(to: menu, urls: [link])
        case .text(let text):
            add(String(localized: "복사")) { [weak self] in self?.copyString(text) }
        }
        menu.addItem(.separator())
        add(String(localized: "선반에서 빼기")) { [weak self] in self?.remove(item) }
        return menu
    }

    private func addAirDrop(to menu: NSMenu, urls: [URL], title: String = "AirDrop") {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else { return }
        menu.addItem(ClosureMenuItem(title: title) { [weak self] in
            // 보내기 창이 떠 있는 동안 붙잡는다. 보냄·실패·취소 알림으로 풀고, 놓치면 컨트롤러 상한(`NotchHold.share`)이 푼다.
            self?.setHold?(.share, true)
            self?.activeShare = service
            service.delegate = self?.shareWatcher
            service.perform(withItems: urls)
        })
    }

    private func copyString(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

}

/// 선반 칸들이 함께 보는 화면 상태.
@MainActor @Observable
final class ShelfViewState {
    var selectedFiles: Set<UUID> = []
    /// 백그라운드에서 확인한 원본 부재 항목 ID 캐시(렌더 중 메인 스레드 `fileExists` 호출 방지).
    var missingIDs: Set<UUID> = []
    /// 방금 받은 파일. 담거나 시간이 지나면 nil.
    var offered: URL?
    /// Option 만 누르고 있다 → 칸마다 × 배지.
    var optionHeld = false
    /// 미리보기(Quick Look) 창에 띄운 파일. 바꿀 때는 `ShelfWidget.setPreview` 로(붙잡기와 함께).
    var previewURL: URL?
}

@MainActor
private enum ShelfIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()

    static func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let img = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(img, forKey: key)
        return img
    }
}

/// AirDrop 보내기가 끝났다(보냄·실패·취소)를 알린다.
private final class ShareWatcher: NSObject, NSSharingServiceDelegate {
    var ended: (@MainActor () -> Void)?

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { ended?() }
    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) { ended?() }
}

/// 누르면 클로저를 부르는 메뉴 항목.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}

private struct ShelfWidgetView: View {
    let widget: ShelfWidget
    let store: ShelfStore
    let state: ShelfViewState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let bottomInset = NotchLayout.cardPadding - 2
    private let columns = [GridItem(.adaptive(minimum: 60, maximum: 70), spacing: 4)]

    var body: some View {
        // 본문에서 읽어야 값이 바뀔 때 다시 그린다. SwiftUI 가 nil 을 써 넣어도 창이 떠 있으면 붙잡기는 남는다(`setPreview`).
        let previewURL = state.previewURL
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("선반")
                Spacer()
                if let offered = state.offered, store.indexError == nil {
                    Button { widget.takeOffered() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green)
                            Text(verbatim: offered.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.notchSecondary)
                            Text("담기").fontWeight(.semibold).fixedSize().foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: NotchTheme.chipCornerRadius, style: .continuous).fill(.white.opacity(0.16)))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle(scale: 0.97))
                    .help("방금 받은 파일을 선반에 담습니다")
                    .accessibilityLabel("\(offered.lastPathComponent) 선반에 담기")
                    .appears(.dissolve())
                }
                if let error = store.indexError {
                    Label(error == .read ? "목록을 읽지 못했습니다" : "목록을 저장하지 못했습니다",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Button("다시 시도") { store.retryIndex() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                } else if !store.items.isEmpty {
                    Text(state.selectedFiles.isEmpty ? "\(store.items.count)개" : "\(state.selectedFiles.count)개 선택")
                        .monospacedDigit()
                        .help("⌘를 누른 채 클릭하면 여러 파일을 선택할 수 있습니다")
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.notchTertiary)
            .frame(height: 12) // "담기" 단추가 나타나도 파일 줄이 밀려 잘리지 않는다.
            .padding(.horizontal, 4)
            if store.items.isEmpty {
                Spacer(minLength: 0)
                VStack(spacing: 4) {
                    EmptyShelfSheets()
                    Text(store.indexError == .read ? "기존 선반 목록을 읽은 뒤 다시 사용할 수 있습니다" : "파일을 노치로 끌어 놓으세요")
                }
                .font(.system(size: 11))
                .foregroundStyle(.notchTertiary)
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(store.items) { item in
                            ShelfItemCell(item: item, missing: state.missingIDs.contains(item.id), url: store.resolvedURL(item),
                                          widget: widget, showsRemoveBadge: state.optionHeld)
                                .appears(.dissolve())
                        }
                    }
                    .animation(reduceMotion ? nil : Ease.out(0.35), value: store.items.map(\.id))
                }
                .scrollIndicators(.never)
                .contentMargins(.bottom, Self.bottomInset, for: .scrollContent)
                .fadesScrolledEdges(more: { _ in "" }) // 글을 띄우면 둘째 줄의 파일 종류를 가린다.
                .padding(.bottom, -Self.bottomInset) // 다음 줄이 카드 아래 여백에 살짝 비친다.
            }
        }
        // 머리 줄 안쪽 여백(가로 4)과 이름 칸 아래 빈 줄(2)을 더하면 내용이 카드 여백에 선다.
        .padding(.horizontal, NotchLayout.cardPadding - 4)
        .padding(.top, NotchLayout.cardPadding)
        .padding(.bottom, Self.bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: store.items.map(\.id), initial: true) { _, ids in
            state.selectedFiles.formIntersection(ids)
            widget.refreshMissingCache()
        }
        .quickLookPreview(Binding(get: { previewURL }, set: { [widget] in widget.setPreview($0, via: .binding) }))
    }
}

/// 빈 선반의 종이 세 장. 포인터를 올리면 부채처럼 벌어진다.
// uiarc 의 file-dropzone 그림에서 옮겼다(MIT, Elia Kuratli, github.com/kuratlielia/uiarc).
private struct EmptyShelfSheets: View {
    @State private var spread = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            sheet(side: -1)
            sheet(side: 1)
            sheet(side: 0)
        }
        .frame(width: 72, height: 34)
        .contentShape(Rectangle())
        .onHover { spread = $0 && !reduceMotion }
        .animation(.spring(duration: 0.35, bounce: 0.15), value: spread)
        .accessibilityHidden(true)
    }

    private func sheet(side: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        return shape.fill(Color(white: side == 0 ? 0.30 : 0.22))
            .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Capsule().frame(width: 10, height: 1.5)
                    Capsule().frame(width: 7, height: 1.5)
                }
                .foregroundStyle(.white.opacity(0.35))
                .padding(4.5)
            }
            .overlay(alignment: .bottom) {
                if side == 0 { Image(systemName: "arrow.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.85)).padding(.bottom, 4) }
            }
            .frame(width: 22, height: 27)
            .rotationEffect(.degrees(side * (spread ? 22 : 10)), anchor: .bottom)
            .offset(x: side * (spread ? 12 : 5.5), y: side == 0 && spread ? -3 : 1)
    }
}

private struct ShelfItemCell: View {
    let item: ShelfItem
    let missing: Bool
    let url: URL?
    let widget: ShelfWidget
    let showsRemoveBadge: Bool
    /// 실제 미리보기. 오기 전·없는 종류는 아이콘을 쓴다.
    @State private var thumbnail: NSImage?

    var body: some View {
        let isSelected = widget.viewState.selectedFiles.contains(item.id)
        VStack(spacing: 0) {
            icon.frame(width: 30, height: 30).padding(.bottom, 2)
                .task(id: thumbnailURL) {
                    thumbnail = nil
                    if let thumbnailURL { thumbnail = await ShelfThumbnails.image(for: thumbnailURL, side: 30) }
                }
            Text(verbatim: title)
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.92))
                .truncationMode(.middle)
                .frame(height: 11)
            Text(missing ? String(localized: "없음") : kind)
                .font(.system(size: 8.5))
                .foregroundStyle(.notchTertiary)
                .frame(height: 9)
        }
        .lineLimit(1)
        .frame(width: 60)
        .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.accentColor.opacity(0.4) : .clear))
        .opacity(missing ? 0.5 : 1)
        .overlay {
            ShelfItemMouseArea(name: name, isSelected: isSelected, dragWriters: { [widget, item] in widget.dragWriters(for: item) },
                               menu: { [widget, item] in widget.menu(for: item) },
                               select: { [widget, item] extending in widget.select(item, extending: extending) },
                               open: { [widget, item] in widget.open(item) },
                               hover: { [widget, item] in widget.hover(item, inside: $0) })
        }
        .help(name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(missing ? String(localized: "\(name), 없음") : name)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { widget.open(item) }
        .accessibilityActions {
            if case .file = item.content, !missing {
                Button(isSelected ? "선택에서 빼기" : "함께 선택") { widget.select(item, extending: true) }
            }
            if let thumbnailURL { Button("미리보기") { widget.setPreview(thumbnailURL, via: .accessibility) } }
        }
        .accessibilityAction(named: "선반에서 빼기") { widget.remove(item) }
        // 마우스 영역(AppKit) 위에 얹어야 배지가 클릭을 먼저 받는다. 아이콘 오른쪽 위 모서리에 걸친다.
        .overlay(alignment: .top) {
            if showsRemoveBadge {
                Button { widget.remove(item) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                }
                .buttonStyle(.plain)
                .offset(x: 15)
                .accessibilityLabel("\(name) 선반에서 빼기")
            }
        }
    }

    private var name: String {
        switch item.content {
        case .file(let u): u.lastPathComponent
        case .link(let u): u.host() ?? u.absoluteString
        case .text(let t): String(t.prefix(80)).split(whereSeparator: \.isNewline).joined(separator: " ")
        }
    }

    /// 확장자는 아래 줄에 따로 적는다.
    private var title: String {
        if case .file(let u) = item.content, !u.pathExtension.isEmpty { return u.deletingPathExtension().lastPathComponent }
        return name
    }

    private var kind: String {
        switch item.content {
        case .file(let u): (url ?? u).hasDirectoryPath && u.pathExtension.isEmpty ? String(localized: "폴더") : u.pathExtension.isEmpty ? String(localized: "파일") : u.pathExtension.uppercased()
        case .link: String(localized: "링크")
        case .text: String(localized: "글")
        }
    }

    private var thumbnailURL: URL? {
        if case .file = item.content, !missing { url } else { nil }
    }

    @ViewBuilder private var icon: some View {
        switch item.content {
        case .file:
            if let thumbnail, !missing {
                Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
            } else if let url, !missing {
                Image(nsImage: ShelfIconCache.icon(forPath: url.path(percentEncoded: false))).resizable()
            } else {
                Image(systemName: "questionmark.folder").font(.system(size: 22)).foregroundStyle(.notchSecondary)
            }
        case .link: Image(systemName: "link").font(.system(size: 20)).foregroundStyle(.white.opacity(0.8))
        case .text: Image(systemName: "text.alignleft").font(.system(size: 20)).foregroundStyle(.white.opacity(0.8))
        }
    }
}

/// 컨트롤러가 오른쪽 클릭을 앱 메뉴로 가로채지 않고 이 뷰에 넘기게 하는 표식.
protocol OwnsContextMenu: NSView {}

/// 항목 위 AppKit 영역: 끌어내기(복사만), 두 번 클릭 열기, 오른쪽 클릭 메뉴.
private struct ShelfItemMouseArea: NSViewRepresentable {
    let name: String
    let isSelected: Bool
    let dragWriters: () -> [NSPasteboardWriting]
    let menu: () -> NSMenu
    let select: (Bool) -> Void
    let open: () -> Void
    let hover: (_ inside: Bool) -> Void

    func makeNSView(context: Context) -> ItemView {
        let view = ItemView()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: view))
        return update(view)
    }
    func updateNSView(_ view: ItemView, context: Context) { _ = update(view) }

    private func update(_ view: ItemView) -> ItemView {
        view.toolTip = name
        view.isSelected = isSelected
        view.dragWriters = dragWriters
        view.makeMenu = menu
        view.onSelect = select
        view.onOpen = open
        view.onHover = hover
        return view
    }

    final class ItemView: NSView, NSDraggingSource, OwnsContextMenu {
        var isSelected = false
        var dragWriters: (() -> [NSPasteboardWriting])?
        var makeMenu: (() -> NSMenu)?
        var onSelect: ((Bool) -> Void)?
        var onOpen: (() -> Void)?
        var onHover: ((_ inside: Bool) -> Void)?
        private var downEvent: NSEvent?
        /// 누를 때 이미 골랐으면 뗄 때 다시 고르지 않는다.
        private var selectedOnDown = false

        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

        override func mouseDown(with event: NSEvent) {
            downEvent = event
            selectedOnDown = !isSelected
            if selectedOnDown { onSelect?(event.modifierFlags.contains(.command)) } // 누르는 순간 표시한다.
            if event.clickCount == 2, !event.modifierFlags.contains(.command) {
                downEvent = nil
                onOpen?()
            }
        }

        override func mouseUp(with event: NSEvent) {
            // 이미 고른 항목은 떼면 줄인다. 누를 때 줄이면 고른 여러 파일을 함께 끌 수 없다.
            if let downEvent, !selectedOnDown { onSelect?(downEvent.modifierFlags.contains(.command)) }
            downEvent = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down = downEvent else { return }
            let d = hypot(event.locationInWindow.x - down.locationInWindow.x,
                          event.locationInWindow.y - down.locationInWindow.y)
            guard d > 3 else { return }
            downEvent = nil
            let items = makeDraggingItems()
            guard !items.isEmpty else { return }
            let session = beginDraggingSession(with: items, event: event, source: self)
            if items.count > 1 { session.draggingFormation = .pile }
        }

        func makeDraggingItems() -> [NSDraggingItem] {
            (dragWriters?() ?? []).map { writer in
                let item = NSDraggingItem(pasteboardWriter: writer)
                let image: NSImage
                if let url = writer as? URL {
                    // 웹 링크는 로컬 경로 아이콘 대신 링크 심벌을 쓴다.
                    image = url.isFileURL
                        ? NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
                        : NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage()
                } else {
                    image = NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: nil) ?? NSImage()
                }
                item.setDraggingFrame(bounds, contents: image)
                return item
            }
        }

        // AppKit 이 꼭 구현하게 하는 `NSDraggingSource` 메서드. 원본을 옮기지 않도록 복사만 허용한다.
        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}
