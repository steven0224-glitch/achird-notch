import AchirdCore
import Foundation
import UniformTypeIdentifiers

/// 용량 줄이기 한 건의 흐름: 진행 라이브 액티비티 → 줄이기(백그라운드) → 결과 파일을 선반에 추가 → 결과 라이브 액티비티.
/// 로그에는 종류와 바이트 수, 걸린 시간만 남긴다(파일 이름·경로 없음).
@MainActor
final class MediaOptimizeRunner {
    private let settings: SettingsStore
    private let progress: TaskProgressCenter
    private let shelf: ShelfStore
    private let eventLog: EventLog

    init(services: Services) {
        settings = services.settings
        progress = services.taskProgress
        shelf = services.shelfStore
        eventLog = services.eventLog
    }

    func optimize(fileAt url: URL) {
        let id = "media-\(UUID().uuidString)"
        let isPDF = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .pdf)
            ?? (url.pathExtension.lowercased() == "pdf")
        let kind = isPDF ? "pdf" : "image"
        let maxPixel = settings.settings.mediaMaxPixel
        let quality = settings.settings.mediaJPEGQuality
        let before = Self.fileSize(url)
        let started = Date()
        progress.begin(id, title: String(localized: "용량 줄이는 중"))
        Task {
            let result = await Self.run(url, isPDF: isPDF, maxPixel: maxPixel, quality: quality)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            await finish(id, result: result, kind: kind, before: before, ms: ms)
        }
    }

    @concurrent
    private static func run(_ url: URL, isPDF: Bool, maxPixel: Int, quality: Double) async -> Result<URL, any Error> {
        Result {
            isPDF ? try MediaOptimizer.optimizePDF(at: url)
                  : try MediaOptimizer.optimizeImage(at: url, maxPixel: maxPixel, quality: quality)
        }
    }

    private func finish(_ id: String, result: Result<URL, any Error>, kind: String, before: Int, ms: Int) async {
        switch result {
        case .success(let output):
            let after = Self.fileSize(output)
            let saved = before > 0 ? max(0, min(100, (before - after) * 100 / before)) : 0
            await finishOnShelf(id, output, kind: kind, title: String(localized: "용량 \(saved)% 줄임"))
            eventLog.log("media", "done", ["kind": kind, "before": String(before), "after": String(after), "ms": String(ms)])
        case .failure(let error):
            if error as? MediaOptimizerError == .noGain {
                progress.finish(id, title: String(localized: "더 줄일 수 없음"), outcome: .failure)
                eventLog.log("media", "noGain", ["kind": kind, "before": String(before), "ms": String(ms)])
            } else {
                let reason = (error as? MediaOptimizerError).map { "\($0)" }
                    ?? "\((error as NSError).domain)#\((error as NSError).code)"
                progress.finish(id, title: String(localized: "용량 줄이기 실패"), outcome: .failure)
                eventLog.log("media", "failed", ["kind": kind, "before": String(before), "error": reason, "ms": String(ms)])
            }
        }
    }

    /// 결과를 선반에 넣고 알린다. 복사본 보관 모드에서도 메인 스레드를 막지 않게 비동기로 넣는다.
    private func finishOnShelf(_ id: String, _ output: URL, kind: String, title: String) async {
        do {
            try await shelf.addAsync(urls: [output])
            progress.finish(id, title: title)
        } catch {
            eventLog.log("media", "shelfAddFailed", ["kind": kind])
            progress.finish(id, title: String(localized: "원본 옆에 만듦 · 선반엔 못 넣음"), outcome: .failure)
        }
    }

    func convert(fileAt url: URL, to target: UTType) {
        let quality = settings.settings.mediaJPEGQuality
        let name = target.preferredFilenameExtension?.uppercased() ?? ""
        make(kind: "convert-\(name.lowercased())", title: String(localized: "\(name) 만드는 중"), done: String(localized: "\(name) 만듦"), failed: String(localized: "형식 바꾸기 실패")) {
            try MediaOptimizer.convertImage(at: url, to: target, quality: quality)
        }
    }

    func mergePDFs(_ urls: [URL]) {
        make(kind: "merge", title: String(localized: "PDF 합치는 중"), done: String(localized: "PDF \(urls.count)개 합침"), failed: String(localized: "PDF 합치기 실패")) {
            try MediaOptimizer.mergePDFs(urls)
        }
    }

    /// 새 파일 하나를 백그라운드에서 만들어 선반에 넣는다.
    private func make(kind: String, title: String, done: String, failed: String, _ work: @escaping @Sendable () throws -> URL) {
        let id = "media-\(UUID().uuidString)"
        progress.begin(id, title: title)
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try work() } }.value
            switch result {
            case .success(let output):
                await finishOnShelf(id, output, kind: kind, title: done)
                eventLog.log("media", "done", ["kind": kind])
            case .failure(let error):
                let reason = (error as? MediaOptimizerError).map { "\($0)" }
                    ?? "\((error as NSError).domain)#\((error as NSError).code)"
                progress.finish(id, title: failed, outcome: .failure)
                eventLog.log("media", "failed", ["kind": kind, "error": reason])
            }
        }
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}
