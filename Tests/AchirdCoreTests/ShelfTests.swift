import XCTest
@testable import AchirdCore

@MainActor
final class ShelfTests: XCTestCase {
    private var root: URL!
    private var shelfDir: URL { root.appendingPathComponent("Shelf") }
    private var sourceDir: URL { root.appendingPathComponent("src") }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeFile(_ name: String, _ text: String = "hello", in sub: String? = nil) throws -> URL {
        let dir = sub.map { sourceDir.appendingPathComponent($0) } ?? sourceDir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func setModified(_ url: URL, _ offset: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: Date.now + offset], ofItemAtPath: url.path)
    }

    func testAddingAnEditedOriginalAgainReplacesItsUntouchedCopy() async throws {
        let source = try makeFile("report.txt", "옛 내용")
        try setModified(source, -300)
        var trashed: [String] = []
        let store = ShelfStore(directory: shelfDir, keepCopies: { true }, trash: {
            trashed.append(try String(contentsOf: $0, encoding: .utf8)); try FileManager.default.removeItem(at: $0)
        })
        XCTAssertEqual(try store.add(urls: [source]), 1)
        XCTAssertEqual(try store.add(urls: [source]), 0, "그대로인 파일은 다시 담지 않는다")
        for (text, offset) in [("새 내용", -200.0), ("더 새 내용", -100.0)] {
            try Data(text.utf8).write(to: source)
            try setModified(source, offset)
            let added = offset == -200 ? try store.add(urls: [source, source]) : try await store.addAsync(urls: [source, source])
            XCTAssertEqual(added, 1)
            XCTAssertEqual(store.items.count, 1)
            XCTAssertEqual(try String(contentsOf: XCTUnwrap(store.items[0].copyURL), encoding: .utf8), text)
        }
        XCTAssertEqual(trashed, ["옛 내용", "새 내용"])
        // 선반에서 고친 복사본은 원본이 더 새것이어도 버리지 않는다.
        let edited = try XCTUnwrap(store.items[0].copyURL)
        try Data("선반에서 고침".utf8).write(to: edited)
        try setModified(edited, 60)
        XCTAssertEqual(try store.add(urls: [source]), 0)
        try setModified(source, 120)
        XCTAssertEqual(try store.add(urls: [source]), 1)
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(try String(contentsOf: edited, encoding: .utf8), "선반에서 고침")
        XCTAssertEqual(trashed.count, 2)
    }

    /// 사라진 복사본의 이름을 다른 새 복사본이 이어받아도 새 파일을 버리지 않는다.
    func testReaddingFilesWhoseCopiesVanishedKeepsEveryNewCopy() async throws {
        let x = try makeFile("a.txt", "x", in: "x"), y = try makeFile("a.txt", "y", in: "y"), z = try makeFile("a.txt", "z", in: "z")
        let store = ShelfStore(directory: shelfDir, keepCopies: { true }, trash: { XCTFail("버림 \($0.lastPathComponent)") })
        try store.add(urls: [x, y])
        for batch in [[y, x], [z, x, y]] {
            for item in store.items { try FileManager.default.removeItem(at: XCTUnwrap(item.copyURL)) }
            let added = batch.count == 2 ? try store.add(urls: batch) : try await store.addAsync(urls: batch)
            XCTAssertEqual(added, batch.count)
            XCTAssertEqual(store.items.count, batch.count)
            for item in store.items {
                guard case .file(let source) = item.content else { return XCTFail() }
                XCTAssertEqual(try String(contentsOf: XCTUnwrap(item.copyURL), encoding: .utf8), try String(contentsOf: source, encoding: .utf8))
            }
        }
    }

    func testReaddingAnEditedFolderKeepsBothCopies() throws {
        let inner = try makeFile("a.txt", "옛", in: "folder"), folder = inner.deletingLastPathComponent()
        let store = ShelfStore(directory: shelfDir, keepCopies: { true }, trash: { XCTFail("버림 \($0.lastPathComponent)") })
        try store.add(urls: [folder])
        try setModified(folder, 60)
        XCTAssertEqual(try store.add(urls: [folder]), 1)
        XCTAssertEqual(store.items.count, 2)
        XCTAssertFalse(store.items.contains(where: store.isMissing))
    }

    func testAddingTheSameTextTwiceReportsNothingAdded() {
        let store = ShelfStore(directory: shelfDir, keepCopies: { false })
        XCTAssertTrue(store.add(text: "메모"))
        XCTAssertFalse(store.add(text: "메모"))
        XCTAssertEqual(store.items.count, 1)
    }

    func testExplicitFilesAcceptOnlyNamedLocalFilesAndExistingPolicyDeduplicatesThem() throws {
        let report = try makeFile("보고서 1.pdf")
        let figure = try makeFile("figure.png")
        let unrelated = try makeFile("not requested.pdf")
        let link = URL(string: "https://example.invalid/figure.png")!
        var remote = URLComponents(url: figure, resolvingAgainstBaseURL: false)!
        remote.host = "example.invalid"
        let supplied = [report, link, sourceDir, sourceDir.appendingPathComponent("missing.png"), remote.url!, figure, report]
        let inputs = ShelfStore.explicitFiles(in: supplied)
        XCTAssertEqual(inputs, [report, figure, report])
        let store = ShelfStore(directory: shelfDir, keepCopies: { false })
        try store.add(urls: inputs)
        XCTAssertEqual(store.items.map(\.content), [.file(figure), .file(report)])
        XCTAssertTrue(store.items.allSatisfy { $0.copyURL == nil })
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testAttachmentsUseShelfOrderAndCopyModeAndNeverSendAPartialSelection() throws {
        let first = try makeFile("first.pdf")
        let second = try makeFile("second.png")
        let unselected = try makeFile("omit.txt")
        let store = ShelfStore(directory: shelfDir, keepCopies: { true })
        try store.add(urls: [first, unselected, second])
        store.add(text: "memo")
        let files = store.items.filter { $0.content == .file(first) || $0.content == .file(second) }
        let ids = Set(files.map(\.id))
        XCTAssertEqual(store.attachmentURLs(for: ids), files.compactMap(\.copyURL))
        XCTAssertNil(store.attachmentURLs(for: []))
        XCTAssertNil(store.attachmentURLs(for: ids.union([UUID()])))
        XCTAssertNil(store.attachmentURLs(for: ids.union([store.items[0].id])))
        try FileManager.default.removeItem(at: XCTUnwrap(files.first?.copyURL))
        XCTAssertNil(store.attachmentURLs(for: ids))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func testDamagedIndexIsPreservedUntilItCanBeReadAgain() throws {
        let file = try makeFile("source.txt")
        let index = shelfDir.appendingPathComponent("shelf.json")
        try FileManager.default.createDirectory(at: shelfDir, withIntermediateDirectories: true)
        let damaged = Data("{incomplete".utf8)
        try damaged.write(to: index)
        let store = ShelfStore(directory: shelfDir, keepCopies: { true }, retentionHours: { 1 },
                               trash: { _ in XCTFail("손상된 목록을 읽은 채로 휴지통 처리를 하면 안 된다") })
        XCTAssertEqual(store.indexError, .read)
        store.add(text: "ignored")
        XCTAssertThrowsError(try store.add(urls: [file]))
        XCTAssertThrowsError(try store.remove(UUID()))
        XCTAssertEqual(store.sweepExpired(now: .distantFuture), 0)
        store.retryIndex()
        XCTAssertEqual(store.indexError, .read)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(try Data(contentsOf: index), damaged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shelfDir.appendingPathComponent("Files").path))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "hello")

        let existing = ShelfItem(content: .text("restored"))
        try JSONEncoder().encode([existing]).write(to: index)
        store.retryIndex()
        XCTAssertNil(store.indexError)
        XCTAssertEqual(store.items, [existing])
        store.add(text: "new")
        XCTAssertEqual(try JSONDecoder().decode([ShelfItem].self, from: Data(contentsOf: index)).map(\.content),
                       [.text("new"), existing.content])
    }

    func testUnreadableIndexBlocksMutationsUntilAccessReturns() throws {
        let file = try makeFile("source.txt")
        let first = ShelfStore(directory: shelfDir, keepCopies: { false })
        XCTAssertNil(first.indexError, "아직 목록이 없는 새 선반은 정상이다")
        try first.add(urls: [file])
        let index = shelfDir.appendingPathComponent("shelf.json")
        let original = try Data(contentsOf: index)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: index.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path) }
        let blocked = ShelfStore(directory: shelfDir, keepCopies: { false })
        XCTAssertEqual(blocked.indexError, .read)
        blocked.add(text: "blocked")
        XCTAssertTrue(blocked.items.isEmpty)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
        XCTAssertEqual(try Data(contentsOf: index), original)
        blocked.add(text: "after recovery")
        XCTAssertNil(blocked.indexError)
        XCTAssertEqual(blocked.items.map(\.content), [.text("after recovery"), .file(file)])
    }

    func testIndexDamagedAfterStartupStopsRemovalAndRetentionBeforeTrash() throws {
        let original = try makeFile("source.txt")
        let store = ShelfStore(directory: shelfDir, keepCopies: { true }, retentionHours: { 1 },
                               trash: { _ in XCTFail("목록이 손상된 동안 복사본을 옮기면 안 된다") })
        try store.add(urls: [original])
        let saved = try XCTUnwrap(store.items.first)
        let copy = try XCTUnwrap(saved.copyURL)
        let index = shelfDir.appendingPathComponent("shelf.json")
        let damaged = Data("{truncated".utf8)
        try damaged.write(to: index)
        XCTAssertEqual(store.sweepExpired(now: .distantFuture), 0)
        XCTAssertEqual(store.indexError, .read)
        XCTAssertThrowsError(try store.remove(saved.id))
        store.add(text: "ignored")
        XCTAssertEqual(try Data(contentsOf: index), damaged)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "hello")
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "hello")
    }

    func testFailedSaveCanBeRetriedWithoutDroppingInMemoryItems() throws {
        let store = ShelfStore(directory: shelfDir, keepCopies: { false })
        store.add(text: "first")
        let index = shelfDir.appendingPathComponent("shelf.json")
        let first = try Data(contentsOf: index)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shelfDir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shelfDir.path) }
        store.add(text: "second")
        XCTAssertEqual(store.indexError, .write)
        XCTAssertEqual(try Data(contentsOf: index), first)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shelfDir.path)
        store.retryIndex()
        XCTAssertNil(store.indexError)
        XCTAssertEqual(ShelfStore(directory: shelfDir, keepCopies: { false }).items.map(\.content),
                       [.text("second"), .text("first")])
    }

    func testAddFileReference() throws {
        let file = try makeFile("a.txt")
        let store = ShelfStore(directory: shelfDir, keepCopies: { false })
        try store.add(urls: [file, URL(string: "https://example.com/x")!])
        store.add(text: "메모")
        XCTAssertEqual(store.items.count, 3)
        // 새 항목이 앞에 온다.
        XCTAssertEqual(store.items.map(\.content), [.text("메모"), .link(URL(string: "https://example.com/x")!), .file(file)])
        let fileItem = store.items[2]
        XCTAssertNil(fileItem.copyURL)
        XCTAssertEqual(store.resolvedURL(fileItem), file)
        XCTAssertFalse(store.isMissing(fileItem))
        // 같은 파일을 다시 넣어도 두 번 들어가지 않는다.
        try store.add(urls: [file])
        XCTAssertEqual(store.items.count, 3)
    }

    func testMissingWhenOriginalDeleted() throws {
        let file = try makeFile("gone.txt")
        let store = ShelfStore(directory: shelfDir, keepCopies: { false })
        try store.add(urls: [file])
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(store.isMissing(store.items[0]))
    }

    func testAddReportsHowManyWereNew() async throws {
        let file = try makeFile("a.txt", "a"), other = try makeFile("b.txt", "b")
        for copies in [false, true] {
            let store = ShelfStore(directory: shelfDir.appendingPathComponent(copies ? "c" : "r"), keepCopies: { copies })
            XCTAssertEqual(try store.add(urls: [file]), 1)
            let again = try await store.addAsync(urls: [file])
            XCTAssertEqual(again, 0)
            let mixed = try await store.addAsync(urls: [file, other])
            XCTAssertEqual(mixed, 1)
        }
    }

    func testKeepCopyCopiesFile() throws {
        let file = try makeFile("copy me.txt", "원본")
        let store = ShelfStore(directory: shelfDir, keepCopies: { true })
        try store.add(urls: [file])
        let item = store.items[0]
        let copy = try XCTUnwrap(item.copyURL)
        XCTAssertNotEqual(copy.standardizedFileURL, file.standardizedFileURL)
        XCTAssertTrue(copy.path.hasPrefix(shelfDir.path))
        XCTAssertEqual(copy.lastPathComponent, "copy me.txt")
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "원본")
        XCTAssertEqual(store.resolvedURL(item), copy)
        // 원본이 없어져도 복사본이 있으면 없음이 아니다.
        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(store.isMissing(item))
        // 같은 이름의 다른 파일은 덮어쓰지 않고 -2 를 붙인다.
        let other = try makeFile("copy me.txt", "두 번째", in: "other")
        try store.add(urls: [other])
        XCTAssertEqual(store.items[0].copyURL?.lastPathComponent, "copy me-2.txt")
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "원본")
        // 폴더도 통째로 복사하고, NFD 로 들어온 한글 이름은 NFC 로 남긴다.
        let folder = sourceDir.appendingPathComponent("사진 폴더".decomposedStringWithCanonicalMapping)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("in.txt"))
        try store.add(urls: [folder])
        let folderCopy = try XCTUnwrap(store.items[0].copyURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderCopy.appendingPathComponent("in.txt").path))
        let names = try FileManager.default.contentsOfDirectory(atPath: shelfDir.appendingPathComponent("Files").path)
        XCTAssertTrue(names.contains { Array($0.unicodeScalars) == Array("사진 폴더".precomposedStringWithCanonicalMapping.unicodeScalars) })
    }

    func testKeepCopyRefusesFolderThatContainsTheShelfItself() throws {
        // 선반 폴더의 조상(`/`·홈·Application Support …)이나 선반 폴더 자체를 복사하면 자기 안으로 끝없이 복사한다.
        let file = try makeFile("ok.txt")
        let store = ShelfStore(directory: shelfDir, keepCopies: { true })
        try FileManager.default.createDirectory(at: shelfDir, withIntermediateDirectories: true)
        for bad in [root!, shelfDir, URL(filePath: "/")] {
            XCTAssertThrowsError(try store.add(urls: [bad, file]), bad.path) {
                XCTAssertEqual(($0 as? POSIXError)?.code, .EINVAL, "복사를 시도하기 전에 거른다: \(bad.path)")
            }
        }
        XCTAssertEqual(store.items.map(\.content), [.file(file.standardizedFileURL)], "나머지 파일은 들어간다")
        let names = try FileManager.default.contentsOfDirectory(atPath: shelfDir.appendingPathComponent("Files").path)
        XCTAssertEqual(names, ["ok.txt"])
    }

    func testFileAlreadyInsideCopiesIsOwnedNotCopiedAgain() async throws {
        let source = try makeFile("photo.jpg")
        let trashDir = root.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        let store = ShelfStore(directory: shelfDir, keepCopies: { true },
                               trash: { try FileManager.default.moveItem(at: $0, to: trashDir.appendingPathComponent($0.lastPathComponent)) })
        try store.add(urls: [source])
        let copy = try XCTUnwrap(store.items.first?.copyURL)
        let files = copy.deletingLastPathComponent()
        let output = files.appendingPathComponent("photo-optimized.jpg")
        let dropped = files.appendingPathComponent("photo-optimized-2.jpg")
        try Data("small".utf8).write(to: output)
        try Data("small".utf8).write(to: dropped)

        try store.add(urls: [output, copy]) // copy 는 이미 첫 항목의 것이다.
        try await store.addAsync(urls: [dropped, copy])
        XCTAssertEqual(store.items.compactMap(\.copyURL?.lastPathComponent),
                       ["photo-optimized-2.jpg", "photo-optimized.jpg", "photo.jpg"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.path).count, 3)

        for item in store.items { try store.remove(item.id) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRemoveCopyGoesToTrash() throws {
        let file = try makeFile("trash me.txt")
        // 실제 ~/.Trash 에 남기지 않도록 임시 폴더를 휴지통으로 쓴다.
        let fakeTrash = root.appendingPathComponent("FakeTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        let store = ShelfStore(directory: shelfDir, keepCopies: { true }, trash: {
            try FileManager.default.moveItem(at: $0, to: fakeTrash.appendingPathComponent($0.lastPathComponent))
        })
        try store.add(urls: [file])
        let copy = try XCTUnwrap(store.items[0].copyURL)
        try store.remove(store.items[0].id)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrash.appendingPathComponent("trash me.txt").path), "휴지통으로 갔다")
        // 원본은 건드리지 않는다.
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testRemoveNeverTouchesCopyURLOutsideCopiesDirectory() throws {
        let source = try makeFile("src.txt")
        let outside = try makeFile("outside.txt", "남의 파일")
        let sibling = try makeFile("sibling.txt", "Files- 로 시작하는 다른 폴더", in: "Files-other")
        // 선반 폴더 밖에서 `Files/../` 로 빠져나가는 경로.
        let escaping = shelfDir.appendingPathComponent("Files/../escape.txt")
        try FileManager.default.createDirectory(at: shelfDir.appendingPathComponent("Files"), withIntermediateDirectories: true)
        try Data("탈출".utf8).write(to: shelfDir.appendingPathComponent("escape.txt"))
        let items = [outside, sibling, escaping].map { ShelfItem(content: .file(source), copyURL: $0) }
        try JSONEncoder().encode(items).write(to: shelfDir.appendingPathComponent("shelf.json"))

        let store = ShelfStore(directory: shelfDir, keepCopies: { false })
        XCTAssertEqual(store.items.count, 3)
        for item in items { try store.remove(item.id) }
        // 항목은 빠지지만 복사본 폴더 밖 파일은 그대로다.
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shelfDir.appendingPathComponent("escape.txt").path))
    }

    func testPersistsAcrossInstances() throws {
        let file = try makeFile("keep.txt")
        let first = ShelfStore(directory: shelfDir, keepCopies: { false })
        try first.add(urls: [file])
        first.add(text: "두 번째")
        XCTAssertTrue(FileManager.default.fileExists(atPath: shelfDir.appendingPathComponent("shelf.json").path))
        let second = ShelfStore(directory: shelfDir, keepCopies: { false })
        XCTAssertEqual(second.items, first.items)
        try second.remove(second.items[0].id)
        XCTAssertEqual(ShelfStore(directory: shelfDir, keepCopies: { false }).items.map(\.content), [.file(file)])
    }
}

