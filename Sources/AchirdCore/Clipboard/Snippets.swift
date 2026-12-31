import Foundation

/// `typed` 의 끝이 어떤 스니펫 트리거와 정확히 같으면, 지워야 할 글자 수와 대신 넣을 문자열을 돌려준다.
/// 트리거가 여럿 맞으면 가장 긴 것이 이긴다. 빈 트리거는 무시한다. 글자 수는 사용자가 보는 글자(Character) 기준이다.
public func snippetExpansion(typed buffer: String, snippets: [Snippet]) -> (deleteCount: Int, text: String)? {
    var best: (deleteCount: Int, text: String)?
    for snippet in snippets where !snippet.trigger.isEmpty && buffer.hasSuffix(snippet.trigger) {
        let count = snippet.trigger.count
        if count > (best?.deleteCount ?? 0) { best = (count, snippet.text) }
    }
    return best
}

/// 트리거를 끝낸 키 이벤트(`key`)를 앱에 보내지 않고 삼킨 뒤 바꿀 때 보낼 지우기 수와 입력할 문자열.
/// 삼킨 글자는 앱에 없으니 지우지 않는다. 그 이벤트가 트리거 앞 글자까지 담았으면(한 이벤트에 여러 글자) 그 앞부분은 다시 쳐 준다.
public func snippetReplacement(deleteCount: Int, text: String, swallowing key: String) -> (backspaces: Int, text: String) {
    (max(0, deleteCount - key.count), String(key.dropLast(deleteCount)) + text)
}

/// 대체 글을 앱에 넣는 방법.
public enum SnippetInsertion: Equatable, Sendable {
    /// 글자 키 없이 유니코드 문자열을 담은 키 이벤트. 자판(ABC·U.S. 등)에서만 그대로 들어간다.
    case typeUnicode
    /// 클립보드에 잠깐 넣고 ⌘V. 입력기는 키 이벤트의 유니코드 문자열 대신 키 코드로 다시 조합하므로(한글 2벌식: 키 코드 0 → ㅁ) 이쪽으로 간다.
    case paste
}

/// 활성 입력 소스의 `kTISPropertyInputSourceType` 값으로 삽입 방법을 고른다. 자판(`kTISTypeKeyboardLayout`)만 키 이벤트로, 입력기·모르는 값은 붙여넣기.
public func snippetInsertion(inputSourceType: String?) -> SnippetInsertion {
    inputSourceType == "TISTypeKeyboardLayout" ? .typeUnicode : .paste
}

/// 스니펫 붙여넣기가 빌려 쓰는 클립보드. 항목마다 타입 → 데이터. 시험에서는 가짜로 바꾼다.
@MainActor
public protocol SnippetPasteboard: AnyObject {
    var changeCount: Int { get }
    func items() -> [[String: Data]]
    /// `maxBytes` 를 넘으면 읽기를 멈추고 nil 을 돌려준다.
    func items(maxBytes: Int) -> [[String: Data]]?
    /// 비우고 `items` 를 쓴다. 쓴 뒤의 `changeCount` 를 돌려준다.
    func replace(with items: [[String: Data]]) -> Int
}

public extension SnippetPasteboard {
    func items(maxBytes: Int) -> [[String: Data]]? {
        let all = items()
        var total = 0
        for item in all {
            for data in item.values {
                total += data.count
                if total > maxBytes { return nil }
            }
        }
        return all
    }
}

/// 붙여넣기 동안만 클립보드를 빌리고 원래 내용(모든 항목·타입)을 되돌린다.
/// 대체 글에는 자기 표식과 nspasteboard.org Transient 표식을 달아 우리 기록·다른 클립보드 앱에 남지 않게 한다. 되돌린 원본에는 아무 것도 더하지 않는다.
@MainActor
public final class SnippetPasteSwap {
    /// 이벤트 탭 안에서 원본을 읽으므로 두는 상한. 화면 캡처(수십 MB 의 TIFF)는 들어오고 수백 MB 그림은 막는다.
    public static let defaultMaxSavedBytes = 64 * 1024 * 1024

