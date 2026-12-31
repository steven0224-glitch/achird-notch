import AchirdCore
import Foundation

/// 승인 카드가 떠 있는 동안 데스크탑 앱 로그에 덧붙는 줄을 읽어, 사용자가 데스크탑이나 다른 기기에서 답한 순간을 알린다(`DesktopPermissionLog`).
/// 로그가 없거나 못 읽으면 아무 일도 하지 않는다(훅 이벤트 판정이 남는다).
@MainActor
final class DesktopPermissionWatcher {
    private let url = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/Claude/main.log", directoryHint: .notDirectory)
    private let onAnswer: @MainActor (DesktopPermissionLog.Answer) -> Void
    private var log = DesktopPermissionLog()
    private var file: FileHandle?
    private var source: DispatchSourceFileSystemObject?
    /// 멈출 때까지 읽은 자리. 다시 시작할 때 이미 처리한 줄을 또 읽으면 새 요청을 옛 답으로 닫을 수 있다.
    private var readTo: UInt64?

    init(onAnswer: @escaping @MainActor (DesktopPermissionLog.Answer) -> Void) { self.onAnswer = onAnswer }

    /// 승인 창 줄이 훅보다 먼저 적혔을 수 있어 멈춘 자리부터, 멀면 끝의 64 KB 부터 읽는다.
    func start() {
        guard source == nil else { return }
        open(tail: 64 * 1024)
    }

    func stop() {
        if let file { readTo = try? file.offset() }
        source?.cancel() // 취소 처리기가 파일을 닫는다.
        source = nil
        file = nil
    }

    private func open(tail: UInt64) {
        guard let handle = try? FileHandle(forReadingFrom: url), let size = try? handle.seekToEnd() else { return }
        let start = size > tail ? size - tail : 0
        if let readTo, readTo >= start, readTo <= size {
            try? handle.seek(toOffset: readTo)
        } else {
            log = DesktopPermissionLog()
            try? handle.seek(toOffset: start)
        }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: handle.fileDescriptor,
                                                          eventMask: [.extend, .write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.source else { return }
                self.read()
                // 로그가 새 파일로 갈렸다. 읽는 사이 카드가 닫혀 멈췄으면(source 없음) 다시 열지 않는다.
                if !source.data.isDisjoint(with: [.rename, .delete]), self.source != nil {
                    self.stop()
                    self.readTo = 0 // 새 파일은 처음부터. 옛 파일에서 본 승인 창은 기억해 둔다.
                    self.open(tail: .max)
                }
            }
        }
        s.setCancelHandler { try? handle.close() }
        file = handle
        source = s
        s.resume()
        // 훅 처리 한가운데서 불리므로(카드가 막 대기열에 든 순간) 첫 읽기는 그 뒤로 미룬다.
        DispatchQueue.main.async { [weak self] in self?.read() }
    }

    private func read() {
        guard let data = try? file?.readToEnd() else { return }
        for answer in log.feed(data) + log.takeAborted() { onAnswer(answer) }
    }
}
