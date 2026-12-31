import CryptoKit
import Synchronization
import XCTest
@testable import AchirdCore

private let transientType = "org.nspasteboard.TransientType"
private let concealedType = "org.nspasteboard.ConcealedType"

/// 진짜 NSPasteboard 대신 쓰는 가짜. 사용자의 클립보드를 건드리지 않는다.
@MainActor
private final class FakePasteboard: PasteboardAccessing {
    private(set) var changeCount = 0
    private var currentTypes: Set<String> = []
    private var source: String?
    private var content: ClipboardContent?
    private var bytes: Int?
    private var tiff: Data?
    private(set) var contentReads = 0
    private(set) var clears = 0

    /// 다른 앱이 복사한 것처럼 바꾼다.
    func external(_ content: ClipboardContent?, types: Set<String> = [], source: String? = nil, imageBytes: Int? = nil) {
        self.content = content
        self.source = source
        bytes = imageBytes
        tiff = nil
        currentTypes = types
        changeCount += 1
    }

    /// PNG 변환이 뒤로 미뤄지는 TIFF 복사.
    func externalTIFF(_ data: Data) {
        external(nil, imageBytes: data.count)
        tiff = data
    }

    var types: Set<String> { currentTypes }
    var sourceBundleID: String? { source }
    func readContent() -> PasteboardRead {
        contentReads += 1
        return PasteboardRead(content: content, imageBytes: bytes, deferredTIFF: tiff)
    }
    func write(_ c: ClipboardContent, selfMarker: String) -> Int {
        content = c
        currentTypes = [selfMarker]
        source = nil
        bytes = nil
        changeCount += 1
        return changeCount
    }
    func clear() -> Int {
        content = nil
        currentTypes = []
        clears += 1
        changeCount += 1
        return changeCount
    }
    var currentText: String? { if case .text(let s) = content { s } else { nil } }
    var isEmpty: Bool { content == nil }
}

@MainActor
private final class Clock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var undoTime: ContinuousClock.Instant?
}

/// 저장소가 `gate` 를 열 때까지 쓰기를 끝내지 못하게 한다.
private final class BlockingKeys: SymmetricKeyProvider {
    let gate = DispatchSemaphore(value: 0)
    private let fixed = SymmetricKey(size: .bits256)
    func key() throws -> SymmetricKey {
        gate.wait()
        gate.signal()
        return fixed
    }
}

private final class FailingKeys: SymmetricKeyProvider {
    struct Denied: Error {}
    let denied = Mutex(true)
    func key() throws -> SymmetricKey {
        if denied.withLock({ $0 }) { throw Denied() }
        return try FixedKeyProvider().key()
    }
}

@MainActor
final class ClipboardMonitorTests: XCTestCase {
    private struct Rig {
        let monitor: ClipboardMonitor
        let pasteboard: FakePasteboard
        let settings: SettingsStore
        let clock: Clock
        let log: EventLog
        let dir: URL
        var frontmost: FrontmostBox
    }

    @MainActor final class FrontmostBox { var id: String? }

    private func rig(dir: URL? = nil, keys: SymmetricKeyProvider = FixedKeyProvider(), settings existing: SettingsStore? = nil) throws -> Rig {
        let defaults = try makeTestDefaults("clipboard-monitor")
        let settings = existing ?? SettingsStore(defaults: defaults)
        let dir = dir ?? FileManager.default.temporaryDirectory.appending(path: "clipboard-monitor-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let log = EventLog(directory: dir.appending(path: "log"))
        let pasteboard = FakePasteboard()
        let clock = Clock()
        let front = FrontmostBox()
        let monitor = ClipboardMonitor(settings: settings,
                                       store: ClipboardStore(directory: dir.appending(path: "store"), keys: keys, maxItems: 200),
                                       eventLog: log, pasteboard: pasteboard,
                                       frontmostBundleID: { front.id }, now: { clock.now }, undoNow: { clock.undoTime ?? .now })
        return Rig(monitor: monitor, pasteboard: pasteboard, settings: settings, clock: clock, log: log, dir: dir, frontmost: front)
    }

    func testCapturesTextAndLogsOnlyKindAndLength() async throws {
        let r = try rig()
        r.pasteboard.external(.text("achird-test-1"), types: ["public.utf8-plain-text"], source: "com.apple.Notes")
        r.monitor.poll()
        XCTAssertEqual(r.monitor.history.count, 1)
        XCTAssertEqual(r.monitor.history[0].content, .text("achird-test-1"))
        XCTAssertEqual(r.monitor.history[0].sourceBundleID, "com.apple.Notes")
        XCTAssertEqual(r.monitor.history[0].date, r.clock.now)

        let line = try XCTUnwrap(r.log.recentLines.first { $0.contains("\"captured\"") })
        XCTAssertTrue(line.contains("\"cat\":\"clipboard\""), line)
        XCTAssertTrue(line.contains("\"kind\":\"text\""), line)
        XCTAssertTrue(line.contains("\"len\":\"13\""), line)
        XCTAssertFalse(r.log.recentLines.joined().contains("achird-test-1"), "내용은 로그에 없다")

        r.monitor.poll()
        XCTAssertEqual(r.monitor.history.count, 1, "changeCount 가 같으면 다시 읽지 않는다")
        XCTAssertEqual(r.pasteboard.contentReads, 1)
    }

    func testFrontmostBundleIDIsSourceFallback() throws {
        let r = try rig()
        r.frontmost.id = "com.apple.Safari"
        r.pasteboard.external(.text("x"), types: [])
        r.monitor.poll()
        XCTAssertEqual(r.monitor.history.first?.sourceBundleID, "com.apple.Safari")
    }

    func testOwnWriteIsSkipped() throws {
        let r = try rig()
        r.pasteboard.external(.text("one"))
        r.monitor.poll()
        r.pasteboard.external(.text("two"))
        r.monitor.poll()
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("two"), .text("one")])

