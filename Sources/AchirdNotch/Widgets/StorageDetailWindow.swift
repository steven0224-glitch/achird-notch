import AchirdCore
import AppKit
import Observation
import SwiftUI

// Adapted from cshariq/Sapphire @45341a6 Sapphire/App Settings/AppStorageModels.swift (AGPL-3.0):
//   설정한 폴더를 하나씩 스캔해 큰 항목 순으로 보여 주고, 고른 항목만 지우기 직전에 다시 확인하는 흐름(`StorageDeletionPolicy`).
//   화면과 모델은 새로 썼다(영구 삭제·카테고리·중복 파일은 가져오지 않았다 — 휴지통 이동만 한다).

/// 정리 창의 상태와 동작. 스캔·휴지통 이동은 모두 메인 밖(`@concurrent`)에서 돌고 취소할 수 있다.
/// 로그에는 개수·바이트·ms 만 남긴다(경로·이름 없음).
@MainActor
@Observable
final class StorageCleanupModel {
    enum Phase: Equatable { case idle, scanning, done, cancelled, trashing }

    var phase: Phase = .idle
    var capacity: VolumeCapacity?
    var change: StorageTrend.Change?
    /// 종류별 크기. 쓴 용량이 달라졌을 때 뒤에서 다시 구하고(`StorageBreakdown.isStale`), 그동안은 지난 값을 보인다.
    var breakdown: StorageBreakdown?
    var isMeasuring = false
    /// 정리 창에서 폴더 목록을 보는 종류. nil 이면 큰 항목 스캔 화면.
    var picked: StorageKind?
    /// 카드에서 마우스가 올라간 종류. 그대로 누르면 정리 창이 그 종류로 열린다.
    @ObservationIgnored var hoveredKind: StorageKind?
    var items: [ScannedItem] = []
    var selected: Set<String> = []
    /// 스캔 진행: 몇 번째 폴더 / 전체 폴더, 그 폴더 안에서 잰 항목 / 전체 항목.
    var folderIndex = 0
    var folderCount = 0
    var itemsDone = 0
    var itemsTotal = 0
    /// 설정에는 있는데 없거나 못 읽는 폴더 수.
    var skippedFolders = 0
    var summary: TrashSummary?
    /// 확인 시트가 열려 있는 동안 중복 클릭·재스캔을 막는다.
    var isConfirming = false

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let eventLog: EventLog
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private let capacityRead = LatestRead()
    /// 마지막 스캔에서 훑은 폴더들. 이 안쪽의 항목만 옮길 수 있다.
    @ObservationIgnored private var scannedRoots: [URL] = []
    @ObservationIgnored private let home = FileManager.default.homeDirectoryForCurrentUser

    @ObservationIgnored private let defaults: UserDefaults
    private static let trendKey = "StorageTrend.v1"
    private static let breakdownKey = "StorageBreakdown.v1"

    init(settings: SettingsStore, eventLog: EventLog, defaults: UserDefaults = .standard) {
        self.settings = settings
        self.eventLog = eventLog
        self.defaults = defaults
        breakdown = defaults.data(forKey: Self.breakdownKey).flatMap { try? JSONDecoder().decode(StorageBreakdown.self, from: $0) }
        refreshCapacity() // 위젯을 처음 펼칠 때 "읽지 못했습니다" 가 스치지 않게 미리 읽는다.
    }