/// 선반 복사본 만료 정리(Task 30).
@MainActor
final class ShelfExpiryTests: XCTestCase {
    private var root: URL!
    private var shelfDir: URL { root.appendingPathComponent("Shelf") }
    private var fakeTrash: URL { root.appendingPathComponent("FakeTrash", isDirectory: true) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfT30-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    /// 실제 ~/.Trash 대신 임시 폴더로 옮긴다.
    private func store(copies: Bool, hours: Int?) -> ShelfStore {
        ShelfStore(directory: shelfDir, keepCopies: { copies }, retentionHours: { hours }, trash: { [fakeTrash] in
            try FileManager.default.moveItem(at: $0, to: fakeTrash.appendingPathComponent($0.lastPathComponent))
        })
    }

    func testExpiryRuleOnlyCopiesPastRetention() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let old = now.addingTimeInterval(-25 * 3600)
        let copy = ShelfItem(content: .file(URL(filePath: "/x/a.txt")), added: old, copyURL: URL(filePath: "/s/Files/a.txt"))
        let young = ShelfItem(content: .file(URL(filePath: "/x/b.txt")), added: now.addingTimeInterval(-3600),
                              copyURL: URL(filePath: "/s/Files/b.txt"))
        let reference = ShelfItem(content: .file(URL(filePath: "/x/c.txt")), added: old)
        let text = ShelfItem(content: .text("메모"), added: old)
        let link = ShelfItem(content: .link(URL(string: "https://example.com")!), added: old)
        let future = ShelfItem(content: .file(URL(filePath: "/x/d.txt")), added: now.addingTimeInterval(3600),
                               copyURL: URL(filePath: "/s/Files/d.txt")) // 시계가 뒤로 간 경우.
        let items = [copy, young, reference, text, link, future]
        XCTAssertEqual(ShelfStore.expired(items, now: now, hours: 24), [copy.id])
        XCTAssertEqual(Set(ShelfStore.expired(items, now: now, hours: 1)), [copy.id, young.id], "딱 1시간이면 지난 것")
        // 꺼짐(nil)·0 이하는 아무것도 지우지 않는다.
        for hours in [nil, 0, -5] as [Int?] { XCTAssertEqual(ShelfStore.expired(items, now: now, hours: hours), [], "\(String(describing: hours))") }
    }

