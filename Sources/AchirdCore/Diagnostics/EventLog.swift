import Foundation
import os

// os.Logger(subsystem:category:) 사용 방식은 Sapphire·Atoll 의 서비스별 Logger 패턴을 참고했다(코드 복사 없음).

/// 이벤트 한 줄씩 JSONL 로 남기는 로컬 로그. 어느 스레드에서 불러도 안전하다(내부 직렬 큐).
///
/// 필드 값에는 클립보드·파일 내용, 비밀번호, 토큰을 넣지 않는다. 종류와 길이만 남기려면 `Redact` 를 쓴다.
public final class EventLog: @unchecked Sendable {
    /// `~/Library/Logs/achird notch`
    public static let defaultDirectory: URL = URL.libraryDirectory
        .appending(path: "Logs/achird notch", directoryHint: .isDirectory)

    static let recentLimit = 500
    private static let reservedKeys: Set<String> = ["ts", "cat", "ev"]

    private let directory: URL
    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "\(AchirdCore.bundleID).eventlog")

    // 아래 프로퍼티는 모두 `queue` 안에서만 만진다.
    private var lines: [String] = []
    private var loggers: [String: Logger] = [:]
    /// 마지막으로 쓴 파일 이름. 날짜가 바뀌어 다른 파일에 쓰게 되면 오래된 파일을 지운다(오래 켜 두는 앱이라 시작 때만으로는 부족하다).
    private var lastFileName: String?
    private let encoder: JSONEncoder
    private let timestampFormatter: ISO8601DateFormatter
    private let dayFormatter: DateFormatter
    private let calendar: Calendar

    public init(directory: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.now = now

        encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]

        timestampFormatter = ISO8601DateFormatter()
        timestampFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        timestampFormatter.timeZone = .autoupdatingCurrent

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .autoupdatingCurrent
        calendar = cal

        dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.calendar = cal
        dayFormatter.dateFormat = "yyyyMMdd"
    }

    /// 한 줄을 남긴다. 시각은 부른 시점에 정하고, 쓰기는 내부 큐에서 비동기로 한다.
    public func log(_ category: String, _ event: String, _ fields: [String: String] = [:]) {
        let date = now()
        queue.async { self.write(date: date, category: category, event: event, fields: fields) }
    }

    /// 오늘로부터 `retainDays`일 넘게 지난 `events-YYYYMMDD.jsonl` 만 지운다(7일 전 파일은 남는다).
    /// 이름 형식이 다른 파일은 건드리지 않는다. 앱이 만든 로그만 지우므로 휴지통을 거치지 않는다.
    public func prune(retainDays: Int = 7) {
        let date = now()
        queue.sync { pruneOnQueue(today: date, retainDays: retainDays) }
    }

    /// 이 프로세스에서 남긴 최근 500줄. 앞선 `log` 호출이 모두 처리된 뒤의 값을 돌려준다.
    public var recentLines: [String] {
        queue.sync { lines }
    }

    // MARK: - queue 안

    private func write(date: Date, category: String, event: String, fields: [String: String]) {
        let line = makeLine(date: date, category: category, event: event, fields: fields)

        lines.append(line)
        if lines.count > Self.recentLimit { lines.removeFirst(lines.count - Self.recentLimit) }

        logger(for: category).info("\(line, privacy: .public)")
        let name = fileName(for: date)
        if name != lastFileName {
            lastFileName = name
            pruneOnQueue(today: date, retainDays: 7)
        }
        append(line, to: directory.appending(path: name))
    }

    private func pruneOnQueue(today date: Date, retainDays: Int) {
        let cutoffDay = calendar.date(byAdding: .day, value: -max(0, retainDays), to: date) ?? date
        let cutoffName = fileName(for: cutoffDay)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where Self.isLogFileName(name) && name < cutoffName {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    private func makeLine(date: Date, category: String, event: String, fields: [String: String]) -> String {
        var parts = [
            "\"ts\":\(quoted(timestampFormatter.string(from: date)))",
            "\"cat\":\(quoted(category))",
            "\"ev\":\(quoted(event))",
        ]
        for key in fields.keys.sorted() where !Self.reservedKeys.contains(key) {
            parts.append("\(quoted(key)):\(quoted(fields[key] ?? ""))")
        }
        return "{" + parts.joined(separator: ",") + "}"
    }

    private func quoted(_ s: String) -> String {
        guard let data = try? encoder.encode(s) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }

    private func append(_ line: String, to url: URL) {
        let data = Data((line + "\n").utf8)
        do {
            // 하루 2만 줄쯤 쓰므로 폴더와 파일이 있는지 매번 따로 묻지 않는다. 폴더가 지워졌으면 그때 다시 만든다.
            var fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
            if fd < 0 {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
            }
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            // 로그 실패가 앱을 멈추면 안 된다. 통합 로그에만 남긴다.
            logger(for: "eventlog").error("write failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func logger(for category: String) -> Logger {
        if let cached = loggers[category] { return cached }
        let created = Logger(subsystem: AchirdCore.bundleID, category: category)
        loggers[category] = created
        return created
    }

    private func fileName(for date: Date) -> String {
        "events-\(dayFormatter.string(from: date)).jsonl"
    }

    /// `events-YYYYMMDD.jsonl` (숫자 8자리) 만 true.
    private static func isLogFileName(_ name: String) -> Bool {
        name.hasPrefix("events-") && name.hasSuffix(".jsonl") && name.count == 21
            && name.dropFirst(7).prefix(8).allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// 로그에 넣어도 되는 형태로 값을 줄인다. 내용 대신 종류와 길이만 남긴다.
public enum Redact {
    public static func text(_ s: String) -> String { "text(len=\(s.count))" }
    public static func data(_ d: Data, kind: String) -> String { "\(kind)(bytes=\(d.count))" }
}