    var folders: [URL] { StorageFolders.resolve(settings.settings.storageScanFolders, home: home) }
    var isBusy: Bool { phase == .scanning || phase == .trashing || isConfirming }
    var selectedItems: [ScannedItem] { items.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.allocatedSize } }

    /// 0…1. 폴더 수가 같다고 보고 폴더 안 진행률을 이어 붙인 대략의 값.
    var scanFraction: Double {
        guard folderCount > 0 else { return 0 }
        let within = itemsTotal > 0 ? Double(itemsDone) / Double(itemsTotal) : 0
        return min(1, (Double(folderIndex) + within) / Double(folderCount))
    }

    /// 범위 밖이거나 보호·민감 경로면 옮길 수 없다(목록에서 자물쇠로 보이고 체크할 수 없다).
    func isLocked(_ item: ScannedItem) -> Bool { DeletionPolicy.rejection(for: item, within: scannedRoots, home: home) != nil }

    func refreshCapacity() {
        let home = home
        capacityRead.load({ try? volumeCapacity(for: home) }) { [weak self] in
            self?.capacity = $0
            self?.updateTrend()
        }
    }

    private func updateTrend() {
        guard let used = capacity?.used else { change = nil; return }
        var trend = defaults.data(forKey: Self.trendKey).flatMap { try? JSONDecoder().decode(StorageTrend.self, from: $0) } ?? StorageTrend()
        let now = Date()
        if trend.record(used: used, now: now) { defaults.set(try? JSONEncoder().encode(trend), forKey: Self.trendKey) }
        change = trend.change(used: used, now: now)
    }

    // MARK: 종류별 크기

    var parts: [StorageBreakdown.Part] { capacity.flatMap { breakdown?.parts(used: $0.used) } ?? [] }

    /// 폴더를 지운 뒤 하루를 기다리지 않게 `force` 로 바로 다시 구할 수 있다.
    func refreshBreakdown(force: Bool = false) {
        let access = Self.hasFullDiskAccess(home)
        let used = capacity?.used ?? breakdown?.used ?? 0
        guard !isMeasuring, force || breakdown?.isStale(now: Date(), used: used, fullAccess: access) ?? true else { return }
        isMeasuring = true
        let home = home
        let started = ContinuousClock.now
        Task { [weak self, first = force || breakdown == nil] in
            // 처음과 "다시 계산"은 사용자가 기다리므로 조금 서두르고, 다음부터는 눈에 띄지 않게 돈다.
            let result = await Task.detached(priority: first ? .utility : .background) {
                StorageBreakdown.measure(home: home, fullAccess: access, isCancelled: { false })
            }.value
            guard let self, var result else { return }
            result.used = used
            self.isMeasuring = false
            self.breakdown = result
            self.defaults.set(try? JSONEncoder().encode(result), forKey: Self.breakdownKey)
            self.eventLog.log("storage", "breakdown", ["fullAccess": String(access), "ms": String(Int((ContinuousClock.now - started) / .milliseconds(1)))])
            self.refreshCapacity()
        }
    }

    /// 전체 디스크 접근은 묻는 API 가 없다. 그 권한이 있어야만 열리는 파일을 열어 본다(요청 창은 뜨지 않는다).
    private static func hasFullDiskAccess(_ home: URL) -> Bool {
        let fd = open(home.path + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    // MARK: 스캔

    func startScan() {
        guard !isBusy else { return }
        scanGeneration += 1
        let generation = scanGeneration
        let targets = folders
        scannedRoots = targets
        phase = .scanning
        items = []
        selected = []
        summary = nil
        folderCount = targets.count
        folderIndex = 0
        itemsDone = 0
        itemsTotal = 0
        skippedFolders = 0
        eventLog.log("storage", "scanStart", ["folders": String(targets.count)])
        let started = ContinuousClock.now
        scanTask = Task { [weak self] in
            var found: [String: ScannedItem] = [:]
            for (index, folder) in targets.enumerated() {
                if Task.isCancelled { break }
                guard let self else { return }
                self.folderIndex = index
                self.itemsDone = 0
                self.itemsTotal = 0
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
                      await Self.canList(folder) else {
                    self.skippedFolders += 1
                    continue
                }
                let result = await Self.scan(folder) { [weak self] done, total in
                    Task { @MainActor in
                        // 다음 폴더나 새 스캔으로 넘어간 뒤 늦게 도착한 진행률은 버린다.
                        guard let self, self.scanGeneration == generation, self.folderIndex == index,
                              self.phase == .scanning else { return }
                        self.itemsDone = done
                        self.itemsTotal = total
                    }
                }
                for item in result { found[item.id] = item }
            }
            guard let self else { return }
            let cancelled = Task.isCancelled
            let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
            self.finishScan(found.values.sorted { $0.allocatedSize != $1.allocatedSize ? $0.allocatedSize > $1.allocatedSize : $0.id < $1.id },
                            cancelled: cancelled, ms: ms)
        }
    }

    func cancelScan() { scanTask?.cancel() }

    private func finishScan(_ result: [ScannedItem], cancelled: Bool, ms: Int) {
        scanTask = nil
        items = cancelled ? [] : result
        folderIndex = folderCount
        phase = cancelled ? .cancelled : .done
        eventLog.log("storage", cancelled ? "scanCancelled" : "scanDone", [
            "items": String(result.count), "bytes": String(result.reduce(0) { $0 + $1.allocatedSize }),
            "skippedFolders": String(skippedFolders), "ms": String(ms),
        ])
        refreshCapacity()
    }

    /// 권한이 막힌 폴더는 있는 것으로 보이지만 열리지 않는다. 안 가리면 "항목이 없습니다"로 읽힌다.
    @concurrent
    private static func canList(_ folder: URL) async -> Bool {
        guard let dir = opendir(folder.path) else { return false }
        closedir(dir)
        return true
    }

    /// 진행 콜백은 `@Sendable` 이어야 하고 메인으로 넘기는 일이 잦지 않게 50 ms 에 한 번만 보낸다.
    @concurrent
    private static func scan(_ folder: URL, report: @escaping @Sendable (Int, Int) -> Void) async -> [ScannedItem] {
        var last = ContinuousClock.now
        return StorageScanner.scan(root: folder, isCancelled: { Task.isCancelled }, progress: { done, total in
            let now = ContinuousClock.now
            if done == total || now - last >= .milliseconds(50) {
                last = now
                report(done, total)
            }
        })
    }

    // MARK: 휴지통

    /// 고른 항목을 `DeletionPolicy` 로 옮긴다(각 항목은 직전에 다시 확인). 확인 창은 부르는 쪽이 이미 거쳤다.
    func trashSelected(ids: Set<String>? = nil) {
        guard !isBusy else { return }
        let targetIDs = ids ?? selected
        let chosen = items.filter { targetIDs.contains($0.id) && !isLocked($0) }
        guard !chosen.isEmpty else { return }
        phase = .trashing
        let home = home
        let roots = scannedRoots
        let started = ContinuousClock.now
        Task { [weak self] in
            let results = await Self.trash(chosen, within: roots, home: home)
            guard let self else { return }
            let summary = DeletionPolicy.summarize(results)
            let gone = Set(results.compactMap { item, result -> String? in
                switch result {
                case .success: item.id
                case .failure(let error): (error as? DeletionError) == .missing ? item.id : nil
                }
            })
            self.items.removeAll { gone.contains($0.id) }
            self.selected = []
            self.summary = summary
            self.phase = .done
            self.eventLog.log("storage", "trash", [
                "moved": String(summary.moved), "bytes": String(summary.movedBytes),
                "changed": String(summary.skippedChanged), "missing": String(summary.skippedMissing),
                "protected": String(summary.skippedProtected), "failed": String(summary.failed),
                "ms": String(Int((ContinuousClock.now - started) / .milliseconds(1))),
            ])
            self.refreshCapacity()
        }
    }

    @concurrent
    private static func trash(_ items: [ScannedItem], within roots: [URL], home: URL) async -> [(ScannedItem, Result<URL, Error>)] {
        DeletionPolicy.moveToTrash(items, within: roots, home: home)
    }
}

/// 정리 창 하나(재사용). 위젯을 누르면 `show()`.
@MainActor
final class StorageDetailWindowController: NSObject, NSWindowDelegate {
    let model: StorageCleanupModel
    private var window: NSWindow?

    init(model: StorageCleanupModel) {
        self.model = model
    }

    func show() {
        model.refreshCapacity()
        model.refreshBreakdown()
        model.picked = model.hoveredKind
        model.hoveredKind = nil
        if window == nil {
            let hosting = NSHostingController(rootView: StorageDetailView(model: model, confirm: { [weak self] count, bytes in
                await self?.confirmTrash(count: count, bytes: bytes) ?? false
            }))
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "저장공간 정리")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 560, height: 560))
            window.minSize = NSSize(width: 460, height: 400)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// 총 크기를 보여 주고 묻는다. 기본 단추는 취소다. 휴지통으로 옮길 뿐 공간은 휴지통을 비워야 확보된다는 점도 알린다.
    private func confirmTrash(count: Int, bytes: Int64) async -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "\(count)개 항목(\(StorageFormat.bytes(bytes)))을 휴지통으로 옮길까요?")
        alert.informativeText = String(localized: "영구 삭제가 아닙니다. 휴지통에서 되돌릴 수 있고, 디스크 공간은 휴지통을 비워야 확보됩니다. 스캔 뒤 바뀐 항목은 건너뜁니다.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "취소")).keyEquivalent = "\r"
        let move = alert.addButton(withTitle: String(localized: "휴지통으로 옮기기"))
        move.hasDestructiveAction = true
        move.keyEquivalent = ""
        NSApp.activate()
        let response: NSApplication.ModalResponse
        if let window { response = await alert.beginSheetModal(for: window) } else { response = alert.runModal() }
        return response == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        model.cancelScan()
    }
}