    private let board: SnippetPasteboard
    private let maxSavedBytes: Int
    /// 아직 되돌리지 않은 원본.
    private var saved: [[String: Data]]?
    private var written = 0
    private var generation = 0
    /// 이미 상한을 넘겨 건너뛴 클립보드 세대. 같은 내용이면 다시 읽지 않는다.
    private var skippedChangeCount: Int?

    public init(board: SnippetPasteboard, maxSavedBytes: Int = SnippetPasteSwap.defaultMaxSavedBytes) {
        self.board = board
        self.maxSavedBytes = maxSavedBytes
    }

    /// 대체 글을 클립보드에 쓰고, 되돌릴 때 넘길 번호를 돌려준다. 원본이 상한을 넘으면 클립보드를 건드리지 않고 nil 을 돌려준다.
    public func put(_ text: String) -> Int? {
        // 되돌리기 전에 사용자가 새로 복사했으면 그것이 되돌릴 원본이다.
        let current = board.changeCount
        if saved == nil || current != written {
            if saved == nil, skippedChangeCount == current { return nil }
            guard let snapshot = board.items(maxBytes: maxSavedBytes) else {
                saved = nil
                skippedChangeCount = current
                return nil
            }
            saved = snapshot
            skippedChangeCount = nil
        }
        written = board.replace(with: [["public.utf8-plain-text": Data(text.utf8),
                                        ClipboardMonitor.selfMarker: Data([1]), ClipboardPolicy.transientType: Data([1])]])
        generation += 1
        return generation
    }

    /// 마지막 `put` 의 번호일 때만 되돌린다. 그 사이 사용자가 복사했으면 새 복사를 덮지 않고 원본을 버린다.
    public func restore(generation: Int?) {
        guard let generation, generation == self.generation, let saved else { return }
        self.saved = nil
        if board.changeCount == written { _ = board.replace(with: saved) }
    }
}

public enum TypedKey: Equatable, Sendable {
    /// 글자 키가 만든 문자열(보통 한 글자).
    case text(String)
    case backspace
    /// 커서 이동·Return·Esc·⌘/⌃ 단축키처럼 지금까지 친 글자와의 연결이 끊기는 입력.
    case reset
}

extension TypedKey {
    private static let deleteKeyCode: Int64 = 51
    /// Return·Enter·Tab·Esc·앞으로 지우기·Home·End·PageUp/Down·방향키.
    private static let resetKeyCodes: Set<Int64> = [36, 76, 48, 53, 117, 115, 119, 116, 121, 123, 124, 125, 126]

    /// 키 이벤트 하나를 버퍼 입력으로 바꾼다. ⌘/⌃ 단축키, ⌥⌫(낱말 지우기), 이동·편집 키, 글자가 아닌 입력(기능 키 등)은 `.reset`.
    public static func from(keyCode: Int64, command: Bool, control: Bool, option: Bool, text: String) -> TypedKey {
        if command || control { return .reset }
        if keyCode == deleteKeyCode { return option ? .reset : .backspace }
        if resetKeyCodes.contains(keyCode) { return .reset }
        // 기능 키(F1 등)는 개인용 영역 문자를, 제어 키는 제어 문자를 준다.
        let printable = !text.isEmpty && text.unicodeScalars.allSatisfy {
            switch $0.properties.generalCategory {
            case .control, .privateUse, .format, .unassigned: false
            default: true
            }
        }
        return printable ? .text(text) : .reset
    }
}

/// 최근 32자만 기억하는 입력 버퍼. 이벤트 탭이 키를 넘기면 일치 여부를 바로 돌려준다.
public struct SnippetBuffer: Sendable {
    public static let capacity = 32
    public private(set) var contents = ""

    public init() {}

    /// 일치하면 버퍼를 비우고 `snippetExpansion` 결과를 돌려준다(확장으로 넣은 글자는 버퍼에 들어오지 않는다).
    public mutating func handle(_ key: TypedKey, snippets: [Snippet]) -> (deleteCount: Int, text: String)? {
        switch key {
        case .reset:
            contents = ""
        case .backspace:
            if !contents.isEmpty { contents.removeLast() }
        case .text(let s):
            contents += s
            if contents.count > Self.capacity { contents = String(contents.suffix(Self.capacity)) }
            if let hit = snippetExpansion(typed: contents, snippets: snippets) {
                contents = ""
                return hit
            }
        }
        return nil
    }
}
