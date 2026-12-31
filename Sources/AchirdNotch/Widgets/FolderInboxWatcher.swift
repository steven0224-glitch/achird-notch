import AchirdCore
import AppKit
import Observation

/// 캡처 폴더와 다운로드 폴더를 지켜본다. 폴더가 바뀔 때만 깨어나고, 설정을 켜기 전에는 폴더를 읽지 않는다(권한 창이 뜨지 않게).
@MainActor @Observable
final class FolderInboxWatcher {
    /// 설정에서 켰지만 읽지 못한 폴더(권한 없음·없는 폴더).
    private(set) var unreadable: Set<FolderInbox.Kind> = []
    @ObservationIgnored var onCapture: ((URL) -> Void)?
    @ObservationIgnored var onDownload: ((URL) -> Void)?

    private let settings: SettingsStore
    private let downloads: URL
    private let captureLocation: () -> String?
    @ObservationIgnored private var watches: [URL: Watch] = [:]
    @ObservationIgnored private var locationObservation: LocationObserver?
    @ObservationIgnored private var retryTask: Task<Void, Never>?

    @MainActor private final class Watch {
        var kinds: Set<FolderInbox.Kind>
        var inbox: FolderInbox?
        var source: (any DispatchSourceFileSystemObject)?
        var scanning = false
        var dirty = false
        /// 1초 뒤 다시 보기. 하나만 둔다.
        var recheck: Task<Void, Never>?
        init(kinds: Set<FolderInbox.Kind>) { self.kinds = kinds }
    }

    init(settings: SettingsStore, downloads: URL = .downloadsDirectory,
         captureLocation: @escaping () -> String? = { UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") }) {
        self.settings = settings
        self.downloads = downloads
        self.captureLocation = captureLocation
    }

    func start() {
        locationObservation = LocationObserver { [weak self] in self?.sync() }
        observeContinuously({ [settings] in _ = (settings.settings.shelfAddsCaptures, settings.settings.shelfWatchesDownloads) },
                            onChange: { [weak self] in self?.sync() })
        // 빠졌던 외장 디스크가 돌아오면 다시 잡는다.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.retry() }
        }
        sync()
    }

    /// 권한을 주고 돌아왔을 때 다시 해 본다.
    func retry() { if !unreadable.isEmpty { sync() } }

    func sync() {
        var wanted: [URL: Set<FolderInbox.Kind>] = [:]
        if settings.settings.shelfAddsCaptures { wanted[FolderInbox.captureFolder(location: captureLocation()), default: []].insert(.capture) }
        if settings.settings.shelfWatchesDownloads { wanted[downloads.standardizedFileURL, default: []].insert(.download) }
        for (folder, watch) in watches where wanted[folder] == nil {
            watch.source?.cancel()
            watch.recheck?.cancel()
            watches[folder] = nil
        }
        unreadable.formIntersection(wanted.values.flatMap(\.self))
        for (folder, kinds) in wanted {
            if let watch = watches[folder] {
                watch.kinds = kinds
            } else {
                let watch = Watch(kinds: kinds)
                watches[folder] = watch
                scan(folder, watch)
            }
        }
    }

    /// 폴더를 메인 밖에서 읽는다. 읽는 사이 또 바뀌면 끝나고 한 번 더 읽는다.
    private func scan(_ folder: URL, _ watch: Watch) {
        guard !watch.scanning else { watch.dirty = true; return }
        watch.scanning = true
        watch.dirty = false
        watch.recheck?.cancel()
        watch.recheck = nil
        let inbox = watch.inbox
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> (inbox: FolderInbox, arrivals: [FolderInbox.Arrival], again: Bool)? in
                guard let entries = try? FolderInbox.entries(in: folder) else { return nil }
                guard var inbox else { return (FolderInbox(existing: entries), [], false) }
                let (arrivals, again) = inbox.scan(entries, at: .now, kind: { FolderInbox.kind(of: folder.appending(path: $0)) },
                                                   stamped: { FolderInbox.stamped(folder.appending(path: $0)) })
                return (inbox, arrivals, again)
            }.value
            guard let self, self.watches[folder] === watch else { return }
            watch.scanning = false
            guard let result else { return self.lost(folder, watch) }
            watch.inbox = result.inbox
            if watch.source == nil {
                guard self.listen(to: folder, watch) else { return self.lost(folder, watch) }
                watch.dirty = true // 첫 목록과 지켜보기 사이에 생긴 파일을 놓치지 않는다.
            }
            self.unreadable.subtract(watch.kinds)
            for arrival in result.arrivals where watch.kinds.contains(arrival.kind) {
                let url = folder.appending(path: arrival.name)
                arrival.kind == .capture ? self.onCapture?(url) : self.onDownload?(url)
            }
            if watch.dirty {
                self.scan(folder, watch)
            } else if result.again {
                self.recheck(folder, watch)
            }
        }
    }

    private func recheck(_ folder: URL, _ watch: Watch) {
        watch.recheck = Task { [weak self, weak watch] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if let self, let watch, self.watches[folder] === watch { self.scan(folder, watch) }
        }
    }

    /// 읽지 못하면 지켜보기를 풀어 다음 `sync` 가 처음부터 다시 하게 한다.
    private func lost(_ folder: URL, _ watch: Watch) {
        watch.source?.cancel()
        watch.recheck?.cancel()
        watches[folder] = nil
        unreadable.formUnion(watch.kinds)
        // 이름을 바꿨다 되돌리거나 지웠다 다시 만든 폴더는 알려 주는 신호가 없어 30초마다 확인한다.
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.retry()
        }
    }

    private func listen(to folder: URL, _ watch: Watch) -> Bool {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        source.setEventHandler { [weak self, weak watch, weak source] in
            MainActor.assumeIsolated {
                guard let self, let watch, let source, self.watches[folder] === watch else { return }
                // 폴더 자체가 옮겨지거나 지워졌거나 디스크가 빠졌다. 같은 자리의 폴더를 다시 잡는다.
                if source.data.isDisjoint(with: [.delete, .rename, .revoke]) {
                    self.scan(folder, watch)
                } else {
                    source.cancel()
                    watch.recheck?.cancel()
                    self.watches[folder] = nil
                    self.sync()
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watch.source = source
        return true
    }
}

/// 캡처 저장 위치(다른 앱의 기본값)가 바뀌면 알린다.
private final class LocationObserver: NSObject {
    private let defaults = UserDefaults(suiteName: "com.apple.screencapture")
    private let changed: @MainActor () -> Void

    init(changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        super.init()
        defaults?.addObserver(self, forKeyPath: "location", options: [], context: nil)
    }

    deinit { defaults?.removeObserver(self, forKeyPath: "location") }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        Task { @MainActor [changed] in changed() }
    }
}