enum StorageFormat {
    /// Finder 와 같은 10진 단위. 0 은 "Zero KB" 대신 "0 KB".
    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: value)
    }

    /// 0.5 GB 안쪽은 캐시가 드나드는 정도라 변화로 치지 않는다.
    static func change(_ c: StorageTrend.Change) -> String {
        let span = c.days == 1 ? String(localized: "어제부터") : String(localized: "\(c.days)일 동안")
        guard abs(c.bytes) >= 500_000_000 else { return String(localized: "\(span) 거의 그대로") }
        return String(localized: "storage.change", defaultValue: "\(span) \(CompactText.disk(abs(c.bytes))) \(c.bytes > 0 ? String(localized: "더 씀") : String(localized: "비움"))")
    }
}

struct StorageDetailView: View {
    let model: StorageCleanupModel
    let confirm: (_ count: Int, _ bytes: Int64) async -> Bool
    private static let visibleCount = 200
    @State private var focus: StorageKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            // 겹쳐 두고 바꿔야 나가는 목록이 들어오는 목록을 밀지 않는다.
            ZStack(alignment: .topLeading) {
                if let kind = model.picked, let breakdown = model.breakdown {
                    // id 가 있어야 종류를 바꿨을 때 앞 목록의 스크롤 위치가 남지 않는다.
                    StorageFolderList(kind: kind, breakdown: breakdown, model: model).id(kind).transition(Self.swap)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(String(localized: "스캔 대상: ") + (model.folders.isEmpty ? String(localized: "없음") : model.folders.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        controls
                        if let summary = model.summary { summaryView(summary) }
                        list
                        footer
                    }
                    .transition(Self.swap)
                }
            }
            .animation(Ease.out(0.16), value: model.picked)
        }
        .padding(16)
        .frame(minWidth: 460, minHeight: 400)
    }

    private static let swap = AnyTransition.asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.06)))

    private func pick(_ kind: StorageKind) { model.picked = model.picked == kind ? nil : kind }

    // MARK: 위

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let capacity = model.capacity {
                HStack {
                    Text("여유 \(StorageFormat.bytes(capacity.availableImportant))").font(.title3.weight(.semibold))
                    Spacer()
                    Text("전체 \(StorageFormat.bytes(capacity.total))").foregroundStyle(.secondary)
                }
                if let breakdown = model.breakdown {
                    StorageKindBar(parts: model.parts, breakdown: breakdown, total: capacity.total, focus: $focus, picked: model.picked, pick: pick).frame(height: 18)
                    StorageLegend(parts: model.parts, breakdown: breakdown, picked: model.picked, focus: $focus, pick: pick).font(.caption)
                    if !breakdown.fullAccess {
                        HStack {
                            Text("전체 디스크 접근을 켜면 문서·사진·앱 데이터도 나눠 보입니다").font(.caption).foregroundStyle(.secondary)
                            Button("설정 열기") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
                            }
                            .controlSize(.small)
                        }
                    }
                } else {
                    StorageUsageBar(capacity: capacity).frame(height: 18)
                    if model.isMeasuring { Text("종류별 크기를 구하는 중…").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        switch model.phase {
        case .scanning:
            HStack(spacing: 10) {
                ProgressView(value: model.scanFraction)
                Text(String(localized: "폴더 \(min(model.folderIndex + 1, model.folderCount))/\(model.folderCount)") + (model.itemsTotal > 0 ? String(localized: " · 항목 \(model.itemsDone)/\(model.itemsTotal)") : ""))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                Button("취소") { model.cancelScan() }
            }
        case .trashing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("휴지통으로 옮기는 중").foregroundStyle(.secondary)
            }
        case .idle, .done, .cancelled:
            HStack {
                Button(model.phase == .idle ? "스캔 시작" : "다시 스캔") { model.startScan() }
                    .disabled(model.folders.isEmpty)
                if model.phase == .cancelled { Text("스캔을 취소했습니다").foregroundStyle(.secondary) }
                if model.phase == .done, model.skippedFolders > 0 {
                    Text("없거나 읽을 수 없는 폴더 \(model.skippedFolders)개 건너뜀").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func summaryView(_ s: TrashSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("\(s.moved)개(\(StorageFormat.bytes(s.movedBytes)))를 휴지통으로 옮겼습니다", systemImage: "trash")
            if s.moved > 0 { Text("공간은 휴지통을 비워야 확보됩니다.").font(.caption).foregroundStyle(.secondary) }
            if s.skippedChanged > 0 {
                Label("스캔 뒤 바뀌어서 건너뜀 \(s.skippedChanged)개 — 다시 스캔한 뒤 확인하세요", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if s.skippedMissing > 0 { Text("이미 없어진 항목 \(s.skippedMissing)개").foregroundStyle(.secondary) }
            if s.skippedProtected > 0 { Text("보호 경로이거나 스캔 범위 밖이라 건너뜀 \(s.skippedProtected)개").foregroundStyle(.secondary) }
            if s.failed > 0 { Label("옮기지 못함 \(s.failed)개", systemImage: "xmark.circle").foregroundStyle(.red) }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 목록

    @ViewBuilder private var list: some View {
        if model.items.isEmpty {
            VStack {
                Spacer()
                Text(emptyText).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(model.items.prefix(Self.visibleCount)) { item in
                StorageRow(item: item, model: model)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .disabled(model.isBusy)
            if model.items.count > Self.visibleCount {
                Text("큰 항목 \(Self.visibleCount)개만 보여 줍니다 (전체 \(model.items.count)개)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var emptyText: String {
        switch model.phase {
        case .idle: String(localized: "‘스캔 시작’을 누르면 설정한 폴더 안의 큰 항목을 찾습니다.\n위의 종류를 누르면 그 안의 큰 폴더를 보여 줍니다.")
        case .scanning: String(localized: "스캔하는 중…")
        case .trashing: ""
        case .cancelled: String(localized: "스캔을 취소했습니다.")
        case .done: String(localized: "항목이 없습니다.")
        }
    }

    // MARK: 아래

    private var footer: some View {
        HStack {
            Text(model.selected.isEmpty ? "항목을 선택하세요" : "선택 \(model.selected.count)개 · \(StorageFormat.bytes(model.selectedBytes))")
                .foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("휴지통으로 옮기기") {
                guard !model.isBusy else { return }
                let ids = model.selected
                let count = ids.count
                let bytes = model.selectedBytes
                model.isConfirming = true
                Task {
                    let confirmed = await confirm(count, bytes)
                    model.isConfirming = false
                    if confirmed { model.trashSelected(ids: ids) }
                }
            }
            .disabled(model.selected.isEmpty || model.isBusy)
        }
    }
}

private struct StorageRow: View {
    let item: ScannedItem
    let model: StorageCleanupModel

    private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }

    var body: some View {
        HStack(spacing: 8) {
            if model.isLocked(item) {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).frame(width: 18)
                    .help("보호·민감 경로라 옮길 수 없습니다")
                    .accessibilityLabel("보호됨, 옮길 수 없음")
            } else {
                Toggle("", isOn: Binding(
                    get: { model.selected.contains(item.id) },
                    set: { if $0 { model.selected.insert(item.id) } else { model.selected.remove(item.id) } }))
                    .labelsHidden().toggleStyle(.checkbox)
            }
            Image(systemName: item.isDirectory ? "folder" : "doc").foregroundStyle(.secondary).frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text((item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 8)
            Text(StorageFormat.bytes(item.allocatedSize)).monospacedDigit().foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .contextMenu { Button("Finder에서 보기") { reveal() } }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Finder에서 보기") { reveal() }
    }
}

extension StorageKind {
    /// 시스템 설정의 저장 공간 막대와 같은 차례의 색(앱 빨강 · 문서 주황 · 사진 노랑 · 개발 초록 · 시스템 회색)을 어두운 바탕에 맞춰 누그러뜨렸다.
    var color: Color {
        switch self {
        case .apps: Color(red: 0.98, green: 0.42, blue: 0.38)
        case .appData: Color(red: 0.36, green: 0.60, blue: 1.00)
        case .documents: Color(red: 0.98, green: 0.65, blue: 0.29)
        case .photos: Color(red: 0.98, green: 0.84, blue: 0.35)
        case .developer: Color(red: 0.29, green: 0.79, blue: 0.57)
        case .system: Color(red: 0.49, green: 0.52, blue: 0.58)
        case .macOS: Color(red: 0.68, green: 0.71, blue: 0.76)
        }
    }

    var symbol: String {
        switch self {
        case .apps: "square.grid.2x2.fill"
        case .appData: "shippingbox.fill"
        case .documents: "doc.fill"
        case .photos: "photo.fill"
        case .developer: "hammer.fill"
        case .system: "gearshape.fill"
        case .macOS: "apple.logo"
        }
    }
}

/// 종류별 색 막대(창·위젯 공용). 올리거나 고른 칸만 남기고 나머지는 흐려진다.
struct StorageKindBar: View {
    let parts: [StorageBreakdown.Part]
    let breakdown: StorageBreakdown
    let total: Int64
    @Binding var focus: StorageKind?
    /// 정리 창에서 고른 종류. 마우스가 떠나도 이 칸은 밝게 남는다.
    var picked: StorageKind?
    var pick: ((StorageKind) -> Void)?
    private static let gap: CGFloat = 2

    private func width(_ part: StorageBreakdown.Part, in full: CGFloat) -> CGFloat {
        max(3, full * CGFloat(part.bytes) / CGFloat(max(total, 1)) - Self.gap)
    }

    private func kind(at x: CGFloat, in full: CGFloat) -> StorageKind? {
        var end: CGFloat = 0
        for part in parts {
            end += width(part, in: full) + Self.gap
            if x < end { return part.kind }
        }
        return nil
    }

    var body: some View {
        GeometryReader { proxy in
            let shape = RoundedRectangle(cornerRadius: proxy.size.height / 4, style: .continuous)
            let lit = focus ?? picked
            HStack(spacing: Self.gap) {
                ForEach(parts) { part in
                    shape.fill(LinearGradient(colors: [part.kind.color.mix(with: .white, by: 0.14), part.kind.color], startPoint: .top, endPoint: .bottom))
                        .opacity(lit == nil || lit == part.kind ? 1 : 0.3)
                        .frame(width: width(part, in: proxy.size.width))
                }
                shape.fill(.primary.opacity(0.1))
            }
            .animation(Ease.out(0.12), value: lit)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                let next: StorageKind? = if case .active(let point) = phase { kind(at: point.x, in: proxy.size.width) } else { nil }
                if focus != next { focus = next }
            }
            .modifier(PickOnTap(pick: pick) { kind(at: $0.x, in: proxy.size.width) })
        }
        .accessibilityElement()
        .accessibilityLabel("저장공간 구성")
        .accessibilityValue(parts.map { "\(breakdown.title($0.kind)) \(CompactText.disk($0.bytes))" }.joined(separator: ", "))
    }
}

/// 정리 창의 범례: 네 열로 줄을 맞추고 크기는 오른쪽에 모은다.
struct StorageLegend: View {
    let parts: [StorageBreakdown.Part]
    let breakdown: StorageBreakdown
    let picked: StorageKind?
    @Binding var focus: StorageKind?
    let pick: (StorageKind) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 2) {
            ForEach(parts) { part in
                Button { pick(part.kind) } label: { HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(part.kind.color).frame(width: 8, height: 8)
                    Text(breakdown.title(part.kind))
                    Spacer(minLength: 4)
                    Text(CompactText.disk(part.bytes)).foregroundStyle(.secondary).monospacedDigit()
                }
                .lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(picked == part.kind ? 0.12 : focus == part.kind ? 0.06 : 0)))
                .contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .storageFocus(part.kind, $focus)
                .accessibilityLabel("\(breakdown.title(part.kind)) \(CompactText.disk(part.bytes)), 큰 폴더 보기")
                .accessibilityAddTraits(picked == part.kind ? .isSelected : [])
            }
        }
        .padding(.horizontal, -6)
    }
}

/// 막대의 칸을 누르면 그 종류를 고른다. 카드의 막대는 카드 전체가 단추라 붙이지 않는다.
private struct PickOnTap: ViewModifier {
    let pick: ((StorageKind) -> Void)?
    let kind: (CGPoint) -> StorageKind?

    func body(content: Content) -> some View {
        if let pick { content.onTapGesture { if let kind = kind($0) { pick(kind) } } } else { content }
    }
}

/// 고른 종류 안에서 큰 폴더들. 보기만 하고 지우지 않는다(지워도 되는지는 폴더마다 달라 Finder 에서 직접 본다).
private struct StorageFolderList: View {
    let kind: StorageKind
    let breakdown: StorageBreakdown
    let model: StorageCleanupModel

    var body: some View {
        let folders = breakdown.folders.filter { $0.kind == kind }
        let bytes = model.parts.first { $0.kind == kind }?.bytes ?? 0
        let rest = bytes - folders.reduce(0) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: kind.symbol).foregroundStyle(kind.color).accessibilityHidden(true)
                Text(breakdown.title(kind)).font(.headline)
                Text(CompactText.disk(bytes)).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("큰 항목 찾기") { model.picked = nil }.controlSize(.small)
            }
            if let note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(folders) { StorageFolderRow(folder: $0, largest: folders.first?.bytes ?? 1) }
                    if !folders.isEmpty, rest > 100_000_000 {
                        HStack { Text("그 외 작은 폴더"); Spacer(); Text(CompactText.disk(rest)).monospacedDigit() }
                            .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 6)
                    }
                }
                .padding(.bottom, 12)
            }
            // 아래로 더 있는 목록이 글자 중간에서 잘려 보이지 않게.
            .mask { VStack(spacing: 0) { Rectangle(); LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14) } }
            .padding(.horizontal, -8)
            HStack {
                Text(model.isMeasuring ? "다시 계산하는 중… 1분쯤 걸립니다" : "\(breakdown.date.formatted(.relative(presentation: .named))) 계산한 값")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("다시 계산") { model.refreshBreakdown(force: true) }.controlSize(.small).disabled(model.isMeasuring)
            }
        }
    }

    private var note: String? {
        switch kind {
        case .system where !breakdown.fullAccess: String(localized: "전체 디스크 접근이 없어 문서·사진·앱 데이터까지 함께 묶인 값입니다.")
        case .system: String(localized: "검색 색인, 임시 파일, 메모리 스왑처럼 macOS가 스스로 관리하는 파일입니다. 폴더를 직접 지우지 마세요. 재시동하면 스왑과 임시 파일이 줄어듭니다.")
        case .macOS: String(localized: "운영체제와 기본 제공 자료입니다. 줄일 수 없습니다.")
        case .developer: String(localized: "숨김 폴더에는 AI 대화 기록과 설정이 들어 있을 수 있으니 지우기 전에 내용을 확인하세요.")
        default: nil
        }
    }
}

