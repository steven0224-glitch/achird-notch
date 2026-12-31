import XCTest
@testable import AchirdCore

final class FolderInboxTests: XCTestCase {
    private typealias E = FolderInbox.Entry
    private let download: (String) -> FolderInbox.Kind? = { _ in .download }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    /// 1초마다 한 번 본다.
    private func look(_ inbox: inout FolderInbox, _ entries: [FolderInbox.Entry], kind: (String) -> FolderInbox.Kind?) -> (arrivals: [FolderInbox.Arrival], again: Bool) {
        clock += 1
        return inbox.scan(entries, at: clock, kind: kind)
    }

    func testExistingFilesAreSilentAndFinishedDownloadArrivesOnceSettled() {
        let old = E(name: "예전.pdf", inode: 1, size: 10)
        var inbox = FolderInbox(existing: [old])
        XCTAssertEqual(look(&inbox, [old], kind: download).arrivals, [])

        // Chrome: 받는 중에는 .crdownload, 끝나면 같은 파일의 이름만 바뀐다.
        let partial = E(name: "보고서.pdf.crdownload", inode: 2, size: 500)
        let during = look(&inbox, [old, partial], kind: download)
        XCTAssertEqual(during.arrivals, [])
        XCTAssertFalse(during.again, "받는 동안 1초마다 깨지 않는다")
        let done = E(name: "보고서.pdf", inode: 2, size: 900)
        XCTAssertTrue(look(&inbox, [old, done], kind: download).again)
        XCTAssertEqual(look(&inbox, [old, done], kind: download).arrivals, [.init(name: "보고서.pdf", kind: .download)])
        let after = look(&inbox, [old, done], kind: download)
        XCTAssertEqual(after.arrivals, [])
        XCTAssertFalse(after.again)
    }

    func testPlaceholderNextToPartialWaits() {
        var inbox = FolderInbox(existing: [])
        let holder = E(name: "a.zip", inode: 5, size: 0), part = E(name: "a.zip.part", inode: 6, size: 100)
        XCTAssertFalse(look(&inbox, [holder, part], kind: download).again)
        let done = E(name: "a.zip", inode: 6, size: 300)
        _ = look(&inbox, [done], kind: download)
        XCTAssertEqual(look(&inbox, [done], kind: download).arrivals.map(\.name), ["a.zip"])
    }

    /// 이름 바꾸기·고쳐 저장하기·표식 없는 파일은 새 다운로드가 아니다.
    func testRenamesEditsAndPlainFilesAreNotArrivals() {
        var inbox = FolderInbox(existing: [E(name: "a.pdf", inode: 1, size: 10), E(name: "b.txt", inode: 2, size: 10)])
        let changed = [E(name: "a 최종.pdf", inode: 1, size: 10), E(name: "b.txt", inode: 9, size: 12)]
        for _ in 0..<3 { XCTAssertEqual(look(&inbox, changed, kind: download).arrivals, []) }

        let plain = changed + [E(name: "직접 만든 파일.txt", inode: 11, size: 3)]
        var rounds = 0
        while look(&inbox, plain, kind: { _ in nil }).again { rounds += 1; if rounds > 20 { break } }
        XCTAssertEqual(rounds, FolderInbox.patience)
        XCTAssertEqual(look(&inbox, plain, kind: download).arrivals, [], "보통 파일로 친 뒤에는 다시 보지 않는다")
    }

    func testGrowingFileWaitsUntilItStops() {
        var inbox = FolderInbox(existing: [])
        for size in 1...12 {
            let result = look(&inbox, [E(name: "녹화.mov", inode: 3, size: Int64(size))], kind: { _ in .capture })
            XCTAssertEqual(result.arrivals, [])
            XCTAssertTrue(result.again)
        }
        XCTAssertEqual(look(&inbox, [E(name: "녹화.mov", inode: 3, size: 12)], kind: { _ in .capture }).arrivals.map(\.kind), [.capture])
    }

    func testSameNameAfterDeletionArrivesAgain() {
        let first = E(name: "a.pdf", inode: 1, size: 10)
        var inbox = FolderInbox(existing: [first])
        _ = look(&inbox, [], kind: download)
        let second = E(name: "a.pdf", inode: 2, size: 10)
        _ = look(&inbox, [second], kind: download)
        XCTAssertEqual(look(&inbox, [second], kind: download).arrivals.map(\.name), ["a.pdf"])
    }

    /// 폴더가 잇달아 바뀌어 금방 다시 봐도, 쓰는 중인 파일을 다 받은 것으로 치지 않는다.
    func testQuickLooksDoNotSettle() {
        var inbox = FolderInbox(existing: [])
        let file = E(name: "a.pdf", inode: 1, size: 10)
        for tenth in 0..<9 {
            let result = inbox.scan([file], at: t0 + Double(tenth) / 10, kind: download)
            XCTAssertEqual(result.arrivals, [])
            XCTAssertTrue(result.again)
        }
        XCTAssertEqual(inbox.scan([file], at: t0 + 1, kind: download).arrivals.map(\.name), ["a.pdf"])
    }

