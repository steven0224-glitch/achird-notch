import AppKit
import Foundation
import UniformTypeIdentifiers

/// 클립보드 항목에서 선반으로 옮길 수 있는 내용.
public enum ClipboardShelfPayload: Equatable, Sendable {
    case text(String)
    case link(URL)
    case files([URL])
    case image(Data)

    /// 비밀번호 관리자 등 무시 앱 출처이거나 선반이 받을 수 없는 항목이면 nil.
    public static func make(
        from item: ClipboardItem,
        ignoredBundleIDs: Set<String>,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> ClipboardShelfPayload? {
        // 선반은 평문 저장이라 무시 목록에 든 앱의 출처 항목은 옮기지 않는다.
        if ClipboardPolicy.shouldIgnore(
            types: [],
            sourceBundleID: item.sourceBundleID,
            frontmostBundleID: nil,
            ignoreConcealed: false,
            ignoredBundleIDs: ignoredBundleIDs,
            imageBytes: nil
        ) {
            return nil
        }
        switch item.content {
        case .text(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let link = webLink(from: trimmed) { return .link(link) }
            return .text(text)
        case .files(let urls):
            let existing = urls.filter { $0.isFileURL && fileExists($0) }
            return existing.isEmpty ? nil : .files(existing)
        case .image(let png):
            guard !png.isEmpty, png.count <= ClipboardPolicy.maxImageBytes else { return nil }
            return .image(png)
        }
    }

    private static func webLink(from trimmed: String) -> URL? {
        guard !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }
}

/// 테스트에서 드래그 세션 없이 파일 약속 수신 경로를 검증하기 위한 얇은 경계.
public protocol FilePromiseReceiving {
    var fileTypes: [String] { get }
    var fileNames: [String] { get }
    func receivePromisedFiles(
        atDestination destinationDir: URL,
        options: [AnyHashable: Any],
        operationQueue: OperationQueue,
        reader: @escaping (URL, (any Error)?) -> Void
    )
}

extension NSFilePromiseReceiver: FilePromiseReceiving {}

/// `receivePromisedFiles` 의 실제 모양. 취소·실패 때 AppKit 이 nil URL 을 넘길 수 있는데, Swift 가 읽어 들인 선언은 `URL` 이라
/// 콜백에 들어오기도 전에 변환하다 앱이 죽는다. 콜백은 메인 밖의 큐에서 불린다.
@objc protocol FilePromiseNilTolerant {
    @objc(receivePromisedFilesAtDestination:options:operationQueue:reader:)
    func receive(atDestination destinationDir: URL, options: [AnyHashable: Any], operationQueue: OperationQueue,
                 reader: @escaping @Sendable (URL?, (any Error)?) -> Void)
}

/// 드롭으로 들어온 파일 약속(NSFilePromiseReceiver) 판정과 백그라운드 수신.
public enum ShelfDrop {
    /// 파일 URL이 없고, 웹 링크 전용 약속(.webloc 등)이 아닌 파일 약속이 있으면 약속 경로를 우선한다.
    public static func prefersFilePromises(urls: [URL], promiseFileTypes: [[String]]) -> Bool {
        guard !promiseFileTypes.isEmpty else { return false }
        if urls.contains(where: \.isFileURL) { return false }
        if !urls.isEmpty && promiseFileTypes.allSatisfy(isLinkOnlyPromise) { return false }
        return true
    }

    private static func isLinkOnlyPromise(_ types: [String]) -> Bool {
        guard !types.isEmpty else { return false }
        return types.allSatisfy { raw in
            guard let utType = UTType(raw) else { return false }
            return utType.conforms(to: .internetLocation) || utType.conforms(to: .url)
        }
    }

    /// 제공자나 사용자가 파일 약속 전송을 취소한 오류인지 판정한다.
    public static func isCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError
    }

    public struct PromiseOutcome: Equatable, Sendable {
        public let added: Int
        public let failed: Int
        public let cancelled: Int
    }

    /// performDragOperation 안에서 동기 호출해 각 약속 수신을 백그라운드 직렬 큐에서 시작한다.
    @MainActor
    public static func receivePromises(
        _ receivers: [any FilePromiseReceiving],
        into store: ShelfStore,
        completion: @escaping @MainActor (PromiseOutcome) -> Void
    ) {
        guard !receivers.isEmpty else {
            completion(PromiseOutcome(added: 0, failed: 0, cancelled: 0))
            return
        }
        let queue = OperationQueue()
        queue.name = "achird.shelf.file-promise"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        queue.isSuspended = true // 받을 파일 수를 세기 전에 콜백이 먼저 끝나지 않게 한다.

        // 한 드래그의 약속은 모두 같은 폴더로 받아야 한다(NSFilePromiseReceiver.h).
        guard let staging = try? store.makePromiseStagingDirectory() else {
            completion(PromiseOutcome(added: 0, failed: receivers.count, cancelled: 0))
            return
        }
        let session = PromiseSession(store: store, staging: staging, completion: completion)
        for receiver in receivers {
            let reader: @Sendable (URL?, (any Error)?) -> Void = { fileURL, error in
                session.handleCallback(fileURL: fileURL, error: error)
            }
            if let receiver = receiver as? NSFilePromiseReceiver {
                unsafeBitCast(receiver, to: (any FilePromiseNilTolerant).self)
                    .receive(atDestination: staging, options: [:], operationQueue: queue, reader: reader)
            } else {
                receiver.receivePromisedFiles(atDestination: staging, options: [:], operationQueue: queue, reader: reader)
            }
        }
        // 이름은 수신을 시작한 뒤에야 채워진다. 옛 방식 약속은 수신기 하나가 파일 여러 개를 준다.
        session.remaining = receivers.reduce(0) { $0 + max(1, $1.fileNames.count) }
        queue.isSuspended = false
    }
}

/// 직렬 OperationQueue 위에서만 상태를 갱신하는 파일 약속 수신 세션.
private final class PromiseSession: @unchecked Sendable {
    private let store: ShelfStore
    private let completion: @MainActor (ShelfDrop.PromiseOutcome) -> Void
    private let staging: URL
    /// 큐를 풀기 전에 한 번 정한다.
    var remaining = 0
    private var adopted: [URL] = []
    private var failed = 0
    private var cancelled = 0
    private var completed = false

