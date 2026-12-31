import XCTest
@testable import AchirdCore

final class SnippetTests: XCTestCase {
    private let sig = Snippet(trigger: ";sig", text: "Kind regards")

    func testExactSuffixMatch() {
        let hit = snippetExpansion(typed: "hello ;sig", snippets: [sig])
        XCTAssertEqual(hit?.deleteCount, 4)
        XCTAssertEqual(hit?.text, "Kind regards")
    }

    func testLongestTriggerWins() {
        let short = Snippet(trigger: ";s", text: "short")
        let hit = snippetExpansion(typed: "x;sig", snippets: [short, sig])
        XCTAssertEqual(hit?.deleteCount, 4)
        XCTAssertEqual(hit?.text, "Kind regards")
        let only = snippetExpansion(typed: "x;s", snippets: [short, sig])
        XCTAssertEqual(only?.text, "short")
    }

    func testNoMatch() {
        XCTAssertNil(snippetExpansion(typed: ";sig ", snippets: [sig]), "트리거 뒤에 글자가 더 있으면 일치하지 않는다")
        XCTAssertNil(snippetExpansion(typed: "sig", snippets: [sig]))
        XCTAssertNil(snippetExpansion(typed: "", snippets: [sig]))
        XCTAssertNil(snippetExpansion(typed: ";SIG", snippets: [sig]), "대소문자를 구분한다")
    }

    func testEmptySnippets() {
        XCTAssertNil(snippetExpansion(typed: ";sig", snippets: []))
        XCTAssertNil(snippetExpansion(typed: ";sig", snippets: [Snippet(trigger: "", text: "x")]), "빈 트리거는 무시한다")
    }

    func testKoreanTrigger() {
        let hi = Snippet(trigger: "ㅎㅇ", text: "안녕하세요")
        let hit = snippetExpansion(typed: "오늘 ㅎㅇ", snippets: [hi])
        XCTAssertEqual(hit?.deleteCount, 2)
        XCTAssertEqual(hit?.text, "안녕하세요")
    }

    func testDeleteCountIsCharacterCount() {
        let flag = Snippet(trigger: ";👍🏽", text: "ok")
        XCTAssertEqual(snippetExpansion(typed: ";👍🏽", snippets: [flag])?.deleteCount, 2)
    }

    // MARK: 입력 버퍼

    func testBufferExpandsAndClears() {
        var buffer = SnippetBuffer()
        let typed: [TypedKey] = [.text("h"), .text(";"), .text("s"), .text("i")]
        for key in typed { XCTAssertNil(buffer.handle(key, snippets: [sig])) }
        let hit = buffer.handle(.text("g"), snippets: [sig])
        XCTAssertEqual(hit?.deleteCount, 4)
        XCTAssertEqual(buffer.contents, "", "확장 뒤에는 버퍼를 비워 같은 입력으로 다시 확장하지 않는다")
        XCTAssertNil(buffer.handle(.text("g"), snippets: [sig]))
    }

    func testBackspaceRemovesLastCharacter() {
        var buffer = SnippetBuffer()
        for c in ";sXi" { _ = buffer.handle(.text(String(c)), snippets: [sig]) }
        _ = buffer.handle(.backspace, snippets: [sig])
        _ = buffer.handle(.backspace, snippets: [sig])
        XCTAssertEqual(buffer.contents, ";s")
        _ = buffer.handle(.text("i"), snippets: [sig])
        XCTAssertEqual(buffer.handle(.text("g"), snippets: [sig])?.text, "Kind regards")
        var empty = SnippetBuffer()
        XCTAssertNil(empty.handle(.backspace, snippets: [sig]), "빈 버퍼에서 지워도 문제없다")
    }

    func testResetKeyDropsBuffer() {
        var buffer = SnippetBuffer()
        for c in ";si" { _ = buffer.handle(.text(String(c)), snippets: [sig]) }
        _ = buffer.handle(.reset, snippets: [sig])
        XCTAssertNil(buffer.handle(.text("g"), snippets: [sig]), "커서 이동·단축키 뒤에는 이어 붙이지 않는다")
    }

    func testBufferKeepsOnlyLast32Characters() {
        var buffer = SnippetBuffer()
        _ = buffer.handle(.text(String(repeating: "a", count: 100)), snippets: [])
        XCTAssertEqual(buffer.contents.count, SnippetBuffer.capacity)
        XCTAssertEqual(SnippetBuffer.capacity, 32)
    }

    func testMultiCharacterTextEvent() {
        var buffer = SnippetBuffer()
        XCTAssertEqual(buffer.handle(.text("hi ;sig"), snippets: [sig])?.deleteCount, 4)
    }

    // MARK: 마지막 키를 삼키고 바꾸기 (빠른 입력 경쟁)

