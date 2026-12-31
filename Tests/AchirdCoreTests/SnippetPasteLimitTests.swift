import XCTest
@testable import AchirdCore

@MainActor
final class SnippetPasteLimitTests: XCTestCase {
    func testOversizedClipboardSkipsPasteAndPreservesOriginal() {
        let huge = Data(repeating: 7, count: 128)
        let board = CountingPasteboard(items: [["public.tiff": huge]])
        let swap = SnippetPasteSwap(board: board, maxSavedBytes: 64)

        let generation = swap.put("안녕하세요")
        XCTAssertNil(generation)
        XCTAssertEqual(board.writes, 0, "상한을 넘으면 클립보드를 덮어쓰지 않아야 한다")
        XCTAssertEqual(board.stored, [["public.tiff": huge]])

        swap.restore(generation: generation)
        XCTAssertEqual(board.writes, 0)
    }

    func testSkippedChangeCountIsNotReadAgainUntilClipboardChanges() {
        let huge = Data(repeating: 9, count: 128)
        let board = CountingPasteboard(items: [["public.tiff": huge]])
        let swap = SnippetPasteSwap(board: board, maxSavedBytes: 64)

        XCTAssertNil(swap.put("첫 번째"))
        XCTAssertEqual(board.limitedReads, 1)
        XCTAssertNil(swap.put("두 번째"))
        XCTAssertEqual(board.limitedReads, 1, "같은 클립보드 세대는 다시 읽지 않아야 한다")

        // 사용자가 작은 글을 복사하면 다시 붙여넣기 경로로 돌아온다.
        board.userCopies([["public.utf8-plain-text": Data("작은 글".utf8)]])
        let generation = swap.put("세 번째")
        XCTAssertNotNil(generation)
        XCTAssertEqual(board.limitedReads, 2)
        XCTAssertEqual(board.stored[0]["public.utf8-plain-text"], Data("세 번째".utf8))
        swap.restore(generation: generation)
        XCTAssertEqual(board.stored, [["public.utf8-plain-text": Data("작은 글".utf8)]])
    }

    func testStopsReadingRemainingTypesOnceLimitExceeded() {
        let board = CountingPasteboard(items: [
            ["public.tiff": Data(repeating: 1, count: 80), "public.png": Data(repeating: 2, count: 80)],
        ])
        let swap = SnippetPasteSwap(board: board, maxSavedBytes: 64)

        XCTAssertNil(swap.put("대체"))
        XCTAssertEqual(board.typesRead, 1, "첫 타입에서 상한을 넘으면 남은 타입은 읽지 않아야 한다")
    }

    func testNewOversizedCopyAfterPendingSwapDoesNotOverwriteWithOldSaved() {
        let board = CountingPasteboard(items: [["public.utf8-plain-text": Data("원본".utf8)]])
        let swap = SnippetPasteSwap(board: board, maxSavedBytes: 64)

        let first = swap.put("하나")
        XCTAssertNotNil(first)
        let huge = Data(repeating: 3, count: 128)
        board.userCopies([["public.png": huge]])
        let second = swap.put("둘")
        XCTAssertNil(second)
        XCTAssertEqual(board.stored, [["public.png": huge]])

        swap.restore(generation: first)
        XCTAssertEqual(board.stored, [["public.png": huge]], "이전 원본으로 새 대용량 복사를 덮으면 안 된다")
    }
}

@MainActor
private final class CountingPasteboard: SnippetPasteboard {
    private(set) var stored: [[String: Data]]
    private(set) var changeCount = 0
    private(set) var writes = 0
    private(set) var limitedReads = 0
    private(set) var typesRead = 0

    init(items: [[String: Data]]) { stored = items }

    func items() -> [[String: Data]] { stored }

    func items(maxBytes: Int) -> [[String: Data]]? {
        limitedReads += 1
        var result: [[String: Data]] = []
        var total = 0
        for item in stored {
            var map: [String: Data] = [:]
            for (type, data) in item.sorted(by: { $0.key < $1.key }) {
                typesRead += 1
                total += data.count
                if total > maxBytes { return nil }
                map[type] = data
            }
            result.append(map)
        }
        return result
    }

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
