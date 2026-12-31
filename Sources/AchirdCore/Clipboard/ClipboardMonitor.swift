import AppKit
import Foundation
import Observation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Clipboard/ClipboardManager.swift (AGPL-3.0):
//   `changeCount` 가 바뀔 때만 읽는 구조, 읽는 우선순위(파일 → PNG → TIFF → 문자열), 표식 타입으로 자기가 쓴 변경을 건너뛰는 방식
//   (Sapphire 는 연속성 표식 `com.sapphire.continuity.remote`), 무시할 항목은 내용을 읽기 전에 타입만 보고 거르는 순서.
// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/managers/ClipboardManager.swift (GPL-3.0):
//   0.5초 `Timer` 로 `changeCount` 를 보는 단순한 감시 방식.

/// 한 번 읽은 클립보드 내용. 무시할 항목은 아예 읽지 않는다.
public struct PasteboardRead: Sendable {
    public var content: ClipboardContent?
    /// 이미지 원본 바이트 수(PNG 또는 TIFF). 이미지가 아니면 nil.
    public var imageBytes: Int?
    /// 메인 스레드 블로킹을 피하기 위해 백그라운드에서 PNG 로 변환할 TIFF 바이트.
    public var deferredTIFF: Data?

    public init(content: ClipboardContent?, imageBytes: Int?, deferredTIFF: Data? = nil) {
        self.content = content
        self.imageBytes = imageBytes
        self.deferredTIFF = deferredTIFF
    }
}

/// `NSPasteboard.general` 을 가리는 얇은 틈. 시험에서는 가짜로 바꾼다.
@MainActor
public protocol PasteboardAccessing: AnyObject {
    var changeCount: Int { get }
    var types: Set<String> { get }
    /// `org.nspasteboard.source` 에 담긴 복사한 앱의 번들 ID.
    var sourceBundleID: String? { get }
    func readContent() -> PasteboardRead
    /// 내용을 바꿔 쓰고 표식 타입을 붙인다. 쓴 뒤의 `changeCount` 를 돌려준다.
    func write(_ content: ClipboardContent, selfMarker: String) -> Int
    /// 비우고 비운 뒤의 `changeCount` 를 돌려준다.
    func clear() -> Int
}

@MainActor
public final class SystemPasteboard: PasteboardAccessing {
    private let board: NSPasteboard
    private var tiffProvider: LazyTIFF?
    private static let maxFiles = 200

    /// `board` 는 시험에서 이름 붙인 별도 클립보드를 넣으려고 연다.
    public init(board: NSPasteboard = .general) { self.board = board }

    public var changeCount: Int { board.changeCount }
    public var types: Set<String> { Set((board.types ?? []).map(\.rawValue)) }
    public var sourceBundleID: String? { board.string(forType: .init(ClipboardPolicy.sourceType)) }

    public func readContent() -> PasteboardRead {
        if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue),
           let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return PasteboardRead(content: .files(Array(urls.prefix(Self.maxFiles))), imageBytes: nil)
        }
        if let png = board.data(forType: .png), !png.isEmpty {
            let fits = png.count <= ClipboardPolicy.maxImageBytes
            return PasteboardRead(content: fits ? .image(png: png) : nil, imageBytes: png.count)
        }
        if let tiff = board.data(forType: .tiff), !tiff.isEmpty {
            // 너무 큰 TIFF 는 변환하지 않는다(정책이 크기만 보고 걸러낸다). 실제 PNG 변환은 메인 밖에서 한다.
            let fits = tiff.count <= ClipboardPolicy.maxImageBytes
            return PasteboardRead(content: nil, imageBytes: tiff.count, deferredTIFF: fits ? tiff : nil)
        }
        if let text = board.string(forType: .string), text.utf8.count <= ClipboardPolicy.maxTextBytes {
            return PasteboardRead(content: .text(text), imageBytes: nil)
        }
        return PasteboardRead(content: nil, imageBytes: nil)
    }

    public func write(_ content: ClipboardContent, selfMarker: String) -> Int {
        board.clearContents()
        switch content {
        case .text(let text):
            board.setString(text, forType: .string)
        case .image(let png):
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            let provider = LazyTIFF(png: png)
            item.setDataProvider(provider, forTypes: [.tiff])
            tiffProvider = provider
            board.writeObjects([item])
        case .files(let urls):
            board.writeObjects(urls.map { $0 as NSURL })
        }
        board.setData(Data([1]), forType: .init(selfMarker))
        return board.changeCount
    }

    public func clear() -> Int {
        board.clearContents()
        return board.changeCount
    }
}