private struct StorageFolderRow: View {
    let folder: StorageBreakdown.Folder
    let largest: Int64
    @State private var hovering = false

    private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: folder.path)]) }

    private struct Look { let name: String; let icon: NSImage }
    /// 앱을 찾고 아이콘을 읽는 일은 폴더마다 한 번만 한다(올릴 때마다 줄을 다시 그린다).
    private static var looks: [String: Look] = [:]

    /// 앱 데이터 폴더는 이름이 번들 ID 라 앱 이름과 아이콘으로, 시스템이 받아 둔 개발 자료는 풀어 쓴 이름으로 보인다.
    private var look: Look {
        if let known = Self.looks[folder.path] { return known }
        let raw = (folder.path as NSString).lastPathComponent
        let shown = FileManager.default.displayName(atPath: folder.path)
        let workspace = NSWorkspace.shared
        let owner = StorageFolderName(raw)
        let found: Look = if raw.hasSuffix("SimulatorRuntime") { Look(name: String(localized: "iOS 시뮬레이터 실행 환경"), icon: workspace.icon(forFile: folder.path)) }
            else if raw.hasSuffix("MetalToolchain") { Look(name: String(localized: "Metal 개발 도구"), icon: workspace.icon(forFile: folder.path)) }
            else if raw.hasSuffix("AppleDeveloperDocumentation") { Look(name: String(localized: "Apple 개발 문서"), icon: workspace.icon(forFile: folder.path)) }
            else if shown != raw { Look(name: shown, icon: workspace.icon(forFile: folder.path)) }
            else if raw.hasSuffix(".app") { Look(name: String(raw.dropLast(4)), icon: workspace.icon(forFile: folder.path)) }
            else if let app = owner.bundleIDs.lazy.compactMap({ workspace.urlForApplication(withBundleIdentifier: $0) }).first {
                Look(name: app.deletingPathExtension().lastPathComponent, icon: workspace.icon(forFile: app.path))
            } else {
                Look(name: owner.plain, icon: workspace.icon(forFile: folder.kind == .appData && FileManager.default.fileExists(atPath: "/Applications/\(owner.plain).app") ? "/Applications/\(owner.plain).app" : folder.path))
            }
        Self.looks[folder.path] = found
        return found
    }

    private var place: String {
        let parent = (folder.path as NSString).deletingLastPathComponent
        return parent == NSHomeDirectory() ? String(localized: "홈 폴더") : (parent as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        let look = look
        Button(action: reveal) {
            HStack(spacing: 8) {
                Image(nsImage: look.icon).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(look.name).lineLimit(1).truncationMode(.middle)
                    Text(hovering ? String(localized: "Finder에서 보기") : place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 8)
                Capsule().fill(.primary.opacity(0.08)).frame(width: 90, height: 5)
                    .overlay(alignment: .leading) { Capsule().fill(folder.kind.color).frame(width: max(3, 90 * CGFloat(folder.bytes) / CGFloat(max(largest, 1)))) }
                    .accessibilityHidden(true)
                Text(CompactText.disk(folder.bytes)).monospacedDigit().frame(width: 62, alignment: .trailing)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(hovering ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(look.name) \(CompactText.disk(folder.bytes))")
        .accessibilityHint("Finder에서 보기")
    }
}

/// 숫자는 크게, 단위는 작고 흐리게.
struct StorageAmount: View {
    let bytes: Int64
    let size: CGFloat

    var body: some View {
        let text = CompactText.disk(bytes).split(separator: " ")
        HStack(alignment: .firstTextBaseline, spacing: size * 0.13) {
            Text(text[0]).font(.system(size: size, weight: .semibold)).monospacedDigit()
            Text(text[1]).font(.system(size: max(9, size * 0.62), weight: .medium)).opacity(0.72)
        }
    }
}

/// 카드의 "많이 쓰는 셋": 아이콘·이름 아래 크기.
struct StorageTopKinds: View {
    let parts: [StorageBreakdown.Part]
    let breakdown: StorageBreakdown
    @Binding var focus: StorageKind?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(parts.sorted { $0.bytes > $1.bytes }.prefix(3)) { part in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 3.5) {
                        Image(systemName: part.kind.symbol).font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(part.kind.color).frame(width: 12)
                        Text(breakdown.title(part.kind)).font(.system(size: 9.5)).foregroundStyle(.notchSecondary).minimumScaleFactor(0.75)
                    }
                    StorageAmount(bytes: part.bytes, size: 13)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .storageFocus(part.kind, $focus)
            }
        }
        .accessibilityHidden(true) // 막대가 이름과 크기를 읽는다.
    }
}