        r.monitor.copyToPasteboard(r.monitor.history[1])
        XCTAssertEqual(r.pasteboard.currentText, "one")
        XCTAssertTrue(r.pasteboard.types.contains("local.achird.notch.self"))
        r.monitor.poll()
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("two"), .text("one")], "자기가 넣은 변경은 건너뛴다")
        XCTAssertEqual(r.pasteboard.contentReads, 2)
    }

    func testSelfMarkerFromAnotherChangeCountIsSkipped() throws {
        let r = try rig()
        r.pasteboard.external(.text("x"), types: ["local.achird.notch.self"])
        r.monitor.poll()
        XCTAssertTrue(r.monitor.history.isEmpty)
    }

    func testCleanURLRewritesPasteboardOnce() throws {
        let r = try rig()
        r.pasteboard.external(.text("https://a.com/p?utm_source=x&id=3"), types: ["public.utf8-plain-text"])
        r.monitor.poll()
        XCTAssertEqual(r.pasteboard.currentText, "https://a.com/p?id=3")
        XCTAssertTrue(r.pasteboard.types.contains("local.achird.notch.self"))
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("https://a.com/p?id=3")], "정리된 주소만 기록")
        r.monitor.poll()
        XCTAssertEqual(r.monitor.history.count, 1, "다시 쓴 변경은 건너뛴다")
        XCTAssertTrue(r.log.recentLines.contains { $0.contains("\"cleanURL\"") })
        XCTAssertFalse(r.log.recentLines.joined().contains("a.com"), "주소는 로그에 없다")
    }

    func testCleanURLDisabledKeepsOriginal() throws {
        let r = try rig()
        r.settings.settings.cleanURLEnabled = false
        r.pasteboard.external(.text("https://a.com/p?utm_source=x"))
        r.monitor.poll()
        XCTAssertEqual(r.pasteboard.currentText, "https://a.com/p?utm_source=x")
        XCTAssertEqual(r.monitor.history.first?.content, .text("https://a.com/p?utm_source=x"))
    }

    func testConcealedItemIsNeverRead() throws {
        let r = try rig()
        r.pasteboard.external(.text("hunter2"), types: [concealedType])
        r.monitor.poll()
        XCTAssertTrue(r.monitor.history.isEmpty)
        XCTAssertEqual(r.pasteboard.contentReads, 0, "무시할 항목은 내용을 읽지도 않는다")

        r.settings.settings.clipboardIgnoreConcealed = false
        r.pasteboard.external(.text("hunter2"), types: [concealedType])
        r.monitor.poll()
        XCTAssertEqual(r.monitor.history.count, 1)
    }

    func testIgnoredAppsAreSkipped() throws {
        let r = try rig()
        r.pasteboard.external(.text("pw"), source: "com.1password.1password")
        r.monitor.poll()
        r.frontmost.id = "com.bitwarden.desktop"
        r.pasteboard.external(.text("pw2"))
        r.monitor.poll()
        XCTAssertTrue(r.monitor.history.isEmpty)
        XCTAssertEqual(r.pasteboard.contentReads, 0)
    }

    // MARK: 클립보드 빌리기 (Task 23 스니펫 붙여넣기)

    func testLentWritesAreNotRecordedEvenWhenRestoringAnIgnoredAppsCopy() throws {
        let r = try rig()
        r.frontmost.id = "com.1password.1password"
        r.pasteboard.external(.text("pw"))
        r.monitor.poll()
        r.frontmost.id = "com.apple.TextEdit"
        r.monitor.lend { r.pasteboard.external(.text("안녕하세요")) }
        r.monitor.poll()
        r.monitor.lend { r.pasteboard.external(.text("pw")) } // 되돌리기: 표식 없이 원본 그대로
        r.monitor.poll()
        XCTAssertTrue(r.monitor.history.isEmpty, "되돌린 원본을 지금 전면 앱 기준으로 다시 판정하면 안 된다")
        XCTAssertEqual(r.pasteboard.contentReads, 0)
    }

    func testLendRecordsAPendingUserCopyFirst() throws {
        let r = try rig()
        r.pasteboard.external(.text("방금 복사"))
        r.monitor.lend { r.pasteboard.external(.text("빌린 글")) }
        r.monitor.poll()
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("방금 복사")])
    }

    func testLendDoesNotPushBackAutoClear() async throws {
        let r = try rig()
        r.settings.settings.clipboardAutoClearMinutes = 10
        r.pasteboard.external(.text("a"))
        r.monitor.poll()
        r.clock.now = r.clock.now.addingTimeInterval(9 * 60)
        r.monitor.lend { r.pasteboard.external(.text("빌린 글")) }
        r.monitor.lend { r.pasteboard.external(.text("a")) }
        let count = r.pasteboard.changeCount
        r.clock.now = r.clock.now.addingTimeInterval(2 * 60)
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertTrue(r.monitor.history.isEmpty, "자동 비우기는 사용자의 마지막 복사부터 센다")
        XCTAssertEqual(r.pasteboard.currentText, "a")
        XCTAssertEqual(r.pasteboard.changeCount, count)
    }

    func testOversizedImageIsSkipped() throws {
        let r = try rig()
        r.pasteboard.external(.image(png: Data([1])), imageBytes: ClipboardPolicy.maxImageBytes + 1)
        r.monitor.poll()
        XCTAssertTrue(r.monitor.history.isEmpty)
        r.pasteboard.external(.image(png: Data([1])), imageBytes: 1)
        r.monitor.poll()
        XCTAssertEqual(r.monitor.history.count, 1)
        let line = try XCTUnwrap(r.log.recentLines.last { $0.contains("\"captured\"") })
        XCTAssertTrue(line.contains("\"kind\":\"image\""), line)
    }

    private func tinyImage(_ type: NSBitmapImageRep.FileType) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: type, properties: [:]))
    }

    func testPendingTIFFConversionKeepsCopyOrderAndCannotOutliveClears() async throws {
        let r = try rig()
        let tiff = try tinyImage(.tiff)
        r.pasteboard.externalTIFF(tiff)
        r.monitor.poll()
        r.pasteboard.external(.text("뒤에 복사"))
        r.monitor.poll()
        XCTAssertTrue(r.monitor.hasPendingWrites)
        await r.monitor.settled()
        XCTAssertFalse(r.monitor.hasPendingWrites)
        XCTAssertEqual(r.monitor.history.map(\.kindName), ["text", "image"])

        for clear in [r.monitor.clearHistory, r.monitor.clearRecentHistory] {
            r.pasteboard.externalTIFF(tiff)
            r.monitor.poll()
            clear()
            await r.monitor.settled()
            XCTAssertTrue(r.monitor.history.isEmpty)
            let reopened = try rig(dir: r.dir)
            reopened.monitor.loadHistory()
            await reopened.monitor.settled()
            XCTAssertTrue(reopened.monitor.history.isEmpty)
        }
    }

    func testRecopiedImageOffersTIFFOnDemandAndIsNotRecordedAgain() throws {
        // 이름 붙인 별도 클립보드라 사용자의 클립보드는 건드리지 않는다.
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let pasteboard = SystemPasteboard(board: board)
        let png = try tinyImage(.png)
        let count = pasteboard.write(.image(png: png), selfMarker: ClipboardMonitor.selfMarker)
        XCTAssertEqual(count, pasteboard.changeCount)
        XCTAssertTrue(pasteboard.types.contains(ClipboardMonitor.selfMarker))
        XCTAssertTrue(pasteboard.types.contains(NSPasteboard.PasteboardType.tiff.rawValue))
        XCTAssertEqual(board.data(forType: .png), png)
        XCTAssertNotNil(board.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:)))
    }

    func testWhenSettledWaitsForWritesButNeverPastTheTimeout() async throws {
        let keys = BlockingKeys()
        let r = try rig(keys: keys)
        r.pasteboard.external(.text("x"))
        r.monitor.poll()
        let timedOut = expectation(description: "timeout")
        r.monitor.whenSettled(timeout: 0.05) { timedOut.fulfill() }
        await fulfillment(of: [timedOut], timeout: 2)
        XCTAssertTrue(r.monitor.hasPendingWrites)

        keys.gate.signal()
        let settled = expectation(description: "settled")
        r.monitor.whenSettled(timeout: 10) { settled.fulfill() }
        await fulfillment(of: [settled], timeout: 2)
        XCTAssertFalse(r.monitor.hasPendingWrites)
    }

    func testEmptyOrBlankTextIsSkipped() throws {
        let r = try rig()
        r.pasteboard.external(.text("  \n "))
        r.monitor.poll()
        r.pasteboard.external(nil)
        r.monitor.poll()
        XCTAssertTrue(r.monitor.history.isEmpty)
    }

    func testHistoryRespectsMaxItemsSetting() throws {
        let r = try rig()
        r.settings.settings.clipboardMaxItems = 3
        for i in 0..<5 {
            r.pasteboard.external(.text("t\(i)"))
            r.monitor.poll()
        }
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("t4"), .text("t3"), .text("t2")])
    }

    func testClearOnLockOrSleepFollowsSetting() throws {
        let r = try rig()
        r.pasteboard.external(.text("keep"))
        r.monitor.poll()
        r.monitor.setPinned(true, for: try XCTUnwrap(r.monitor.history.first).id)
        let history = r.monitor.history
        let count = r.pasteboard.changeCount
        for transition in ["sleep", "lock"] {
            r.monitor.handleLockOrSleep(reason: transition)
            XCTAssertEqual(r.monitor.history, history)
            XCTAssertEqual(r.pasteboard.currentText, "keep")
            XCTAssertEqual(r.pasteboard.changeCount, count)
        }

        r.settings.settings.clipboardClearOnLockOrSleep = true
        r.monitor.handleLockOrSleep(reason: "lock")
        XCTAssertTrue(r.monitor.history.isEmpty)
        XCTAssertTrue(r.pasteboard.isEmpty)
        r.monitor.poll()
        XCTAssertTrue(r.monitor.history.isEmpty, "비우면서 생긴 변경은 기록하지 않는다")
        XCTAssertTrue(r.log.recentLines.contains { $0.contains("\"cleared\"") && $0.contains("\"reason\":\"lock\"") })
    }

    func testIdleDeadlineKeepsOnlyTextAndFilePinsAndLeavesPasteboardUntouched() async throws {
        let r = try rig()
        r.settings.settings.clipboardAutoClearMinutes = 10
        let files = ClipboardContent.files([URL(fileURLWithPath: "/tmp/임시 문서.pdf"), URL(fileURLWithPath: "/tmp/부록.txt")])
        for entry in [ClipboardContent.text("고정 문구"), files] {
            r.pasteboard.external(entry)
            r.monitor.poll()
            r.monitor.setPinned(true, for: try XCTUnwrap(r.monitor.history.first).id)
        }
        let pins = r.monitor.history
        r.pasteboard.external(.image(png: Data([1])))
        r.monitor.poll()
        r.pasteboard.external(.text("기록에서 지울 현재 복사"))
        r.monitor.poll()
        let count = r.pasteboard.changeCount
        let deadline = r.clock.now.addingTimeInterval(600)
        r.clock.now = deadline.addingTimeInterval(-0.01)
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.count, 4)
        r.clock.now = deadline
        r.monitor.poll()
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, pins)
        XCTAssertEqual(r.pasteboard.currentText, "기록에서 지울 현재 복사")
        XCTAssertEqual(r.pasteboard.changeCount, count)
        XCTAssertEqual(r.pasteboard.clears, 0)
        r.clock.now = deadline.addingTimeInterval(3600)
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.log.recentLines.filter { $0.contains("\"reason\":\"auto\"") }.count, 1)
        let reopened = try rig(dir: r.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertEqual(reopened.monitor.history, pins)
    }

    func testAutoClearIgnoresNewerUserCopy() async throws {
        let r = try rig()
        r.settings.settings.clipboardAutoClearMinutes = 10
        r.pasteboard.external(.text("a"))
        r.monitor.poll()
        r.clock.now = r.clock.now.addingTimeInterval(9 * 60)
        r.pasteboard.external(.text("b"))
        r.monitor.poll()
        r.clock.now = r.clock.now.addingTimeInterval(9 * 60)
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.count, 2, "마지막 복사 시각부터 센다")
        r.clock.now = r.clock.now.addingTimeInterval(60)
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertTrue(r.monitor.history.isEmpty)
        XCTAssertEqual(r.pasteboard.currentText, "b")
        r.pasteboard.external(.text("c"))
        r.monitor.poll()
        r.clock.now = r.clock.now.addingTimeInterval(600)
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertTrue(r.monitor.history.isEmpty)
        XCTAssertEqual(r.pasteboard.currentText, "c")
        XCTAssertEqual(r.log.recentLines.filter { $0.contains("\"reason\":\"auto\"") }.count, 2)
    }

    func testEnabledLockOrSleepSupersedesPendingIdleClearIncludingPins() async throws {
        for transition in ["lock", "sleep"] {
            let r = try rig()
            r.settings.settings.clipboardAutoClearMinutes = 10
            r.settings.settings.clipboardClearOnLockOrSleep = true
            r.pasteboard.external(.text("고정 문구"))
            r.monitor.poll()
            r.monitor.setPinned(true, for: try XCTUnwrap(r.monitor.history.first).id)
            r.pasteboard.external(.text("일회용"))
            r.monitor.poll()
            await r.monitor.settled()
            r.clock.now = r.clock.now.addingTimeInterval(600)
            r.monitor.poll()
            r.monitor.handleLockOrSleep(reason: transition)
            XCTAssertTrue(r.monitor.history.isEmpty)
            XCTAssertTrue(r.pasteboard.isEmpty)
            await r.monitor.settled()
            r.monitor.poll()
            XCTAssertTrue(r.monitor.history.isEmpty)
            XCTAssertEqual(r.pasteboard.clears, 1)
            let reopened = try rig(dir: r.dir)
            reopened.monitor.loadHistory()
            await reopened.monitor.settled()
            XCTAssertTrue(reopened.monitor.history.isEmpty)
        }
    }

    func testFailedIdleClearRetriesAfterAnotherIdleIntervalWithoutANewCopy() async throws {
        let keys = FailingKeys()
        keys.denied.withLock { $0 = false }
        let r = try rig(keys: keys)
        r.settings.settings.clipboardAutoClearMinutes = 5
        r.pasteboard.external(.text("고정"))
        r.monitor.poll()
        r.monitor.setPinned(true, for: try XCTUnwrap(r.monitor.history.first).id)
        let pins = r.monitor.history
        r.pasteboard.external(.text("일반"))
        r.monitor.poll()
        await r.monitor.settled()
        let before = r.monitor.history
        let count = r.pasteboard.changeCount
        keys.denied.withLock { $0 = true }
        let deadline = r.clock.now.addingTimeInterval(300)
        r.clock.now = deadline
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, before)
        XCTAssertNotNil(r.monitor.persistenceError)
        for _ in 0..<3 { r.monitor.poll() }
        await r.monitor.settled()
        XCTAssertEqual(r.log.recentLines.filter { $0.contains("\"storeError\"") }.count, 1)

        keys.denied.withLock { $0 = false }
        r.clock.now = deadline.addingTimeInterval(299.99)
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, before)
        XCTAssertNotNil(r.monitor.persistenceError)
        r.clock.now = deadline.addingTimeInterval(300)
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, pins)
        XCTAssertNil(r.monitor.persistenceError)
        XCTAssertEqual(r.pasteboard.changeCount, count)
        XCTAssertEqual(r.pasteboard.currentText, "일반")
    }

    func testClearHistoryRemovesStoredFile() async throws {
        let r = try rig()
        r.pasteboard.external(.text("a"))
        r.monitor.poll()
        r.monitor.setPinned(true, for: try XCTUnwrap(r.monitor.history.first).id)
        await r.monitor.settled()
        let file = r.dir.appending(path: "store/history.sealed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        r.monitor.clearHistory()
        await r.monitor.settled()
        XCTAssertTrue(r.monitor.history.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(r.pasteboard.clears, 0, "버튼의 모두 지우기는 기록만 지운다")
    }

    func testRemovingCurrentPinnedRowKeepsOtherDuplicatePinsAndPasteboard() async throws {
        let r = try rig()
        let duplicate = ClipboardContent.text("같은 문구")
        let files = ClipboardContent.files([URL(fileURLWithPath: "/tmp/파일 A"), URL(fileURLWithPath: "/tmp/파일 B")])
        var ids: [UUID] = []
        for content in [duplicate, files, .text("보관할 문구"), duplicate] {
            r.pasteboard.external(content)
            r.monitor.poll()
            ids.append(try XCTUnwrap(r.monitor.history.first?.id))
        }
        for index in [1, 3, 2] { r.monitor.setPinned(true, for: ids[index]) }
        r.monitor.movePinned(ids[2], before: ids[1])
        await r.monitor.settled()
        let expected = r.monitor.history.filter { $0.id != ids[3] }
        let readCount = r.pasteboard.contentReads
        let change = r.pasteboard.changeCount

        r.monitor.removeItem(id: ids[3])
        r.monitor.removeItem(id: ids[3])
        await r.monitor.settled()
        r.monitor.poll()
        XCTAssertEqual(r.monitor.history, expected)
        XCTAssertEqual(r.monitor.history.last?.id, ids[0], "내용이 같아도 이전 기록은 남긴다")
        XCTAssertEqual(ClipboardItem.orderedPins(in: r.monitor.history).map(\.id), [ids[2], ids[1]])
        XCTAssertEqual(r.pasteboard.currentText, "같은 문구")
        XCTAssertEqual(r.pasteboard.contentReads, readCount)
        XCTAssertEqual(r.pasteboard.changeCount, change)
        let reopened = try rig(dir: r.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertEqual(reopened.monitor.history, expected)
    }

    func testFailedRowDeletionIsRetryableAndDoesNotSwallowPendingCopy() async throws {
        let keys = FailingKeys()
        keys.denied.withLock { $0 = false }
        let r = try rig(keys: keys)
        for text in ["보관", "삭제"] {
            r.pasteboard.external(.text(text))
            r.monitor.poll()
        }
        await r.monitor.settled()
        let old = r.monitor.history
        let id = try XCTUnwrap(old.first?.id)
        let file = r.dir.appending(path: "store/history.sealed")
        let original = try Data(contentsOf: file)
        keys.denied.withLock { $0 = true }
        r.monitor.removeItem(id: id)
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, old)
        XCTAssertNotNil(r.monitor.persistenceError)
        XCTAssertEqual(try Data(contentsOf: file), original)

        keys.denied.withLock { $0 = false }
        r.pasteboard.external(.text("아직 관찰하지 않은 새 복사"))
        r.monitor.removeItem(id: id)
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertNil(r.monitor.persistenceError)
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("아직 관찰하지 않은 새 복사"), .text("보관")])
        r.monitor.clearHistory()
        r.monitor.removeItem(id: try XCTUnwrap(r.monitor.history.first?.id))
        await r.monitor.settled()
        let reopened = try rig(dir: r.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertTrue(reopened.monitor.history.isEmpty)
    }

    func testRemovingUnsavedMemoryRowKeepsOtherMemoryOnlyHistory() async throws {
        let keys = FailingKeys()
        let r = try rig(keys: keys)
        for text in ["메모리 1", "메모리 2"] {
            r.pasteboard.external(.text(text))
            r.monitor.poll()
        }
        await r.monitor.settled()
        r.monitor.removeItem(id: try XCTUnwrap(r.monitor.history.first?.id))
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("메모리 1")])
        XCTAssertNotNil(r.monitor.persistenceError, "아직 저장되지 않은 다른 기록이 있다")
        XCTAssertEqual(r.pasteboard.currentText, "메모리 2")
        XCTAssertFalse(FileManager.default.fileExists(atPath: r.dir.appending(path: "store/history.sealed").path))
        keys.denied.withLock { $0 = false }
        r.monitor.undoRemoval(try XCTUnwrap(r.monitor.removalUndoID))
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("메모리 2"), .text("메모리 1")])
        XCTAssertNotNil(r.monitor.persistenceError)
        let reopened = try rig(dir: r.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertEqual(reopened.monitor.history.map(\.content), [.text("메모리 2")])
    }

    func testUndoRestoresExactRowBehindNewCopiesAndSurvivesRestart() async throws {
        let r = try rig()
        let text = String(repeating: "긴 본문", count: 100)
        for value in ["오래된 문구", text, "최신 문구"] {
            r.clock.now = r.clock.now.addingTimeInterval(1)
            r.pasteboard.external(.text(value), source: "test.source")
            r.monitor.poll()
        }
        let original = r.monitor.history
        r.monitor.removeItem(id: original[1].id)
        await r.monitor.settled()
        let token = try XCTUnwrap(r.monitor.removalUndoID)
        let whileDeleted = try rig(dir: r.dir)
        whileDeleted.monitor.loadHistory()
        await whileDeleted.monitor.settled()
        XCTAssertNil(whileDeleted.monitor.removalUndoID)
        XCTAssertFalse(whileDeleted.monitor.history.contains { $0.id == original[1].id })
        r.clock.now = r.clock.now.addingTimeInterval(1)
        r.pasteboard.external(.text(text), source: "test.new")
        r.monitor.poll()
        let latest = try XCTUnwrap(r.monitor.history.first)
        let reads = r.pasteboard.contentReads, count = r.pasteboard.changeCount
        r.monitor.undoRemoval(token)
        r.monitor.undoRemoval(token)
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, [latest] + original)
        XCTAssertNil(r.monitor.removalUndoID)
        XCTAssertEqual(r.pasteboard.contentReads, reads)
        XCTAssertEqual(r.pasteboard.changeCount, count)
        let reopened = try rig(dir: r.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertEqual(reopened.monitor.history, r.monitor.history)
    }

    func testOnlyLatestSuccessfulDeletionCanBeUndoneUntilExactDeadline() async throws {
        let r = try rig()
        let start = ContinuousClock.now
        r.clock.undoTime = start
        for text in ["A","B","C"] { r.pasteboard.external(.text(text)); r.monitor.poll() }
        let rows = r.monitor.history
        r.monitor.removeItem(id: rows[0].id)
        await r.monitor.settled()
        let first = try XCTUnwrap(r.monitor.removalUndoID)
        r.monitor.removeItem(id: rows[1].id)
        r.monitor.undoRemoval(first)
        await r.monitor.settled()
        let second = try XCTUnwrap(r.monitor.removalUndoID)
        XCTAssertNotEqual(first, second)
        r.monitor.removeItem(id: rows[1].id)
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.removalUndoID, second)
        r.clock.undoTime = start.advanced(by: .milliseconds(4999))
        r.monitor.undoRemoval(second)
        r.clock.undoTime = start.advanced(by: .seconds(10))
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, Array(rows[1...]))
        r.monitor.removeItem(id: rows[1].id)
        await r.monitor.settled()
        let third = try XCTUnwrap(r.monitor.removalUndoID)
        XCTAssertNotEqual(third, second, "같은 항목을 다시 지워도 별개 토큰")
        r.monitor.undoRemoval(second)
        XCTAssertEqual(r.monitor.removalUndoID, third)
        r.clock.undoTime = start.advanced(by: .seconds(15))
        r.monitor.undoRemoval(third)
        await r.monitor.settled()
        XCTAssertNil(r.monitor.removalUndoID)
        XCTAssertEqual(r.monitor.history, [rows[2]])
    }

    func testUndoOfferExpiresWithoutInput() async throws {
        let r = try rig()
        r.pasteboard.external(.text("잠시 보관"))
        r.monitor.poll()
        r.monitor.removeItem(id: try XCTUnwrap(r.monitor.history.first?.id))
        await r.monitor.settled()
        XCTAssertNotNil(r.monitor.removalUndoID)
        try await Task.sleep(for: .milliseconds(5200))
        XCTAssertNil(r.monitor.removalUndoID)
    }

    func testUndoAtCapacityKeepsAllRowsAndKeyFailureCanBeRetried() async throws {
        let keys = FailingKeys()
        keys.denied.withLock { $0 = false }
        let r = try rig(keys: keys)
        r.settings.settings.clipboardMaxItems = 2
        for text in ["보관", "삭제"] { r.pasteboard.external(.text(text)); r.monitor.poll() }
        let item = try XCTUnwrap(r.monitor.history.first)
        r.monitor.removeItem(id: item.id)
        await r.monitor.settled()
        let token = try XCTUnwrap(r.monitor.removalUndoID)
        r.pasteboard.external(.text("새 복사"))
        r.monitor.poll()
        let full = r.monitor.history
        r.monitor.undoRemoval(token)
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, full)
        XCTAssertTrue(try XCTUnwrap(r.monitor.persistenceError).contains("한도"))
        XCTAssertEqual(r.monitor.removalUndoID, token)
        r.settings.settings.clipboardMaxItems = 3
        keys.denied.withLock { $0 = true }
        r.monitor.undoRemoval(token)
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, full)
        XCTAssertEqual(r.monitor.removalUndoID, token)
        keys.denied.withLock { $0 = false }
        r.monitor.undoRemoval(token)
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, [full[0],item,full[1]])
        XCTAssertNil(r.monitor.persistenceError)
    }

    func testBulkClearInvalidatesUnclaimedUndoButHonorsPreviouslyAcceptedPinRestore() async throws {
        for action in ["recent","full","idle","lock","accepted-first"] {
            let r = try rig()
            r.settings.settings.clipboardClearOnLockOrSleep = true
            r.settings.settings.clipboardAutoClearMinutes = 1
            r.pasteboard.external(.text("고정"))
            r.monitor.poll()
            let id = try XCTUnwrap(r.monitor.history.first?.id)
            r.monitor.setPinned(true, for: id)
            r.monitor.removeItem(id: id)
            await r.monitor.settled()
            let token = try XCTUnwrap(r.monitor.removalUndoID)
            switch action {
            case "accepted-first": r.monitor.undoRemoval(token); r.monitor.clearRecentHistory()
            case "recent": r.monitor.clearRecentHistory()
            case "full": r.monitor.clearHistory()
            case "lock": r.monitor.handleLockOrSleep(reason: "lock")
            default: r.clock.now = r.clock.now.addingTimeInterval(60); r.monitor.poll()
            }
            XCTAssertNil(r.monitor.removalUndoID)
            r.monitor.undoRemoval(token)
            await r.monitor.settled()
            XCTAssertEqual(r.monitor.history.map(\.id), action == "accepted-first" ? [id] : [])
            let disk = try rig(dir: r.dir)
            disk.monitor.loadHistory()
            await disk.monitor.settled()
            XCTAssertEqual(disk.monitor.history, r.monitor.history)
        }
    }

    func testHistorySurvivesRestart() async throws {
        let first = try rig()
        first.pasteboard.external(.text("persisted"))
        first.monitor.poll()
        await first.monitor.settled()

        let second = try rig(dir: first.dir)
        second.monitor.loadHistory()
        await second.monitor.settled()
        XCTAssertEqual(second.monitor.history.map(\.content), [.text("persisted")])
        XCTAssertNil(second.monitor.persistenceError)
    }

    func testClearRecentDuringStartupPreservesPinsAndOnlyLaterCopies() async throws {
        let first = try rig()
        first.pasteboard.external(.text("고정"))
        first.monitor.poll()
        let pin = try XCTUnwrap(first.monitor.history.first?.id)
        first.monitor.setPinned(true, for: pin)
        first.pasteboard.external(.text("이전 기록"))
        first.monitor.poll()
        await first.monitor.settled()

        let r = try rig(dir: first.dir)
        r.monitor.loadHistory()
        r.pasteboard.external(.text("먼저 복사"))
        r.monitor.poll()
        r.monitor.clearRecentHistory()
        r.pasteboard.external(.text("고정"))
        r.monitor.poll()
        r.pasteboard.external(.text("나중 복사"))
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("나중 복사"), .text("고정")])
        XCTAssertEqual(r.monitor.history.last?.id, pin)
        XCTAssertEqual(r.monitor.history.last?.isPinned, true)
        XCTAssertEqual(r.pasteboard.clears, 0)
        let disk = try rig(dir: r.dir)
        disk.monitor.loadHistory()
        await disk.monitor.settled()
        XCTAssertEqual(disk.monitor.history, r.monitor.history)
    }

    func testClearRecentOrdersQueuedPinChangesAndFullClear() async throws {
        let r = try rig()
        r.pasteboard.external(.text("고정 해제 대상"))
        r.monitor.poll()
        let first = try XCTUnwrap(r.monitor.history.first?.id)
        r.monitor.setPinned(true, for: first)
        r.pasteboard.external(.text("고정 대상"))
        r.monitor.poll()
        let second = try XCTUnwrap(r.monitor.history.first?.id)
        r.monitor.setPinned(false, for: first)
        r.monitor.setPinned(true, for: second)
        r.monitor.clearRecentHistory()
        r.monitor.setPinned(false, for: second)
        r.monitor.setPinned(true, for: second)
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.map(\.id), [second])
        XCTAssertEqual(r.monitor.history.first?.isPinned, true)

        r.monitor.clearRecentHistory()
        r.monitor.clearHistory()
        r.pasteboard.external(.text("전체 삭제 뒤 복사"))
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("전체 삭제 뒤 복사")])
        let reopened = try rig(dir: r.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertEqual(reopened.monitor.history, r.monitor.history)
    }

    func testRecentClearFailureKeepsVisibleRetryAndEncryptedHistory() async throws {
        let keys = FailingKeys()
        keys.denied.withLock { $0 = false }
        let r = try rig(keys: keys)
        r.pasteboard.external(.text("보관"))
        r.monitor.poll()
        let id = try XCTUnwrap(r.monitor.history.first?.id)
        r.monitor.setPinned(true, for: id)
        r.pasteboard.external(.text("삭제 대상"))
        r.monitor.poll()
        await r.monitor.settled()
        let file = r.dir.appending(path: "store/history.sealed")
        let before = try Data(contentsOf: file)
        keys.denied.withLock { $0 = true }
        r.monitor.clearRecentHistory()
        await r.monitor.settled()
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertNotNil(r.monitor.persistenceError)
        XCTAssertEqual(r.monitor.history.first?.isPinned, false)
        keys.denied.withLock { $0 = false }
        r.monitor.clearRecentHistory()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.map(\.id), [id])
        XCTAssertNil(r.monitor.persistenceError)
        XCTAssertEqual(r.pasteboard.currentText, "삭제 대상")
    }

    func testManualClearsSkipUnpolledCopiesWithoutReadingOrResettingThePasteboard() async throws {
        for all in [false, true] {
            let r = try rig()
            r.settings.settings.clipboardAutoClearMinutes = 10
            r.pasteboard.external(.text("기존"))
            r.monitor.poll()
            r.clock.now = r.clock.now.addingTimeInterval(9 * 60)
            r.pasteboard.external(.text("직전 복사"))
            let count = r.pasteboard.changeCount
            if all { r.monitor.clearHistory() } else { r.monitor.clearRecentHistory() }
            r.clock.now = r.clock.now.addingTimeInterval(2 * 60)
            r.monitor.poll()
            await r.monitor.settled()
            XCTAssertTrue(r.monitor.history.isEmpty)
            XCTAssertEqual(r.pasteboard.contentReads, 1)
            XCTAssertEqual(r.pasteboard.changeCount, count)
            XCTAssertEqual(r.pasteboard.currentText, "직전 복사")
            XCTAssertFalse(r.log.recentLines.contains { $0.contains("\"reason\":\"auto\"") },
                           "읽지 않은 사용자 복사도 유휴 시간을 다시 센다")
            r.pasteboard.external(.text("직후 복사"))
            r.monitor.poll()
            XCTAssertEqual(r.monitor.history.map(\.content), [.text("직후 복사")])
            await r.monitor.settled()
        }
    }

    func testManualClearPermissionFailureCanBeRetriedAndKeepsLaterCopies() async throws {
        let r = try rig()
        r.pasteboard.external(.text("고정"))
        r.monitor.poll()
        let id = try XCTUnwrap(r.monitor.history.first?.id)
        r.monitor.setPinned(true, for: id)
        await r.monitor.settled()
        let folder = r.dir.appending(path: "store")
        let file = folder.appending(path: "history.sealed")
        let original = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let cold = try rig(dir: r.dir)
        cold.monitor.clearRecentHistory()
        await cold.monitor.settled()
        XCTAssertNotNil(cold.monitor.persistenceError, "권한 오류와 빈 저장소를 구분한다")
        r.monitor.clearHistory()
        await r.monitor.settled()
        XCTAssertNotNil(r.monitor.persistenceError)
        XCTAssertEqual(r.monitor.history.first?.id, id)
        XCTAssertEqual(r.monitor.history.first?.isPinned, true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(try Data(contentsOf: file), original)

        r.monitor.clearHistory()
        r.pasteboard.external(.text("재시도 뒤 복사"))
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertNil(r.monitor.persistenceError)
        XCTAssertEqual(r.monitor.history.map(\.content), [.text("재시도 뒤 복사")])
        let reopened = try rig(dir: r.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertEqual(reopened.monitor.history, r.monitor.history)
    }

    func testHistoryThatFailedToLoadComesBackAfterNextSave() async throws {
        let first = try rig()
        first.pasteboard.external(.text("옛 항목"))
        first.monitor.poll()
        await first.monitor.settled()
        let folder = first.dir.appending(path: "store")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let second = try rig(dir: first.dir)
        second.monitor.loadHistory()
        await second.monitor.settled()
        XCTAssertEqual(second.monitor.history, [])
        XCTAssertNotNil(second.monitor.persistenceError)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        second.pasteboard.external(.text("새 항목"))
        second.monitor.poll()
        await second.monitor.settled() // 새 항목 저장
        await second.monitor.settled() // 이어서 도는 다시 불러오기
        XCTAssertEqual(second.monitor.history.map(\.content), [.text("새 항목"), .text("옛 항목")])
        XCTAssertNil(second.monitor.persistenceError)
    }

    func testRecopyDuringStartupKeepsPinnedFileIDAndCanBeUnpinned() async throws {
        let first = try rig()
        let files = ClipboardContent.files([URL(fileURLWithPath: "/tmp/고정 문서.pdf")])
        first.pasteboard.external(files)
        first.monitor.poll()
        let id = try XCTUnwrap(first.monitor.history.first?.id)
        first.monitor.setPinned(true, for: id)
        first.pasteboard.external(.image(png: Data([1])))
        first.monitor.poll()
        let image = try XCTUnwrap(first.monitor.history.first)
        first.monitor.setPinned(true, for: image.id)
        XCTAssertFalse(try XCTUnwrap(first.monitor.history.first).isPinned)
        await first.monitor.settled()

        let second = try rig(dir: first.dir)
        second.monitor.loadHistory()
        second.pasteboard.external(files)
        second.monitor.poll()
        await second.monitor.settled()
        XCTAssertEqual(second.monitor.history.map(\.id), [id, image.id])
        XCTAssertTrue(try XCTUnwrap(second.monitor.history.first).isPinned)
        let disk = try rig(dir: first.dir)
        disk.monitor.loadHistory()
        await disk.monitor.settled()
        XCTAssertEqual(disk.monitor.history, second.monitor.history)
        second.monitor.setPinned(false, for: id)
        await second.monitor.settled()
        let reopened = try rig(dir: first.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertFalse(try XCTUnwrap(reopened.monitor.history.first).isPinned)
        XCTAssertEqual(reopened.monitor.history.first?.id, id)
    }

    func testMovingPinsSurvivesRecopyStartupAndRepinGoesLast() async throws {
        let r = try rig()
        let files = ClipboardContent.files([URL(fileURLWithPath: "/tmp/순서.pdf"), URL(fileURLWithPath: "/tmp/부록.txt")])
        let entries: [ClipboardContent] = [.text("첫 문구"), files, .text("끝 문구")]
        var ids: [UUID] = []
        for entry in entries {
            r.pasteboard.external(entry)
            r.monitor.poll()
            let id = try XCTUnwrap(r.monitor.history.first?.id)
            r.monitor.setPinned(true, for: id)
            ids.append(id)
        }
        await r.monitor.settled()
        XCTAssertEqual(ClipboardItem.orderedPins(in: r.monitor.history).map(\.id), ids)
        let count = r.pasteboard.changeCount
        r.monitor.movePinned(ids[2], before: ids[0])
        await r.monitor.settled()
        XCTAssertEqual(r.pasteboard.changeCount, count)
        XCTAssertEqual(r.monitor.history.map(\.id), Array(ids.reversed()))
        let moved = [ids[2], ids[0], ids[1]]
        XCTAssertEqual(ClipboardItem.orderedPins(in: r.monitor.history).map(\.id), moved)

        let fresh = try rig(dir: r.dir)
        fresh.pasteboard.external(files)
        fresh.monitor.poll()
        fresh.monitor.loadHistory()
        fresh.pasteboard.external(entries[0])
        fresh.monitor.poll()
        await fresh.monitor.settled()
        XCTAssertEqual(fresh.monitor.history.map(\.id), [ids[0], ids[1], ids[2]])
        XCTAssertEqual(ClipboardItem.orderedPins(in: fresh.monitor.history).map(\.id), moved)
        fresh.monitor.movePinned(ids[0], before: nil)
        fresh.monitor.clearRecentHistory()
        await fresh.monitor.settled()
        XCTAssertEqual(ClipboardItem.orderedPins(in: fresh.monitor.history).map(\.id), [ids[2], ids[1], ids[0]])
        fresh.monitor.setPinned(false, for: ids[2])
        fresh.monitor.setPinned(true, for: ids[2])
        await fresh.monitor.settled()
        let reopened = try rig(dir: r.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertEqual(ClipboardItem.orderedPins(in: reopened.monitor.history).map(\.id), [ids[1], ids[0], ids[2]])
        XCTAssertEqual(reopened.monitor.history, fresh.monitor.history)
    }

    func testFailedReorderAndFailedUnpinPreserveSavedRank() async throws {
        let keys = FailingKeys()
        keys.denied.withLock { $0 = false }
        let r = try rig(keys: keys)
        var ids: [UUID] = []
        for text in ["A", "B", "C"] {
            r.pasteboard.external(.text(text))
            r.monitor.poll()
            let id = try XCTUnwrap(r.monitor.history.first?.id)
            r.monitor.setPinned(true, for: id)
            ids.append(id)
        }
        r.monitor.movePinned(ids[2], before: ids[0])
        await r.monitor.settled()
        let order = [ids[2], ids[0], ids[1]]
        let file = r.dir.appending(path: "store/history.sealed")
        let before = try Data(contentsOf: file)
        keys.denied.withLock { $0 = true }
        r.monitor.movePinned(ids[1], before: ids[0])
        await r.monitor.settled()
        r.monitor.setPinned(false, for: ids[0])
        await r.monitor.settled()
        XCTAssertEqual(ClipboardItem.orderedPins(in: r.monitor.history).map(\.id), order)
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertNotNil(r.monitor.persistenceError)
        keys.denied.withLock { $0 = false }
        r.monitor.movePinned(ids[1], before: ids[0])
        r.settings.settings.clipboardClearOnLockOrSleep = true
        r.monitor.handleLockOrSleep(reason: "lock")
        await r.monitor.settled()
        XCTAssertTrue(r.monitor.history.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testLoadMergesWithItemsCapturedBeforeLoadFinished() async throws {
        let first = try rig()
        first.pasteboard.external(.text("old"))
        first.monitor.poll()
        await first.monitor.settled()

        let second = try rig(dir: first.dir)
        second.pasteboard.external(.text("new"))
        second.monitor.loadHistory()
        second.monitor.poll()
        await second.monitor.settled()
        XCTAssertEqual(second.monitor.history.map(\.content), [.text("new"), .text("old")])
    }

    func testClearWhileStartupLoadIsPendingDoesNotBringOldHistoryBack() async throws {
        let first = try rig()
        first.pasteboard.external(.text("old"))
        first.monitor.poll()
        await first.monitor.settled()

        let second = try rig(dir: first.dir)
        second.monitor.loadHistory()
        second.monitor.clearHistory()
        await second.monitor.settled()
        XCTAssertTrue(second.monitor.history.isEmpty, "비운 뒤 늦게 끝난 불러오기가 옛 기록을 되살리면 안 된다")

        // 비운 뒤 새로 복사한 것은 남는다.
        let third = try rig(dir: first.dir)
        first.pasteboard.external(.text("old again"))
        first.monitor.poll()
        await first.monitor.settled()
        third.monitor.loadHistory()
        third.settings.settings.clipboardClearOnLockOrSleep = true
        third.monitor.handleLockOrSleep(reason: "lock") // 잠금으로 모두 비우기(clearEverything)도 같은 경로
        third.pasteboard.external(.text("new"))
        third.monitor.poll()
        await third.monitor.settled()
        XCTAssertEqual(third.monitor.history.map(\.content), [.text("new")])
    }

    func testStoreFailureKeepsMemoryHistoryAndReports() async throws {
        let r = try rig(keys: FailingKeys())
        r.pasteboard.external(.text("only in memory"))
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.count, 1)
        XCTAssertNotNil(r.monitor.persistenceError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: r.dir.appending(path: "store/history.sealed").path),
                       "키가 없으면 평문으로라도 쓰지 않는다")
        XCTAssertTrue(r.log.recentLines.contains { $0.contains("\"storeError\"") })
    }

    func testFailedPinRestoresSavedStateBeforeLaterSuccessfulCapture() async throws {
        let keys = FailingKeys()
        keys.denied.withLock { $0 = false }
        let r = try rig(keys: keys)
        r.pasteboard.external(.text("문구"))
        r.monitor.poll()
        await r.monitor.settled()
        let item = try XCTUnwrap(r.monitor.history.first)

        keys.denied.withLock { $0 = true }
        r.monitor.setPinned(true, for: item.id)
        r.monitor.setPinned(false, for: item.id)
        r.monitor.setPinned(true, for: item.id)
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history, [item])
        XCTAssertNotNil(r.monitor.persistenceError)

        keys.denied.withLock { $0 = false }
        r.pasteboard.external(.text("다음 복사"))
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertNil(r.monitor.persistenceError)
        let reopened = try rig(dir: r.dir)
        reopened.monitor.loadHistory()
        await reopened.monitor.settled()
        XCTAssertEqual(reopened.monitor.history, r.monitor.history)
        r.monitor.setPinned(true, for: item.id)
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.last?.isPinned, true)
    }

    func testRecordAndCopySavesToHistoryWithoutDuplicateOnNextPoll() async throws {
        let r = try rig()
        r.monitor.recordAndCopy(.text("OCR 추출 결과"))
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.count, 1)
        XCTAssertEqual(r.monitor.history.first?.content, .text("OCR 추출 결과"))
        // 다음 폴링에서 중복으로 쌓이지 않아야 한다.
        r.monitor.poll()
        await r.monitor.settled()
        XCTAssertEqual(r.monitor.history.count, 1)
    }
}