    func testSweepTrashesOldCopiesOnlyAndKeepsOriginals() throws {
        let original = try file("원본.txt")
        let referenced = try file("참조.txt")
        let copying = store(copies: true, hours: 24)
        try copying.add(urls: [original])
        let copy = try XCTUnwrap(copying.items[0].copyURL)
        // 경로 모드로 넣은 항목(같은 선반 파일을 다시 열어 복사 끄기).
        let referencing = store(copies: false, hours: 24)
        try referencing.add(urls: [referenced])
        referencing.add(text: "메모")
        XCTAssertEqual(referencing.items.count, 3)

        XCTAssertEqual(referencing.sweepExpired(now: Date().addingTimeInterval(3600)), 0, "아직 하루가 안 됐다")
        XCTAssertEqual(referencing.sweepExpired(now: Date().addingTimeInterval(25 * 3600)), 1)
        XCTAssertEqual(referencing.items.map(\.content), [.text("메모"), .file(referenced.standardizedFileURL)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrash.appendingPathComponent("원본.txt").path), "복사본은 휴지통으로")
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path), "원본은 그대로")
        XCTAssertTrue(FileManager.default.fileExists(atPath: referenced.path), "참조한 원본은 그대로")
        // 꺼져 있으면(기본) 아무리 오래돼도 남는다.
        try store(copies: true, hours: nil).add(urls: [try file("또.txt")])
        XCTAssertEqual(store(copies: true, hours: nil).sweepExpired(now: Date().addingTimeInterval(1e7)), 0)
    }

    func testSweepKeepsItemWhenTrashFails() throws {
        let original = try file("못버림.txt")
        let failing = ShelfStore(directory: shelfDir, keepCopies: { true }, retentionHours: { 1 },
                                 trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        try failing.add(urls: [original])
        XCTAssertEqual(failing.sweepExpired(now: Date().addingTimeInterval(7200)), 0)
        XCTAssertEqual(failing.items.count, 1, "휴지통으로 못 보내면 항목을 남긴다(다음 정리 때 다시)")
    }

    /// 정리가 못 옮긴 개수도 센다(위젯이 로그로 남긴다).
    func testSweepCountsTrashFailures() throws {
        let failing = ShelfStore(directory: shelfDir, keepCopies: { true }, retentionHours: { 1 },
                                 trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        try failing.add(urls: [try file("하나.txt"), try file("둘.txt")])
        let counts = failing.sweepExpiredCounts(now: Date().addingTimeInterval(7200))
        XCTAssertEqual(counts.removed, 0)
        XCTAssertEqual(counts.failed, 2)
    }

    /// 경로 중간에 링크가 있어 복사본 폴더 밖을 가리키는 `copyURL`(손상된 shelf.json)은 휴지통으로 보내지 않는다.
    /// 마지막 구성 요소가 링크인 복사본은 링크 자체가 복사본 폴더 안이라 휴지통으로 간다.
    func testSweepNeverTrashesThroughSymlinkInsideCopiesDirectory() throws {
        let outsideDir = root.appendingPathComponent("남의 폴더", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let victim = outsideDir.appendingPathComponent("원본.txt")
        try Data("지키기".utf8).write(to: victim)
        let files = shelfDir.appendingPathComponent("Files", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: files.appendingPathComponent("링크"), withDestinationURL: outsideDir)
        try FileManager.default.createSymbolicLink(at: files.appendingPathComponent("복사된 링크"), withDestinationURL: victim)
        let old = Date().addingTimeInterval(-7200)
        let through = ShelfItem(content: .file(victim), added: old, copyURL: files.appendingPathComponent("링크/원본.txt"))
        let linkCopy = ShelfItem(content: .file(victim), added: old, copyURL: files.appendingPathComponent("복사된 링크"))
        try JSONEncoder().encode([through, linkCopy]).write(to: shelfDir.appendingPathComponent("shelf.json"))

        let s = store(copies: true, hours: 1)
        XCTAssertEqual(s.sweepExpiredCounts(), ShelfStore.SweepCounts(removed: 2, failed: 0))
        XCTAssertTrue(s.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: victim.path), "링크 너머 원본은 그대로")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fakeTrash.appendingPathComponent("원본.txt").path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(
            atPath: fakeTrash.appendingPathComponent("복사된 링크").path), "복사된 링크는 링크로 휴지통에")
    }
}