    init(store: ShelfStore, staging: URL, completion: @escaping @MainActor (ShelfDrop.PromiseOutcome) -> Void) {
        self.store = store
        self.staging = staging
        self.completion = completion
    }

    func handleCallback(fileURL: URL?, error: Error?) {
        let fm = FileManager.default
        if let error {
            if ShelfDrop.isCancelled(error) {
                cancelled += 1
            } else {
                failed += 1
            }
            // 오류일 때 fileURL 은 뜻이 없다. 쓰다 만 파일은 staging 폴더 정리로 회수한다.
        } else if let fileURL {
            do {
                let dest = try store.adoptPromisedFile(at: fileURL)
                if completed {
                    // 예상 수보다 뒤늦게 도착한 파일도 버리지 않고 선반에 넣는다.
                    Task { @MainActor [store] in try? store.add(urls: [dest]) }
                } else {
                    adopted.append(dest)
                }
            } catch {
                failed += 1
                try? fm.removeItem(at: fileURL)
            }
        } else {
            failed += 1
        }

        if remaining > 0 { remaining -= 1 }
        guard !completed, remaining == 0 else { return }
        completed = true
        try? fm.removeItem(at: staging)
        let files = adopted
        let failedCount = failed
        let cancelledCount = cancelled
        Task { @MainActor [store, completion] in
            var added = 0
            var totalFailed = failedCount
            if !files.isEmpty {
                do {
                    try store.add(urls: files)
                    added = files.count
                } catch {
                    totalFailed += files.count
                    // 읽기 오류로 선반 목록에 넣지 못한 파일만 정리한다.
                    if store.indexError == .read {
                        for url in files { try? FileManager.default.removeItem(at: url) }
                    }
                }
            }
            completion(ShelfDrop.PromiseOutcome(added: added, failed: totalFailed, cancelled: cancelledCount))
        }
    }
}