    func testSwallowedLastKeyNeedsOneFewerBackspace() {
        // ";atest" 의 마지막 "t" 는 앱에 닿지 않으므로 앱에 들어간 ";ates" 다섯 글자만 지운다.
        let r = snippetReplacement(deleteCount: 6, text: "achird 스니펫 OK", swallowing: "t")
        XCTAssertEqual(r.backspaces, 5)
        XCTAssertEqual(r.text, "achird 스니펫 OK")
    }

    func testSwallowedMultiCharacterKeyInsideTrigger() {
        let r = snippetReplacement(deleteCount: 4, text: "X", swallowing: "ig")
        XCTAssertEqual(r.backspaces, 2)
        XCTAssertEqual(r.text, "X")
    }

    func testSwallowedKeyLongerThanTriggerRetypesItsHead() {
        // 이벤트 하나가 "hi ;sig" 를 담았으면 앱에는 아무것도 안 들어갔다. 트리거 앞의 "hi " 는 다시 쳐 준다.
        let r = snippetReplacement(deleteCount: 4, text: "Kim", swallowing: "hi ;sig")
        XCTAssertEqual(r.backspaces, 0)
        XCTAssertEqual(r.text, "hi Kim")
    }

    // MARK: 키 분류·리셋 경로

    func testMouseOrAppSwitchResetPreventsStaleExpansion() {
        var buffer = SnippetBuffer()
        for c in ";si" { _ = buffer.handle(.text(String(c)), snippets: [sig]) }
        _ = buffer.handle(.reset, snippets: [sig]) // 마우스 클릭·앱 전환이 보내는 입력
        XCTAssertEqual(buffer.contents, "")
        XCTAssertNil(buffer.handle(.text("g"), snippets: [sig]), "클릭 전에 친 글자와 이어 붙여 확장하면 안 된다")
    }

    func testReplacementEndingWithOwnTriggerDoesNotReExpand() {
        let loop = Snippet(trigger: ";sig", text: "bye ;sig")
        var buffer = SnippetBuffer()
        for c in ";si" { _ = buffer.handle(.text(String(c)), snippets: [loop]) }
        XCTAssertEqual(buffer.handle(.text("g"), snippets: [loop])?.text, "bye ;sig")
        XCTAssertEqual(buffer.contents, "", "대체 문구는 버퍼에 들어가지 않는다")
        // 확장 중 도착하는 합성 키는 탭이 버퍼를 비우고 무시한다. 비운 버퍼에서는 마지막 글자 하나로 다시 일치하지 않는다.
        XCTAssertNil(buffer.handle(.text("g"), snippets: [loop]))
    }

    func testOptionDeleteAndCommandDeleteReset() {
        func key(_ code: Int64, command: Bool = false, option: Bool = false) -> TypedKey {
            TypedKey.from(keyCode: code, command: command, control: false, option: option, text: "\u{7f}")
        }
        XCTAssertEqual(key(51), .backspace)
        XCTAssertEqual(key(51, option: true), .reset, "⌥⌫ 는 낱말을 지우므로 한 글자만 빼면 안 된다")
        XCTAssertEqual(key(51, command: true), .reset)
        XCTAssertEqual(TypedKey.from(keyCode: 51, command: false, control: true, option: false, text: ""), .reset)
    }

    func testKeyClassification() {
        func k(_ code: Int64, _ text: String, command: Bool = false, control: Bool = false) -> TypedKey {
            TypedKey.from(keyCode: code, command: command, control: control, option: false, text: text)
        }
        XCTAssertEqual(k(1, "s"), .text("s"))
        XCTAssertEqual(k(1, "s", command: true), .reset)
        XCTAssertEqual(k(8, "c", control: true), .reset)
        for code: Int64 in [36, 76, 48, 53, 117, 123, 124, 125, 126, 115, 119, 116, 121] { XCTAssertEqual(k(code, ""), .reset, "\(code)") }
        XCTAssertEqual(k(122, "\u{F704}"), .reset, "F1 은 개인용 영역 문자를 준다")
        XCTAssertEqual(k(0, ""), .reset)
        XCTAssertEqual(k(0, "ㅎ"), .text("ㅎ"))
    }

    // MARK: 입력기에 따른 삽입 경로 (Task 23)

    func testInsertionPathFollowsInputSourceType() {
        XCTAssertEqual(snippetInsertion(inputSourceType: "TISTypeKeyboardLayout"), .typeUnicode, "ABC·U.S. 같은 자판")
        for type in ["TISTypeKeyboardInputMode", "TISTypeKeyboardInputMethodWithoutModes", "TISTypeKeyboardInputMethodModeEnabled"] {
            XCTAssertEqual(snippetInsertion(inputSourceType: type), .paste, "입력기(2벌식·한녕 등)는 키 코드로 다시 조합하므로 붙여넣는다: \(type)")
        }
        XCTAssertEqual(snippetInsertion(inputSourceType: nil), .paste, "모르면 어느 입력기에서도 맞는 쪽")
    }