/// TIFF 는 붙여넣는 쪽이 달라고 할 때만 만든다. 다시 복사할 때마다 메인에서 PNG 를 풀어 TIFF 로 바꾸지 않게.
private final class LazyTIFF: NSObject, NSPasteboardItemDataProvider {
    private let png: Data
    init(png: Data) { self.png = png }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let tiff = NSImage(data: png)?.tiffRepresentation { item.setData(tiff, forType: type) }
    }
}

/// 클립보드를 0.5초마다 살펴 기록에 넣는다. 정책·Clean URL·암호화 저장은 각각 `ClipboardPolicy`·`CleanURL`·`ClipboardStore` 가 맡는다.
/// 기록은 메모리(`history`)가 화면의 기준이고, 저장소는 한 줄로 이어진 작업 큐로 뒤따라 쓴다. 저장이 실패해도 메모리 기록은 유지한다.
/// 이벤트 로그에는 종류와 길이만 남기고 내용·주소는 남기지 않는다.
@MainActor @Observable
public final class ClipboardMonitor {
    /// 자기가 클립보드에 쓴 변경에 붙이는 표식 타입. 이 타입이 있으면 기록하지 않는다.
    public static let selfMarker = "local.achird.notch.self"

    /// 최신이 앞.
    public private(set) var history: [ClipboardItem] = []
    /// 저장·불러오기가 실패한 뒤 아직 성공하지 못했으면 사용자에게 보일 짧은 문구. 이때 기록은 메모리에만 있다.
    public private(set) var persistenceError: String?
    public private(set) var removalUndoID: UUID?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let store: ClipboardStore
    @ObservationIgnored private let eventLog: EventLog
    @ObservationIgnored private let pasteboard: PasteboardAccessing
    @ObservationIgnored private let frontmostBundleID: () -> String?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let undoNow: () -> ContinuousClock.Instant
    @ObservationIgnored private var undoOffer: (token: UUID, removal: ClipboardRemoval, deadline: ContinuousClock.Instant)?
    @ObservationIgnored private var undoExpiry: Task<Void, Never>?
    @ObservationIgnored private var undoGeneration = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    @ObservationIgnored private var lastChangeCount: Int
    /// 자동 비우기의 기준 시각. 마지막 복사(저장 실패 시 재시도 시작)부터 재고, 정리를 예약하면 nil.
    @ObservationIgnored private var lastActivity: Date?
    @ObservationIgnored private var persistChain: Task<Void, Never>?
    @ObservationIgnored private var pendingWrites = 0
    /// 불러오기·최근 기록 삭제가 진행 중이면 뒤따르는 변경도 저장 순서대로 화면에 반영한다.
    @ObservationIgnored private var pendingHistoryUpdates = 0
    @ObservationIgnored private var loadingHistory = false
    /// 저장된 기록을 읽으려다 실패해 화면에 옛 항목이 빠져 있다.
    @ObservationIgnored private var historyMissing = false
    @ObservationIgnored private var pinWrites: [UUID: UUID] = [:]
    /// 잠금·잠자기 후에는 앞서 시작된 작업이 화면에 옛 항목을 되살릴 수 없다.
    @ObservationIgnored private var clearGeneration = 0

    public init(settings: SettingsStore, store: ClipboardStore, eventLog: EventLog,
                pasteboard: PasteboardAccessing = SystemPasteboard(),
                frontmostBundleID: @escaping () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
                now: @escaping () -> Date = { Date() }, undoNow: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.settings = settings
        self.store = store
        self.eventLog = eventLog
        self.pasteboard = pasteboard
        self.frontmostBundleID = frontmostBundleID
        self.now = now
        self.undoNow = undoNow
        lastChangeCount = pasteboard.changeCount
    }

    // MARK: 시작·종료

