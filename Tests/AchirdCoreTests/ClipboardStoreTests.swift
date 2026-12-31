import CryptoKit
import XCTest
@testable import AchirdCore

/// 시험용 고정 키. 진짜 Keychain 은 건드리지 않는다.
struct FixedKeyProvider: SymmetricKeyProvider {
    let fixed: SymmetricKey
    init(byte: UInt8 = 7) { fixed = SymmetricKey(data: Data(repeating: byte, count: 32)) }
    func key() throws -> SymmetricKey { fixed }
}

func textItem(_ s: String, at t: TimeInterval = 0) -> ClipboardItem {
    ClipboardItem(id: UUID(), content: .text(s), date: Date(timeIntervalSince1970: t), sourceBundleID: nil)
}

final class ClipboardStoreTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ClipboardStoreTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func store(key: UInt8 = 7, maxItems: Int = 200, maxBytes: Int = 64 * 1024 * 1024) -> ClipboardStore {
        ClipboardStore(directory: dir, keys: FixedKeyProvider(byte: key), maxItems: maxItems, maxBytes: maxBytes)
    }

    private var sealedFile: URL { dir.appendingPathComponent("history.sealed") }

    func testRoundTrip() async throws {
        let s = store()
        let items = [
            textItem("안녕 hello", at: 3),
            ClipboardItem(id: UUID(), content: .image(png: Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])),
                          date: Date(timeIntervalSince1970: 2.5), sourceBundleID: "com.apple.Preview"),
            ClipboardItem(id: UUID(), content: .files([URL(fileURLWithPath: "/tmp/한글 파일.txt")]),
                          date: Date(timeIntervalSince1970: 1), sourceBundleID: nil),
        ]
        for item in items.reversed() { _ = try await s.append(item) }

        let reopened = store()
        let loaded = try await reopened.load()
        XCTAssertEqual(loaded, items, "최신이 앞")
    }

    func testLoadWithoutFileIsEmpty() async throws {
        let loaded = try await store().load()
        XCTAssertEqual(loaded, [])
    }

    func testLegacyEncryptedHistoryCanBePinnedAndUnpinned() async throws {
        let item = textItem("기존 문구")
        let legacy = [["id": item.id.uuidString, "content": ["text": ["_0": "기존 문구"]],
                       "date": item.date.timeIntervalSinceReferenceDate] as [String: Any]]
        let json = try JSONSerialization.data(withJSONObject: legacy)
        let sealed = try ChaChaPoly.seal(json, using: FixedKeyProvider().key()).combined
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try sealed.write(to: sealedFile)

        let initial = try await store().load()
        XCTAssertEqual(initial, [item])
        try await store().setPinned(true, for: item.id)
        let pinned = try await store().load()
        XCTAssertTrue(try XCTUnwrap(pinned.first).isPinned)
        XCTAssertNil(try Data(contentsOf: sealedFile).range(of: Data("기존 문구".utf8)))
        try await store().setPinned(false, for: item.id)
        let unpinned = try await store().load()
        XCTAssertEqual(unpinned, initial)
    }

    func testPinsKeepTheirSlotsAndBytesWithoutReorderingHistory() async throws {
        let s = store(maxItems: 3, maxBytes: 8)
        let first = textItem("one"), second = textItem("two")
        _ = try await s.append(first)
        _ = try await s.append(second)
        try await s.setPinned(true, for: first.id)
        let third = textItem("33")
        _ = try await s.append(third)
        let fourth = textItem("44")
        var items = try await s.append(fourth)
        XCTAssertEqual(items.map(\.id), [fourth.id, third.id, first.id])
        try await s.setPinned(true, for: third.id)
        items = try await s.append(textItem("longer"))
        XCTAssertEqual(items.map(\.id), [fourth.id, third.id, first.id], "보관 공간보다 큰 새 항목이 고정 항목을 밀어내지 않는다")
        try await s.setPinned(true, for: fourth.id)
        items = try await s.append(textItem("x"))
        XCTAssertEqual(items.map(\.id), [fourth.id, third.id, first.id], "전부 고정해도 개수 한도를 넘지 않는다")
        try await s.setPinned(false, for: third.id)
        let replacement = textItem("x")
        items = try await s.append(replacement)
        XCTAssertEqual(items.map(\.id), [replacement.id, fourth.id, first.id])
    }

    func testFileIsNotPlaintext() async throws {
        let s = store()
        _ = try await s.append(textItem("secret-phrase"))
        let bytes = try Data(contentsOf: sealedFile)
        XCTAssertFalse(bytes.isEmpty)
        XCTAssertNil(bytes.range(of: Data("secret-phrase".utf8)))
        XCTAssertNil(bytes.range(of: Data("c2VjcmV0".utf8)), "base64 도 없다")
    }

    func testTrimToMax() async throws {
        let s = store(maxItems: 200)
        var last: [ClipboardItem] = []
        for i in 0..<205 { last = try await s.append(textItem("item-\(i)", at: TimeInterval(i))) }
        XCTAssertEqual(last.count, 200)
        XCTAssertEqual(last.first?.content, .text("item-204"))
        XCTAssertEqual(last.last?.content, .text("item-5"), "가장 오래된 5개가 빠진다")
        let loaded = try await store(maxItems: 200).load()
        XCTAssertEqual(loaded, last)
    }

    func testTrimToMaxBytesKeepsNewest() async throws {
        let s = store(maxBytes: 100)
        _ = try await s.append(textItem(String(repeating: "a", count: 60), at: 1))
        let two = try await s.append(textItem(String(repeating: "b", count: 60), at: 2))
        XCTAssertEqual(two.count, 1, "바이트 한도를 넘는 오래된 항목은 빠진다")
        XCTAssertEqual(two.first?.content, .text(String(repeating: "b", count: 60)))
        let huge = try await s.append(textItem(String(repeating: "c", count: 500), at: 3))
        XCTAssertEqual(huge.count, 1, "한도보다 큰 새 항목 하나는 남긴다")
    }

    func testConsecutiveDuplicateMerged() async throws {
        let s = store()
        let first = textItem("same", at: 1)
        _ = try await s.append(textItem("other", at: 0))
        _ = try await s.append(first)
        let merged = try await s.append(textItem("same", at: 5))
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].id, first.id, "새 항목을 더하지 않고 기존 항목을 쓴다")
        XCTAssertEqual(merged[0].date, Date(timeIntervalSince1970: 5), "날짜만 갱신")

        // 연속이 아니면 따로 쌓인다.
        _ = try await s.append(textItem("other", at: 6))
        let again = try await s.append(textItem("same", at: 7))
        XCTAssertEqual(again.count, 4)
    }

    func testClear() async throws {
        let s = store()
        _ = try await s.append(textItem("a"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedFile.path))
        try await s.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedFile.path))
        let loaded = try await s.load()
        XCTAssertEqual(loaded, [])
        try await s.clear()   // 파일이 없어도 오류 없음
        let next = try await s.append(textItem("b"))
        XCTAssertEqual(next.count, 1, "비운 뒤에는 이전 항목이 되살아나지 않는다")
    }

    func testWrongKeyFailsCleanly() async throws {
        _ = try await store(key: 7).append(textItem("secret-phrase"))
        let before = try Data(contentsOf: sealedFile)

        let other = store(key: 9)
        do {
            _ = try await other.load()
            XCTFail("다른 키로 열리면 안 된다")
        } catch {}
        do {
            _ = try await other.append(textItem("overwrite?"))
            XCTFail("읽지 못한 기록 위에 쓰면 안 된다")
        } catch {}
        do {
            _ = try await other.clearRecent()
            XCTFail("고정 여부를 확인할 수 없는 파일은 비우지 않는다")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: sealedFile), before, "파일 보존")

        let ok = try await store(key: 7).load()
        XCTAssertEqual(ok.first?.content, .text("secret-phrase"))
    }

    func testClearRecentReadsExistingFileAndPreservesOnlyEncryptedPins() async throws {
        let s = store()
        var text = textItem("고정할 본문")
        text.isPinned = true
        let file = ClipboardItem(content: .files([URL(fileURLWithPath: "/tmp/pinned.pdf")]), date: Date(), isPinned: true)
        for entry in [text, file, textItem("일반 기록"), ClipboardItem(content: .image(png: Data([4])), date: Date())] {
            _ = try await s.append(entry)
        }
        let cleared = try await store().clearRecent()
        XCTAssertEqual(cleared.map(\.id), [file.id, text.id])
        XCTAssertTrue(cleared.allSatisfy(\.isPinned))
        let reopened = try await store().load()
        XCTAssertEqual(reopened, cleared)
        XCTAssertNil(try Data(contentsOf: sealedFile).range(of: Data("pinned.pdf".utf8)))
        try await store().setPinned(false, for: text.id)
        try await store().setPinned(false, for: file.id)
        let empty = try await store().clearRecent()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedFile.path))
    }

    func testColdRecopyMigratesUnrankedPinsBeforeChangingRecency() async throws {
        var first = textItem("기존 첫 핀"), last = textItem("기존 마지막 핀")
        first.isPinned = true
        last.isPinned = true
        let file = ClipboardItem(content: .files([URL(fileURLWithPath: "/tmp/legacy-order.pdf")]), date: Date(), isPinned: true)
        let recent = textItem("별도 기록")
        let json = try JSONEncoder().encode([first, recent, file, last])
        XCTAssertNil(json.range(of: Data("pinOrder".utf8)), "순번이 없었던 이전 파일")
        let sealed = try ChaChaPoly.seal(json, using: FixedKeyProvider().key()).combined
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try sealed.write(to: sealedFile)

        let cold = store()
        let recopied = try await cold.append(ClipboardItem(content: file.content, date: Date()))
        XCTAssertEqual(recopied.map(\.id), [file.id, first.id, recent.id, last.id])
        XCTAssertEqual(ClipboardItem.orderedPins(in: recopied).map(\.id), [first.id, file.id, last.id])
        try await cold.movePinned(last.id, before: first.id)
        let moved = try await store().load()
        XCTAssertEqual(moved.map(\.id), recopied.map(\.id))
        XCTAssertEqual(ClipboardItem.orderedPins(in: moved).map(\.id), [last.id, first.id, file.id])
        let reorderedBytes = try Data(contentsOf: sealedFile)
        XCTAssertNil(reorderedBytes.range(of: Data("pinOrder".utf8)))
        for (source, target) in [(last.id, last.id), (first.id, file.id), (first.id, recent.id), (UUID(), last.id), (file.id, nil)] {
            let changed = try await cold.movePinned(source, before: target)
            XCTAssertFalse(changed)
        }
        XCTAssertEqual(try Data(contentsOf: sealedFile), reorderedBytes)
    }

    func testRemoveSingleIDFromColdStoreIsIdempotentAndDeletesLastSealedFile() async throws {
        let s = store()
        let first = textItem("같은 문구"), other = textItem("가운데"), last = textItem("같은 문구")
        for item in [first, other, last] { _ = try await s.append(item) }
        try await store().removeItem(id: first.id)
        let remaining = try await store().load()
        XCTAssertEqual(remaining, [last, other])
        let before = try Data(contentsOf: sealedFile)
        try await store().removeItem(id: first.id)
        XCTAssertEqual(try Data(contentsOf: sealedFile), before)
        try await store().removeItem(id: other.id)
        try await store().removeItem(id: last.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedFile.path))
    }

    func testRestoreKeepsPinOrderWhenOldRankReusedAndRowsRecopied() async throws {
        let s = store()
        let old = textItem("새로 고정할 항목", at: 0), first = textItem("첫 핀", at: 1)
        let file = ClipboardItem(content: .files([URL(fileURLWithPath: "/tmp/A.pdf"), URL(fileURLWithPath: "/tmp/B.txt")]),
                                 date: Date(timeIntervalSince1970: 2), sourceBundleID: "test.finder")
        for item in [old, first, file] { _ = try await s.append(item) }
        try await s.setPinned(true, for: first.id)
        try await s.setPinned(true, for: file.id)
        let deletion = try await s.removeItem(id: file.id)
        let removal = try XCTUnwrap(deletion.removal)
        try await s.setPinned(true, for: old.id)
        _ = try await s.append(textItem("첫 핀", at: 3))
        let restored = try await s.restore(removal, maxItems: 200)
        XCTAssertEqual(restored.map(\.id), [first.id, file.id, old.id])
        let row = try XCTUnwrap(restored.first { $0.id == file.id })
        XCTAssertEqual(row.content, file.content)
        XCTAssertEqual(row.date, file.date)
        XCTAssertEqual(row.sourceBundleID, file.sourceBundleID)
        XCTAssertEqual(ClipboardItem.orderedPins(in: restored).map(\.id), [first.id, file.id, old.id])
        _ = try await s.append(textItem("새로 고정할 항목", at: 4))
        let reopened = try await store().load()
        XCTAssertEqual(ClipboardItem.orderedPins(in: reopened).map(\.id), [first.id, file.id, old.id])
    }

    func testUndoHandlesMissingNeighborsAndRefusesConflictingIDOrByteOverflow() async throws {
        let s = store(maxBytes: 12)
        let pins = ["A", "B", "CCC", "D", "E"].map { textItem($0) }
        for pin in pins {
            _ = try await s.append(pin)
            try await s.setPinned(true, for: pin.id)
        }
        let deletion = try await s.removeItem(id: pins[2].id)
        let removal = try XCTUnwrap(deletion.removal)
        try await s.removeItem(id: pins[1].id)
        try await s.removeItem(id: pins[3].id)
        let new = textItem("0123456789")
        _ = try await s.append(new)
        let fileBefore = try Data(contentsOf: sealedFile)
        do { _ = try await s.restore(removal, maxItems: 200); XCTFail("다른 항목을 밀어내면 안 된다") }
        catch ClipboardRemoval.Failure.noSpace {}
        XCTAssertEqual(try Data(contentsOf: sealedFile), fileBefore)
        try await s.removeItem(id: new.id)
        let restored = try await s.restore(removal, maxItems: 200)
        XCTAssertEqual(ClipboardItem.orderedPins(in: restored).map(\.id), [pins[0].id, pins[2].id, pins[4].id])
        try await s.removeItem(id: pins[2].id)
        let edited = ClipboardItem(id: pins[2].id, content: .text("다름"), date: Date())
        _ = try await s.append(edited)
        let beforeConflict = try Data(contentsOf: sealedFile)
        do { _ = try await s.restore(removal, maxItems: 200); XCTFail("같은 ID의 새 내용을 덮어쓰면 안 된다") }
        catch ClipboardRemoval.Failure.idInUse {}
        XCTAssertEqual(try Data(contentsOf: sealedFile), beforeConflict)
    }

    func testCorruptFileFailsCleanly() async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not sealed".utf8).write(to: sealedFile)
        do {
            _ = try await store().load()
            XCTFail("깨진 파일은 오류")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: sealedFile), Data("not sealed".utf8))
    }

    func testAutoClear() {
        let last = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(shouldAutoClear(lastChange: last, now: last.addingTimeInterval(11 * 60), minutes: 10))
        XCTAssertTrue(shouldAutoClear(lastChange: last, now: last.addingTimeInterval(10 * 60), minutes: 10))
        XCTAssertFalse(shouldAutoClear(lastChange: last, now: last.addingTimeInterval(9 * 60), minutes: 10))
        XCTAssertFalse(shouldAutoClear(lastChange: last, now: last.addingTimeInterval(24 * 3600), minutes: nil))
        XCTAssertFalse(shouldAutoClear(lastChange: last, now: last.addingTimeInterval(24 * 3600), minutes: 0))
    }
}