    func testKoreanTriggerDeletesOnlyTheComposingJamo() {
        let hi = Snippet(trigger: "ㅎㅇ", text: "안녕하세요")
        var buffer = SnippetBuffer()
        XCTAssertNil(buffer.handle(.text("ㅎ"), snippets: [hi]))
        let hit = buffer.handle(.text("ㅇ"), snippets: [hi])
        XCTAssertEqual(hit?.deleteCount, 2)
        // ㅇ 은 삼켜 입력기에 가지 않았으므로 문서에는 조합 중인 ㅎ 하나만 있다. 입력기의 ⌫ 한 번이 그 자모를 지운다.
        let r = snippetReplacement(deleteCount: 2, text: "안녕하세요", swallowing: "ㅇ")
        XCTAssertEqual(r.backspaces, 1)
        XCTAssertEqual(r.text, "안녕하세요")
    }

    @MainActor func testPasteSwapRestoresEveryTypeOfTheOriginal() {
        let original: [[String: Data]] = [["public.utf8-plain-text": Data("원본".utf8), "public.rtf": Data([1, 2])],
                                          ["public.png": Data([9])]]
        let board = FakeSnippetPasteboard(items: original)
        let swap = SnippetPasteSwap(board: board)
        let generation = swap.put("안녕하세요")
        XCTAssertEqual(board.items().count, 1)
        XCTAssertEqual(board.items()[0]["public.utf8-plain-text"], Data("안녕하세요".utf8))
        XCTAssertNotNil(board.items()[0][ClipboardMonitor.selfMarker], "우리 클립보드 기록에 남지 않게")
        XCTAssertNotNil(board.items()[0]["org.nspasteboard.TransientType"], "다른 클립보드 앱도 건너뛰게")
        swap.restore(generation: generation)
        XCTAssertEqual(board.items(), original, "표식 없이 원래 그대로")
        swap.restore(generation: generation)
        XCTAssertEqual(board.writes, 2, "두 번 되돌리지 않는다")
    }

    @MainActor func testPasteSwapKeepsWhatTheUserCopiedMeanwhile() {
        let board = FakeSnippetPasteboard(items: [["public.utf8-plain-text": Data("원본".utf8)]])
        let swap = SnippetPasteSwap(board: board)
        let generation = swap.put("안녕하세요")
        board.userCopies([["public.utf8-plain-text": Data("새 복사".utf8)]])
        swap.restore(generation: generation)
        XCTAssertEqual(board.items(), [["public.utf8-plain-text": Data("새 복사".utf8)]])
    }

    @MainActor func testPasteSwapBackToBackKeepsFirstOriginal() {
        let original: [[String: Data]] = [["public.utf8-plain-text": Data("원본".utf8)]]
        let board = FakeSnippetPasteboard(items: original)
        let swap = SnippetPasteSwap(board: board)
        let first = swap.put("하나")
        let second = swap.put("둘")
        swap.restore(generation: first)
        XCTAssertEqual(board.items()[0]["public.utf8-plain-text"], Data("둘".utf8), "두 번째 붙여넣기가 읽기 전에 되돌리면 안 된다")
        swap.restore(generation: second)
        XCTAssertEqual(board.items(), original, "첫 확장의 대체 글이 아니라 처음 원본으로")
    }

    @MainActor func testPasteSwapSavesACopyMadeBetweenTwoExpansions() {
        let board = FakeSnippetPasteboard(items: [["public.utf8-plain-text": Data("원본".utf8)]])
        let swap = SnippetPasteSwap(board: board)
        _ = swap.put("하나")
        board.userCopies([["public.utf8-plain-text": Data("새 복사".utf8)]])
        let second = swap.put("둘")
        swap.restore(generation: second)
        XCTAssertEqual(board.items(), [["public.utf8-plain-text": Data("새 복사".utf8)]])
    }

    @MainActor func testPasteSwapRestoresAnEmptyClipboard() {
        let board = FakeSnippetPasteboard(items: [])
        let swap = SnippetPasteSwap(board: board)
        swap.restore(generation: swap.put("안녕하세요"))
        XCTAssertEqual(board.items(), [])
    }
}

@MainActor
private final class FakeSnippetPasteboard: SnippetPasteboard {
    private var stored: [[String: Data]]
    private(set) var changeCount = 0
    private(set) var writes = 0

    init(items: [[String: Data]]) { stored = items }

    func items() -> [[String: Data]] { stored }

    func replace(with items: [[String: Data]]) -> Int {
        stored = items
        writes += 1
        changeCount += 1
        return changeCount
    }

    func userCopies(_ items: [[String: Data]]) {
        stored = items
        changeCount += 1
    }
}