    /// 저장된 기록을 불러오고 감시를 시작한다. 시작 전에 이미 클립보드에 있던 내용은 기록하지 않는다. 두 번 불러도 한 번만 시작한다.
    public func start() {
        guard !started else { return }
        started = true
        lastChangeCount = pasteboard.changeCount
        lastActivity = now()
        loadHistory()

        startTimer()

        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification, reason: "sleep")
        observe(DistributedNotificationCenter.default(), .init("com.apple.screenIsLocked"), reason: "lock")
    }

    public func stop() {
        started = false
        invalidateRemovalUndo()
        timer?.invalidate()
        timer = nil
        observers.forEach { $0.center.removeObserver($0.token) }
        observers = []
    }

    /// 화면이 꺼지거나 잠긴 동안에는 30초마다만 본다(자동 비우기는 자리를 비운 동안에도 지켜야 한다). 깨어나면 바로 한 번 확인한다.
    public func setPaused(_ on: Bool) {
        guard paused != on else { return }
        paused = on
        guard started else { return }
        timer?.invalidate()
        timer = nil
        if !on { poll() }
        startTimer()
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: paused ? 30 : 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = paused ? 10 : 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, reason: String) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleLockOrSleep(reason: reason) }
        }
        observers.append((center, token))
    }

    // MARK: 동작

    /// 기록에 있던 항목을 클립보드에 다시 쓴다. 표식이 붙으므로 다시 기록되지 않고, 기록 순서도 바뀌지 않는다.
    public func copyToPasteboard(_ item: ClipboardItem) {
        copyToPasteboard(item.content)
    }

    public func copyToPasteboard(_ content: ClipboardContent) {
        lastChangeCount = pasteboard.write(content, selfMarker: Self.selfMarker)
        lastActivity = now()
    }

    /// 새 내용(OCR 결과 등)을 클립보드에 쓰고 기록에도 남긴다. 표식을 붙여 다음 폴링에서 중복 기록되지 않게 한다.
    public func recordAndCopy(_ content: ClipboardContent) {
        copyToPasteboard(content)
        if case .text(let text) = content, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        record(ClipboardItem(content: content, date: now(), sourceBundleID: Bundle.main.bundleIdentifier))
    }

    public func setPinned(_ pinned: Bool, for id: UUID) {
        guard let index = history.firstIndex(where: { $0.id == id }), history[index].canPin else { return }
        if pendingHistoryUpdates > 0 {
            let generation = clearGeneration
            enqueue(updatesHistory: true, clearsErrorOnSuccess: false) { [weak self] store in
                guard let self, self.clearGeneration == generation, self.history.contains(where: { $0.id == id }) else { return }
                let saved = try await store.setPinned(pinned, for: id)
                if self.clearGeneration == generation, let index = self.history.firstIndex(where: { $0.id == id }) {
                    self.history[index].copyPinState(from: saved)
                }
                self.persistSucceeded()
            }
            return
        }
        guard history[index].isPinned != pinned else { return }
        ClipboardItem.setPinned(pinned, at: index, in: &history)
        let ticket = UUID()
        pinWrites[id] = ticket
        enqueue { [weak self] store in
            defer {
                if self?.pinWrites[id] == ticket { self?.pinWrites.removeValue(forKey: id) }
            }
            do {
                let saved = try await store.setPinned(pinned, for: id)
                if let self, self.pinWrites[id] == ticket, let index = self.history.firstIndex(where: { $0.id == id }) {
                    self.history[index].copyPinState(from: saved)
                }
            } catch {
                let saved = await store.savedItem(for: id)
                if let self, self.pinWrites[id] == ticket, let index = self.history.firstIndex(where: { $0.id == id }) {
                    self.history[index].copyPinState(from: saved)
                }
                throw error
            }
        }
    }

    public func movePinned(_ id: UUID, before nextID: UUID?) {
        guard id != nextID, history.contains(where: { $0.id == id && $0.isPinned }) else { return }
        if let nextID, !history.contains(where: { $0.id == nextID && $0.isPinned }) { return }
        let generation = clearGeneration
        enqueue(updatesHistory: true, clearsErrorOnSuccess: false) { [weak self] store in
            guard let self, self.clearGeneration == generation,
                  try await store.movePinned(id, before: nextID), self.clearGeneration == generation else { return }
            ClipboardItem.movePinned(id, before: nextID, in: &self.history)
            self.persistSucceeded()
        }
    }

    /// 다른 기능(스니펫 붙여넣기)이 클립보드를 잠깐 빌려 쓰는 동안 부른다. 밀린 변경을 먼저 지금 판정하고(사용자 복사는 이 순간의 전면 앱 기준),
    /// `body` 가 만든 변경은 기록하지 않는다. 자동 비우기 시계도 옮기지 않는다. 그래서 빌린 뒤 원본을 표식 없이 그대로 되돌려도 다시 기록되지 않는다.
    @discardableResult
    public func lend<T>(_ body: () -> T) -> T {
        poll()
        defer { lastChangeCount = pasteboard.changeCount }
        return body()
    }

    /// 기록만 지운다(저장 파일 포함). 지금 클립보드에 있는 내용은 그대로 둔다.
    public func clearHistory() {
        invalidateRemovalUndo(keepingAccepted: true)
        skipUnobservedCopy()
        let generation = clearGeneration
        enqueue(updatesHistory: true) { [weak self] store in
            try await store.clear()
            guard let self, self.clearGeneration == generation else { return }
            self.history = []
            self.eventLog.log("clipboard", "cleared", ["reason": "user"])
        }
    }

    public func clearRecentHistory() {
        skipUnobservedCopy()
        clearRecentHistory(automatically: false)
    }

    public func removeItem(id: UUID) {
        let generation = clearGeneration
        let undoGeneration = self.undoGeneration
        enqueue(updatesHistory: true, clearsErrorOnSuccess: false) { [weak self] store in
            let result = try await store.removeItem(id: id)
            guard let self, self.clearGeneration == generation else { return }
            if let removal = ClipboardRemoval(id: id, in: self.history) ?? result.removal {
                self.discardRemovalUndo()
                if self.undoGeneration == undoGeneration {
                    self.undoOffer = (UUID(), removal, self.undoNow().advanced(by: .seconds(5)))
                    self.showRemovalUndo()
                }
            }
            self.history.removeAll { $0.id == id }
            self.updateItemPersistenceStatus(saved: result.remaining)
        }
    }

    public func undoRemoval(_ token: UUID) {
        guard removalUndoID == token, let offer = undoOffer else { return }
        guard undoNow() < offer.deadline else { discardRemovalUndo(); return }
        removalUndoID = nil
        undoExpiry?.cancel()
        let generation = clearGeneration
        let undoGeneration = self.undoGeneration
        enqueue(updatesHistory: true, clearsErrorOnSuccess: false) { [weak self] store in
            guard let self, let offer = self.undoOffer, offer.token == token else { return }
            do {
                let limit = self.settings.settings.clipboardMaxItems
                let restored = try offer.removal.restoring(in: self.history, maxItems: limit, maxBytes: ClipboardStore.defaultMaxBytes)
                let saved = try await store.restore(offer.removal, maxItems: limit)
                guard self.clearGeneration == generation else { return }
                self.history = restored
                if self.undoOffer?.token == token { self.discardRemovalUndo() }
                self.updateItemPersistenceStatus(saved: saved)
            } catch {
                if self.undoOffer?.token == token {
                    if self.undoGeneration == undoGeneration { self.showRemovalUndo() } else { self.discardRemovalUndo() }
                }
                throw error
            }
        }
    }

    private func showRemovalUndo() {
        undoExpiry?.cancel()
        guard let offer = undoOffer, undoNow() < offer.deadline else { discardRemovalUndo(); return }
        let token = offer.token, deadline = offer.deadline
        removalUndoID = token
        undoExpiry = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            if self?.removalUndoID == token { self?.discardRemovalUndo() }
        }
    }

    private func discardRemovalUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
        undoOffer = nil
        removalUndoID = nil
    }

    private func invalidateRemovalUndo(keepingAccepted: Bool = false) {
        undoGeneration += 1
        // 이미 누른 되돌리기는 수동/예약 정리보다 먼저 저장 큐에서 처리한다.
        if !keepingAccepted || removalUndoID != nil { discardRemovalUndo() }
    }

    private func updateItemPersistenceStatus(saved: [ClipboardItem]) {
        let savedIDs = Set(saved.map(\.id))
        persistenceError = history.allSatisfy { savedIDs.contains($0.id) } ? nil : String(localized: "기록을 저장하지 못했습니다")
    }

    private func clearRecentHistory(automatically: Bool) {
        invalidateRemovalUndo(keepingAccepted: true)
        let generation = clearGeneration
        enqueue(updatesHistory: true) { [weak self] store in
            let pins: [ClipboardItem]
            do {
                pins = try await store.clearRecent()
            } catch {
                if automatically, let self, self.clearGeneration == generation, self.lastActivity == nil {
                    self.lastActivity = self.now()
                }
                throw error
            }
            guard let self, self.clearGeneration == generation else { return }
            self.history = pins
            self.eventLog.log("clipboard", "cleared", ["reason": automatically ? "auto" : "userRecent"])
        }
    }

    private func skipUnobservedCopy() {
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        lastActivity = now()
    }

    // MARK: 내부 (시험에서 직접 부른다)

    func poll() {
        let count = pasteboard.changeCount
        if count != lastChangeCount {
            lastChangeCount = count
            lastActivity = now()
            capture()
        }
        if let last = lastActivity,
           shouldAutoClear(lastChange: last, now: now(), minutes: settings.settings.clipboardAutoClearMinutes) {
            lastActivity = nil
            clearRecentHistory(automatically: true)
        }
    }

    func handleLockOrSleep(reason: String) {
        guard settings.settings.clipboardClearOnLockOrSleep else { return }
        clearEverything(reason: reason)
    }

    func loadHistory() {
        guard !loadingHistory else { return }
        loadingHistory = true
        let generation = clearGeneration
        enqueue(updatesHistory: true) { [weak self] store in
            defer { self?.loadingHistory = false }
            self?.historyMissing = true
            let items = try await store.load()
            self?.historyMissing = false
            if let self, self.clearGeneration == generation { self.mergeLoadedHistory(items) }
        }
    }

    /// 쌓인 저장 작업이 모두 끝날 때까지 기다린다.
    func settled() async {
        await persistChain?.value
    }

    public var hasPendingWrites: Bool { pendingWrites > 0 }

    /// 종료 직전: 쌓인 저장이 끝나거나 `timeout` 초가 지나면 `done` 을 한 번 부른다.
    /// 상한을 런 루프 타이머로 재는 이유: 종료 대기 중 메인 큐가 돌지 않아도 앱이 멈춰 있으면 안 된다.
    public func whenSettled(timeout: TimeInterval, done: @escaping @MainActor () -> Void) {
        var finished = false
        let finish: @MainActor () -> Void = {
            guard !finished else { return }
            finished = true
            done()
        }
        let timer = Timer(timeInterval: timeout, repeats: false) { _ in MainActor.assumeIsolated { finish() } }
        RunLoop.main.add(timer, forMode: .common)
        Task {
            await settled()
            timer.invalidate()
            finish()
        }
    }

    private func capture() {
        let types = pasteboard.types
        if types.contains(Self.selfMarker) { return }
        let s = settings.settings
        let source = pasteboard.sourceBundleID
        let front = frontmostBundleID()
        func ignored(imageBytes: Int?) -> Bool {
            ClipboardPolicy.shouldIgnore(types: types, sourceBundleID: source, frontmostBundleID: front,
                                         ignoreConcealed: s.clipboardIgnoreConcealed,
                                         ignoredBundleIDs: Set(s.clipboardIgnoredBundleIDs), imageBytes: imageBytes)
        }
        // 숨김·임시 항목과 비밀번호 관리자는 내용을 읽기 전에 거른다.
        guard !ignored(imageBytes: nil) else { return eventLog.log("clipboard", "ignored") }
        let read = pasteboard.readContent()
        guard !ignored(imageBytes: read.imageBytes) else { return eventLog.log("clipboard", "ignored") }
        if let tiff = read.deferredTIFF {
            record(tiff: tiff, date: now(), sourceBundleID: source ?? front)
            return
        }
        guard var content = read.content else { return }
        if case .text(let text) = content {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if s.cleanURLEnabled, let cleaned = CleanURL.cleanIfURL(text) {
                lastChangeCount = pasteboard.write(.text(cleaned), selfMarker: Self.selfMarker)
                content = .text(cleaned)
                eventLog.log("clipboard", "cleanURL")
            }
        }
        record(ClipboardItem(content: content, date: now(), sourceBundleID: source ?? front))
    }

    @concurrent
    private static func encodeTIFFToPNG(_ tiff: Data) async -> Data? {
        NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    private func record(_ item: ClipboardItem) {
        let maxItems = settings.settings.clipboardMaxItems
        let deferred = pendingHistoryUpdates > 0
        let generation = clearGeneration
        if !deferred { recordInMemory(item, limit: maxItems) }
        logCapture(item)
        enqueue(updatesHistory: deferred) { [weak self] store in
            if deferred, self?.clearGeneration == generation { self?.recordInMemory(item, limit: maxItems) }
            await store.setMaxItems(maxItems)
            _ = try await store.append(item)
        }
    }

    /// 변환을 기다리는 일까지 저장 큐 안에 둔다. 그 사이의 복사·지우기가 뒤에 줄을 서서, 순서가 바뀌거나 지운 이미지가 되살아나지 않는다.
    private func record(tiff: Data, date: Date, sourceBundleID: String?) {
        let maxItems = settings.settings.clipboardMaxItems
        let generation = clearGeneration
        let encoding = Task { await Self.encodeTIFFToPNG(tiff) }
        // 변환 실패·세대 불일치로 저장을 건너뛴 경우에는 이전 저장 오류 표시를 지우지 않는다.
        enqueue(updatesHistory: true, clearsErrorOnSuccess: false) { [weak self] store in
            guard let png = await encoding.value, png.count <= ClipboardPolicy.maxImageBytes,
                  let self, self.clearGeneration == generation else { return }
            let item = ClipboardItem(content: .image(png: png), date: date, sourceBundleID: sourceBundleID)
            self.recordInMemory(item, limit: maxItems)
            self.logCapture(item)
            await store.setMaxItems(maxItems)
            _ = try await store.append(item)
            self.persistSucceeded()
        }
    }

    private func logCapture(_ item: ClipboardItem) {
        eventLog.log("clipboard", "captured", ["kind": item.kindName, "len": String(item.logLength)])
    }

    private func recordInMemory(_ item: ClipboardItem, limit: Int) {
        history = ClipboardStore.inserting(item, into: history, maxItems: limit, maxBytes: ClipboardStore.defaultMaxBytes)
    }

    /// 잠금·잠자기 시 고정 항목과 현재 클립보드 내용까지 즉시 비운다.
    private func clearEverything(reason: String) {
        invalidateRemovalUndo()
        history = []
        clearGeneration += 1
        enqueue { try await $0.clear() }
        lastChangeCount = pasteboard.clear()
        lastActivity = nil
        eventLog.log("clipboard", "cleared", ["reason": reason])
    }

    // MARK: 저장 작업 큐

    private func enqueue(updatesHistory: Bool = false, clearsErrorOnSuccess: Bool = true,
                         _ op: @escaping @MainActor @Sendable (ClipboardStore) async throws -> Void) {
        if updatesHistory { pendingHistoryUpdates += 1 }
        pendingWrites += 1
        let store = store
        let previous = persistChain
        persistChain = Task { [weak self] in
            defer {
                if updatesHistory { self?.pendingHistoryUpdates -= 1 }
                self?.pendingWrites -= 1
            }
            await previous?.value
            do {
                try await op(store)
                if clearsErrorOnSuccess { self?.persistSucceeded() }
            } catch {
                self?.persistFailed(error)
            }
        }
    }

    private func mergeLoadedHistory(_ items: [ClipboardItem]) {
        let savedIDs = Set(items.map(\.id))
        let pins = items.filter(\.isPinned)
        // 감시 시작 전 같은 내용을 복사했다면 저장소가 재사용한 고정 항목의 ID로 맞춘다.
        var known = Set<UUID>()
        let local = history.compactMap { item -> ClipboardItem? in
            let saved = savedIDs.contains(item.id) ? item : pins.first { $0.content == item.content } ?? item
            return known.insert(saved.id).inserted ? saved : nil
        }
        history = ClipboardStore.retained(local + items.filter { known.insert($0.id).inserted },
                                          maxItems: settings.settings.clipboardMaxItems, maxBytes: ClipboardStore.defaultMaxBytes)
    }

    private func persistSucceeded() {
        persistenceError = nil
        // 시작할 때 키체인이 잠깐 거절해 못 읽은 옛 기록을, 저장이 다시 되면 불러온다.
        if historyMissing { loadHistory() }
    }

    private func persistFailed(_ error: Error) {
        switch error {
        case ClipboardRemoval.Failure.noSpace: persistenceError = String(localized: "저장 한도가 가득 차 항목을 복원하지 못했습니다")
        case ClipboardRemoval.Failure.idInUse: persistenceError = String(localized: "같은 항목이 이미 기록에 있어 복원하지 못했습니다")
        default: persistenceError = String(localized: "기록을 저장하지 못했습니다")
        }
        eventLog.log("clipboard", "storeError", ["error": Self.describe(error)])
    }

    /// 오류의 종류만. 파일 경로·내용이 섞일 수 있는 설명 문구는 쓰지 않는다.
    private static func describe(_ error: Error) -> String {
        if let failure = error as? KeychainStore.Failure { return "keychain(\(failure.status))" }
        let ns = error as NSError
        return "\(ns.domain)/\(ns.code)"
    }
}
