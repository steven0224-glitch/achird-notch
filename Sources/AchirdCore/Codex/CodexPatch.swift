import Foundation

/// Codex `apply_patch` 본문을 승인 카드가 보일 모양으로 나눈다. 모르는 줄이 하나라도 있으면 원문 그대로 보인다(보지 못한 변경을 승인하지 않게).
enum CodexPatch {
    private enum Kind {
        case update, add, delete

        func title(_ files: String) -> String {
            switch self {
            case .update: String(localized: "\(files) 수정")
            case .add: String(localized: "\(files) 쓰기")
            case .delete: String(localized: "\(files) 지우기")
            }
        }
    }
    private struct File { var kind: Kind; var path: String; var moveTo: String?; var hunks: [[Substring]] = [] }

    static func summary(_ patch: String, reason: String?) -> GeminiToolSummary {
        guard let files = parse(patch), let first = files.first else {
            return GeminiToolSummary(title: String(localized: "파일 수정"), detail: reason, body: patch, editComparison: nil, isDiff: true)
        }
        func name(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }
        let kinds = Set(files.map(\.kind))
        let title = (kinds.count == 1 ? first.kind : .update)
            .title(files.count > 1 ? String(localized: "\(name(first.path)) 외 \(files.count - 1)개") : name(first.path))
        let folder = (first.path as NSString).deletingLastPathComponent

        func result(_ body: String, _ comparison: GeminiToolSummary.EditComparison? = nil) -> GeminiToolSummary {
            GeminiToolSummary(title: title, detail: reason, body: body, editComparison: comparison, place: files.count == 1 && !folder.isEmpty ? folder : nil)
        }
        if files.count == 1, first.moveTo == nil {
            switch first.kind {
            case .add: return result(first.hunks.joined().map { $0.dropFirst() }.joined(separator: "\n"))
            case .delete: return result(first.path)
            case .update:
                func side(_ drop: Character) -> String {
                    let parts = first.hunks.map { $0.filter { $0.first != drop }.map { $0.dropFirst() }.joined(separator: "\n") }
                    return parts.count == 1 ? parts[0] : parts.enumerated().map { "[\($0.offset + 1)/\(parts.count)]\n\($0.element)" }.joined(separator: "\n")
                }
                return result(patch, .init(before: side("+"), after: side("-")))
            }
        }
        // 여러 파일이거나 이름이 바뀌면 파일마다 하는 일을 적고 바뀐 줄을 그대로 잇는다.
        var all = result(files.map { file in
            ([file.kind.title(file.path) + (file.moveTo.map { " → \($0)" } ?? "")] + file.hunks.joined(separator: ["⋯"]).map(String.init)).joined(separator: "\n")
        }.joined(separator: "\n\n"))
        all.isDiff = true
        return all
    }

    private static func parse(_ patch: String) -> [File]? {
        var files: [File] = [], ended = false
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            func value(_ mark: String) -> String? { line.hasPrefix(mark) ? line.dropFirst(mark.count).trimmingCharacters(in: .whitespaces) : nil }
            if ended {
                if line.allSatisfy(\.isWhitespace) { continue }
                return nil
            }
            if line == "*** End Patch" { ended = true; continue }
            if line == "*** Begin Patch" || line == "*** End of File" { continue }
            if let path = value("*** Update File: ") { files.append(File(kind: .update, path: path)); continue }
            if let path = value("*** Add File: ") { files.append(File(kind: .add, path: path, hunks: [[]])); continue }
            if let path = value("*** Delete File: ") { files.append(File(kind: .delete, path: path)); continue }
            guard let last = files.indices.last else {
                if line.isEmpty { continue }
                return nil
            }
            if let to = value("*** Move to: ") { files[last].moveTo = to; continue }
            if line.hasPrefix("@@"), files[last].kind == .update { files[last].hunks.append([]); continue }
            switch line.first {
            case "+" where files[last].kind != .delete, "-" where files[last].kind == .update, " " where files[last].kind == .update:
                if files[last].hunks.isEmpty { files[last].hunks.append([]) }
                files[last].hunks[files[last].hunks.count - 1].append(line)
            case nil:
                // 빈 줄은 바뀌지 않은 빈 줄이거나 끝의 줄바꿈이다.
                if files[last].kind == .update, !files[last].hunks.isEmpty { files[last].hunks[files[last].hunks.count - 1].append(" ") }
            default: return nil
            }
        }
        // 할 일이 비어 있는 수정은 원문을 보인다.
        return files.contains { $0.kind == .update && $0.moveTo == nil && $0.hunks.allSatisfy(\.isEmpty) } ? nil : files
    }
}