    /// 예전에 받은 파일을 옮겨 오면 표식이 남아 있어도 알리지 않는다. 오래 걸린 다운로드는 알린다.
    func testMovedInOldFilesAreSilentButLongDownloadsArrive() {
        var inbox = FolderInbox(existing: [])
        let old = E(name: "예전 논문.pdf", inode: 1, size: 10, born: t0 - 86_400)
        for _ in 0..<3 {
            let result = look(&inbox, [old], kind: download)
            XCTAssertEqual(result.arrivals, [])
            XCTAssertFalse(result.again)
        }
        // Safari: 받는 중에는 폴더 꾸러미이고, 끝나면 안의 파일(다른 inode)이 나온다.
        _ = look(&inbox, [old, E(name: "큰 파일.zip.download", inode: 2, size: 1, born: t0 - 7200)], kind: download)
        let done = E(name: "큰 파일.zip", inode: 3, size: 900, born: t0 - 7200)
        _ = look(&inbox, [old, done], kind: download)
        XCTAssertEqual(look(&inbox, [old, done], kind: download).arrivals.map(\.name), ["큰 파일.zip"])
    }

    /// 보낸 쪽 날짜를 지키는 파일은 격리 표식의 시각으로 본다. 숨김 임시 파일로 고쳐 저장한 옛 파일은 새것이 아니다.
    func testStampedOldDateArrivesAndSafeSaveDoesNot() {
        var inbox = FolderInbox(existing: [E(name: "b.pdf", inode: 1, size: 10)])
        let photo = E(name: "IMG_1.heic", inode: 2, size: 10, born: t0 - 86_400)
        _ = inbox.scan([photo], at: t0, kind: download, stamped: { _ in self.t0 - 5 })
        XCTAssertEqual(inbox.scan([photo], at: t0 + 1, kind: download).arrivals.map(\.name), ["IMG_1.heic"])

        inbox = FolderInbox(existing: [E(name: "b.pdf", inode: 1, size: 10)])
        _ = inbox.scan([E(name: "b.pdf", inode: 1, size: 10), E(name: ".b.pdf.sb-1", inode: 3, size: 12)], at: t0, kind: download)
        for i in 1...3 { XCTAssertEqual(inbox.scan([E(name: "b.pdf", inode: 3, size: 12)], at: t0 + Double(i), kind: download).arrivals, []) }
    }

    /// 같은 이름을 덮어쓴 다운로드, 임의 글자가 낀 임시 이름, 취소하고 남은 조각.
    func testOverwritesRandomPartialsAndLeftovers() {
        var inbox = FolderInbox(existing: [E(name: "a.pdf", inode: 1, size: 10)])
        _ = look(&inbox, [E(name: "a.pdf", inode: 1, size: 10), E(name: "a.pdf.crdownload", inode: 2, size: 5)], kind: download)
        let new = E(name: "a.pdf", inode: 2, size: 20)
        _ = look(&inbox, [new], kind: download)
        XCTAssertEqual(look(&inbox, [new], kind: download).arrivals.map(\.name), ["a.pdf"])
        XCTAssertEqual(look(&inbox, [new], kind: download).arrivals, [], "한 번만")

        let during = [new, E(name: "b.zip", inode: 3, size: 0), E(name: "b.x7Kq.zip.part", inode: 4, size: 5)]
        for _ in 0..<8 { XCTAssertEqual(look(&inbox, during, kind: download).arrivals, []) }
        let b = E(name: "b.zip", inode: 4, size: 50)
        _ = look(&inbox, [new, b], kind: download)
        XCTAssertEqual(look(&inbox, [new, b], kind: download).arrivals.map(\.name), ["b.zip"])

        let left = [new, b, E(name: "c.zip.part", inode: 5, size: 5), E(name: "c.zip", inode: 6, size: 70)]
        _ = look(&inbox, left, kind: download)
        XCTAssertEqual(look(&inbox, left, kind: download).arrivals.map(\.name), ["c.zip"])
    }

    func testReadsMarksFromDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, mark) in [("캡처.png", "com.apple.metadata:kMDItemIsScreenCapture"), ("받음.pdf", "com.apple.metadata:kMDItemWhereFroms"), ("그냥.txt", nil)] {
            let url = folder.appending(path: name)
            try Data("x".utf8).write(to: url)
            if let mark { XCTAssertEqual(setxattr(url.path, mark, "1", 1, 0, 0), 0) }
        }
        XCTAssertEqual(Set(try FolderInbox.entries(in: folder).map { $0.name.precomposedStringWithCanonicalMapping }), ["캡처.png", "받음.pdf", "그냥.txt"])
        XCTAssertEqual(FolderInbox.kind(of: folder.appending(path: "캡처.png")), .capture)
        XCTAssertEqual(FolderInbox.kind(of: folder.appending(path: "받음.pdf")), .download)
        XCTAssertNil(FolderInbox.kind(of: folder.appending(path: "그냥.txt")))
        XCTAssertNil(FolderInbox.stamped(folder.appending(path: "그냥.txt")))
        let mark = "0083;6b49d200;Safari;ABC"
        XCTAssertEqual(setxattr(folder.appending(path: "그냥.txt").path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0), 0)
        XCTAssertEqual(FolderInbox.stamped(folder.appending(path: "그냥.txt")), t0)
        XCTAssertThrowsError(try FolderInbox.entries(in: folder.appending(path: "없는 폴더")))
    }

    func testCaptureFolder() {
        let home = URL(filePath: "/Users/x", directoryHint: .isDirectory)
        XCTAssertEqual(FolderInbox.captureFolder(location: nil, home: home).path, "/Users/x/Desktop")
        XCTAssertEqual(FolderInbox.captureFolder(location: "", home: home).path, "/Users/x/Desktop")
        XCTAssertEqual(FolderInbox.captureFolder(location: "~/Pictures/캡처", home: home).path, "/Users/x/Pictures/캡처")
        XCTAssertEqual(FolderInbox.captureFolder(location: "/Volumes/a/b/", home: home).path, "/Volumes/a/b")
    }
}
