import XCTest
@testable import AchirdCore

final class SnippetConflictTests: XCTestCase {
    private func s(_ trigger: String) -> Snippet { Snippet(trigger: trigger, text: "x") }

    func testNoConflictForUnrelatedTriggers() {
        XCTAssertTrue(snippetConflicts([s(";sig"), s(";addr"), s(";tel")]).isEmpty)
    }

    func testShorterPrefixIsReportedWithBothSnippets() {
        let short = s(";sig"), long = s(";sign")
        let conflicts = snippetConflicts([long, short])
        XCTAssertEqual(conflicts, [SnippetConflict(shorter: short, longer: long)])
        XCTAssertFalse(conflicts[0].isDuplicate)
    }

    func testEachPairReportedOnce() {
        let a = s(";a"), b = s(";ab"), c = s(";abc")
        let conflicts = snippetConflicts([a, b, c])
        XCTAssertEqual(conflicts.count, 3)
        XCTAssertEqual(Set(conflicts.map { "\($0.shorter.trigger)<\($0.longer.trigger)" }), [";a<;ab", ";a<;abc", ";ab<;abc"])
    }

    func testIdenticalTriggersAreDuplicates() {
        let first = s(";sig"), second = s(";sig")
        let conflicts = snippetConflicts([first, second])
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertTrue(conflicts[0].isDuplicate)
        XCTAssertEqual(conflicts[0].shorter, first)
    }

    func testEmptyTriggersAreIgnored() {
        XCTAssertTrue(snippetConflicts([s(""), s(";sig"), s("")]).isEmpty)
    }

    func testSuffixRelationIsNotAConflict() {
        // 한쪽이 다른 쪽의 끝부분이면 ";sig" 를 다 쳤을 때 둘 다 맞고 긴 쪽이 이긴다(snippetExpansion). 먼저 터지는 쪽이 없다.
        XCTAssertTrue(snippetConflicts([s(";sig"), s("sig")]).isEmpty)
    }

    func testShortTriggerInsideLongerOneIsAConflict() {
        // "sig" 는 ";sign" 의 가운데에 있다: ";sig" 까지 치면 "sig" 가 먼저 바뀐다.
        let short = Snippet(trigger: "sig", text: "SHORT"), long = Snippet(trigger: ";sign", text: "LONG")
        XCTAssertEqual(snippetConflicts([long, short]), [SnippetConflict(shorter: short, longer: long)])
        var buffer = SnippetBuffer()
        var fired: String?
        for ch in ";sign" { fired = buffer.handle(.text(String(ch)), snippets: [short, long])?.text ?? fired }
        XCTAssertEqual(fired, "SHORT", "보고한 짧은 쪽이 실제로 먼저 터진다")
    }

    func testMatchesWhatTheExpanderDoes() {
        // 충돌로 보고한 짧은 쪽이 실제로 먼저 터진다.
        let short = Snippet(trigger: ";sig", text: "SHORT"), long = Snippet(trigger: ";sign", text: "LONG")
        var buffer = SnippetBuffer()
        var fired: String?
        for ch in ";sign" { fired = buffer.handle(.text(String(ch)), snippets: [short, long])?.text ?? fired }
        XCTAssertEqual(fired, "SHORT")
        XCTAssertEqual(snippetConflicts([short, long]).count, 1)
    }
}