private extension View {
    /// 올리면 그 종류만 남기고 나머지를 흐린다.
    func storageFocus(_ kind: StorageKind, _ focus: Binding<StorageKind?>) -> some View {
        opacity(focus.wrappedValue == nil || focus.wrappedValue == kind ? 1 : 0.45)
            .animation(Ease.out(0.12), value: focus.wrappedValue)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { focus.wrappedValue = kind } else if focus.wrappedValue == kind { focus.wrappedValue = nil }
            }
    }
}

/// 종류별 크기를 아직 못 구했을 때의 사용률 막대(창·위젯 공용). 색은 남은 양이 모자랄 때만 바뀐다(`VolumeCapacity.level`).
struct StorageUsageBar: View {
    let capacity: VolumeCapacity

    private var color: Color {
        switch capacity.level {
        case .critical: .red
        case .low: .orange
        case .plenty: .primary.opacity(0.42)
        }
    }

    var body: some View {
        let fraction = capacity.total > 0 ? Double(capacity.used) / Double(capacity.total) : 0
        let state = switch capacity.level { case .plenty: ""; case .low: String(localized: ", 여유 적음"); case .critical: String(localized: ", 여유 부족") }
        GeometryReader { proxy in
            let shape = RoundedRectangle(cornerRadius: proxy.size.height / 4, style: .continuous)
            HStack(spacing: 2) {
                shape.fill(color).frame(width: max(4, proxy.size.width * fraction - 2))
                shape.fill(.primary.opacity(0.1))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("저장공간 사용률")
        .accessibilityValue("\(Int((fraction * 100).rounded()))%\(state)")
    }
}
