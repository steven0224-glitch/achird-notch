import AchirdCore
import CoreGraphics
import Foundation

/// 글자 추출 한 건의 흐름: 진행 라이브 액티비티 → 인식(백그라운드) → 클립보드 → 결과 라이브 액티비티.
/// 인식 결과·파일 이름·경로는 로그에 남기지 않는다(원천 종류와 글자 수만).
@MainActor
final class OCRRunner {
    private let settings: SettingsStore
    private let progress: TaskProgressCenter
    private let clipboard: ClipboardMonitor
    private let shelf: ShelfStore
    private let eventLog: EventLog

    init(services: Services) {
        settings = services.settings
        progress = services.taskProgress
        clipboard = services.clipboardMonitor
        shelf = services.shelfStore
        eventLog = services.eventLog
    }

    /// 선반의 이미지·PDF. 결과는 클립보드와 선반(텍스트 항목)에 넣는다.
    func extract(fromFile url: URL) {
        let id = "ocr-\(UUID().uuidString)"
        let languages = settings.settings.ocrLanguages
        let started = Date()
        progress.begin(id, title: String(localized: "글자 추출 중"))
        Task { [progress] in
            do {
                let text = try await TextRecognizer.recognize(fileURL: url, languages: languages) { fraction in
                    Task { @MainActor in progress.update(id, fraction: fraction) }
                }
                let cut = await TextRecognizer.exceedsPageLimit(url)
                finish(id, text: text, source: "shelf", addToShelf: true, onlyFirstPages: cut, started: started)
            } catch {
                fail(id, error: error, source: "shelf")
            }
        }
    }

    /// 화면 영역 캡처 이미지. 결과는 클립보드에만 넣는다. 이미지는 메모리에서만 다룬다.
    func extract(fromImage image: CGImage) {
        let id = "ocr-\(UUID().uuidString)"
        let languages = settings.settings.ocrLanguages
        let started = Date()
        progress.begin(id, title: String(localized: "글자 추출 중"))
        Task {
            do {
                let text = try await TextRecognizer.recognize(image, languages: languages)
                finish(id, text: text, source: "region", addToShelf: false, started: started)
            } catch {
                fail(id, error: error, source: "region")
            }
        }
    }

    /// 캡처 단계에서 실패했을 때(권한 거절 제외) 결과 표시만 띄운다.
    func reportFailure(_ error: Error, source: String) {
        fail(nil, error: error, source: source)
    }

    private func finish(_ id: String, text: String, source: String, addToShelf: Bool, onlyFirstPages: Bool = false, started: Date) {
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            progress.finish(id, title: String(localized: "글자를 못 찾음"), outcome: .failure)
            eventLog.log("ocr", "empty", ["src": source, "ms": String(ms)])
            return
        }
        clipboard.recordAndCopy(.text(trimmed))
        if addToShelf { shelf.add(text: trimmed) }
        progress.finish(id, title: (onlyFirstPages ? String(localized: "앞 \(TextRecognizer.maxPDFPages)쪽만 ") : "") + String(localized: "글자 \(trimmed.count)자 복사됨"))
        eventLog.log("ocr", "done", ["src": source, "len": String(trimmed.count), "ms": String(ms)])
    }

    private func fail(_ id: String?, error: Error, source: String) {
        let id = id ?? "ocr-\(UUID().uuidString)"
        let reason: String
        if let error = error as? TextRecognizerError {
            reason = "\(error)"
        } else {
            reason = "\((error as NSError).domain)#\((error as NSError).code)"
        }
        progress.finish(id, title: String(localized: "글자 추출 실패"), outcome: .failure)
        eventLog.log("ocr", "failed", ["src": source, "error": reason])
    }
}
