import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import AchirdCore

@MainActor
final class ShelfDropTests: XCTestCase {
    private var root: URL!
    private var shelfDir: URL { root.appendingPathComponent("Shelf") }
    private var fakeTrash: URL { root.appendingPathComponent("FakeTrash", isDirectory: true) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfDropTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeStore(keepCopies: Bool = false, name: String = "Shelf") -> ShelfStore {
        ShelfStore(directory: root.appendingPathComponent(name), keepCopies: { keepCopies }, trash: { [fakeTrash] url in
            try FileManager.default.moveItem(at: url, to: fakeTrash.appendingPathComponent(url.lastPathComponent))
        })
    }

    func testPrefersFilePromisesPreservesURLAndHandlesImagePromises() {
        let localFile = URL(fileURLWithPath: "/tmp/example.png")
        let webURL = URL(string: "https://example.com/cat.png")!

        XCTAssertFalse(ShelfDrop.prefersFilePromises(urls: [localFile], promiseFileTypes: [[UTType.png.identifier]]))
        XCTAssertFalse(ShelfDrop.prefersFilePromises(urls: [webURL], promiseFileTypes: [[UTType.internetLocation.identifier]]))
        XCTAssertFalse(ShelfDrop.prefersFilePromises(urls: [webURL], promiseFileTypes: []))
        XCTAssertTrue(ShelfDrop.prefersFilePromises(urls: [webURL], promiseFileTypes: [[UTType.png.identifier]]))
        XCTAssertTrue(ShelfDrop.prefersFilePromises(urls: [], promiseFileTypes: [[UTType.jpeg.identifier]]))
        XCTAssertTrue(ShelfDrop.prefersFilePromises(urls: [], promiseFileTypes: [[UTType.internetLocation.identifier]]))
    }

    func testAdoptPromisedFileResolvesCollisionsNormalizesNFCAndOwnsCopy() throws {
        let store = makeStore(keepCopies: false)
        let staging1 = try store.makePromiseStagingDirectory()
        let staging2 = try store.makePromiseStagingDirectory()
        let nfdName = "사진.png".decomposedStringWithCanonicalMapping
        let first = staging1.appendingPathComponent(nfdName)
        let second = staging2.appendingPathComponent(nfdName)
        try Data("one".utf8).write(to: first)
        try Data("two".utf8).write(to: second)

        let adopted1 = try store.adoptPromisedFile(at: first)
        let adopted2 = try store.adoptPromisedFile(at: second)
        try store.add(urls: [adopted1, adopted2])

        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.items.compactMap(\.copyURL?.lastPathComponent), ["사진-2.png", "사진.png"])
        let expectedNFC = Array("사진.png".precomposedStringWithCanonicalMapping.unicodeScalars)
        XCTAssertEqual(Array(adopted1.lastPathComponent.unicodeScalars), expectedNFC)

        for item in store.items { try store.remove(item.id) }
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrash.appendingPathComponent("사진.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrash.appendingPathComponent("사진-2.png").path))
    }

    func testReceivePromisesEndToEndSuccessFailureAndCancellation() async throws {
        let store = makeStore(keepCopies: false)

        // 같은 이름으로 두 개의 약속 파일을 백그라운드 큐에서 동시에 수신한다.
        let successReceivers = [
            StubPromiseReceiver(fileName: "dropped.txt", outcome: .write(Data("first".utf8))),
            StubPromiseReceiver(fileName: "dropped.txt", outcome: .write(Data("second".utf8))),
        ]
        let successOutcome = await runPromises(receivers: successReceivers, into: store)
        XCTAssertEqual(successOutcome, ShelfDrop.PromiseOutcome(added: 2, failed: 0, cancelled: 0))
        XCTAssertEqual(Set(store.items.compactMap(\.copyURL?.lastPathComponent)), ["dropped.txt", "dropped-2.txt"])
        XCTAssertTrue(successReceivers.allSatisfy { !$0.ranOnMainThread }, "약속 수신은 메인 스레드를 막지 않는다")

        // 실패와 취소는 선반에 항목을 남기지 않고 임시 폴더를 정리한다.
        let failStore = makeStore(keepCopies: false, name: "ShelfFail")
        let failOutcome = await runPromises(
            receivers: [StubPromiseReceiver(fileName: "bad.txt", outcome: .fail(POSIXError(.EIO)))],
            into: failStore
        )
        XCTAssertEqual(failOutcome, ShelfDrop.PromiseOutcome(added: 0, failed: 1, cancelled: 0))
        XCTAssertTrue(failStore.items.isEmpty)

        let cancelStore = makeStore(keepCopies: false, name: "ShelfCancel")
        let cancelOutcome = await runPromises(
            receivers: [StubPromiseReceiver(fileName: "cancel.txt", outcome: .fail(CocoaError(.userCancelled)))],
            into: cancelStore
        )
        XCTAssertEqual(cancelOutcome, ShelfDrop.PromiseOutcome(added: 0, failed: 0, cancelled: 1))
        XCTAssertTrue(cancelStore.items.isEmpty)

        for folder in ["Shelf", "ShelfFail", "ShelfCancel"] {
            let promisesRoot = root.appendingPathComponent(folder).appendingPathComponent(".promises")
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: promisesRoot.path)) ?? []
            XCTAssertTrue(leftovers.isEmpty, "완료된 약속의 임시 폴더가 남으면 안 된다(\(folder))")
        }
    }

    func testClipboardShelfPayloadClassifiesTypesAndRespectsIgnoredBundles() throws {
        let existing = root.appendingPathComponent("note.txt")
        let missing = root.appendingPathComponent("missing.txt")
        try Data("ok".utf8).write(to: existing)

        let ignored: Set<String> = ["com.1password.1password"]
        let now = Date()

        let plain = ClipboardItem(content: .text("안녕하세요"), date: now, sourceBundleID: "com.apple.Notes")
        XCTAssertEqual(ClipboardShelfPayload.make(from: plain, ignoredBundleIDs: ignored), .text("안녕하세요"))

        let blank = ClipboardItem(content: .text("   \n\t "), date: now)
        XCTAssertNil(ClipboardShelfPayload.make(from: blank, ignoredBundleIDs: ignored))

        let link = ClipboardItem(content: .text(" https://example.com/docs?a=1 "), date: now)
        XCTAssertEqual(
            ClipboardShelfPayload.make(from: link, ignoredBundleIDs: ignored),
            .link(URL(string: "https://example.com/docs?a=1")!)
        )

        let files = ClipboardItem(content: .files([existing, missing]), date: now)
        XCTAssertEqual(ClipboardShelfPayload.make(from: files, ignoredBundleIDs: ignored), .files([existing]))

        let onlyMissing = ClipboardItem(content: .files([missing]), date: now)
        XCTAssertNil(ClipboardShelfPayload.make(from: onlyMissing, ignoredBundleIDs: ignored))

        let image = ClipboardItem(content: .image(png: Data([0x89, 0x50, 0x4E, 0x47])), date: now)
        XCTAssertEqual(
            ClipboardShelfPayload.make(from: image, ignoredBundleIDs: ignored),
            .image(Data([0x89, 0x50, 0x4E, 0x47]))
        )

        let emptyImage = ClipboardItem(content: .image(png: Data()), date: now)
        XCTAssertNil(ClipboardShelfPayload.make(from: emptyImage, ignoredBundleIDs: ignored))

        // 비밀번호 관리자 출처(대소문자 무관)는 어떤 종류든 선반에 담지 않는다.
        for content in [
            ClipboardContent.text("secret-pass"),
            .text("https://vault.example.com"),
            .files([existing]),
            .image(png: Data([1, 2, 3])),
        ] {
            let secret = ClipboardItem(content: content, date: now, sourceBundleID: "COM.1PASSWORD.1PASSWORD")
            XCTAssertNil(ClipboardShelfPayload.make(from: secret, ignoredBundleIDs: ignored))
        }
    }

    func testAddImageDataStoresPNGAndRespectsDamagedIndex() async throws {
        let store = makeStore(keepCopies: false)
        let first = try await store.addImageData(Data("png1".utf8))
        let second = try await store.addImageData(Data("png2".utf8))
        XCTAssertEqual(first.lastPathComponent, "클립보드 이미지.png")
        XCTAssertEqual(second.lastPathComponent, "클립보드 이미지-2.png")
        XCTAssertEqual(store.items.compactMap(\.copyURL?.lastPathComponent), ["클립보드 이미지-2.png", "클립보드 이미지.png"])

        // 손상된 shelf.json 일 때는 새 이미지 파일을 쓰지 않는다.
        let brokenDir = root.appendingPathComponent("BrokenShelf")
        try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)
        try Data("{broken".utf8).write(to: brokenDir.appendingPathComponent("shelf.json"))
        let broken = ShelfStore(directory: brokenDir, keepCopies: { false })
        do {
            _ = try await broken.addImageData(Data("png".utf8))
            XCTFail("손상된 선반에는 이미지를 저장하면 안 된다")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: brokenDir.appendingPathComponent("Files").path))
        }
    }

    private func runPromises(receivers: [StubPromiseReceiver], into store: ShelfStore) async -> ShelfDrop.PromiseOutcome {
        await withCheckedContinuation { continuation in
            ShelfDrop.receivePromises(receivers, into: store) { outcome in
                continuation.resume(returning: outcome)
            }
        }
    }
}

private final class StubPromiseReceiver: FilePromiseReceiving, @unchecked Sendable {
    enum Outcome: @unchecked Sendable {
        case write(Data)
        case fail(Error)
    }

    let fileTypes: [String]
    let fileNames: [String]
    let outcome: Outcome
    private(set) var ranOnMainThread = true

    init(fileName: String, fileType: String = UTType.plainText.identifier, outcome: Outcome) {
        self.fileTypes = [fileType]
        self.fileNames = [fileName]
        self.outcome = outcome
    }

    func receivePromisedFiles(
        atDestination destinationDir: URL,
        options: [AnyHashable: Any],
        operationQueue: OperationQueue,
        reader: @escaping (URL, (any Error)?) -> Void
    ) {
        let name = fileNames[0]
        let outcome = outcome
        nonisolated(unsafe) let callback = reader
        operationQueue.addOperation {
            self.ranOnMainThread = Thread.isMainThread
            let dest = destinationDir.appendingPathComponent(name)
            switch outcome {
            case .write(let data):
                do {
                    try data.write(to: dest)
                    callback(dest, nil)
                } catch {
                    callback(dest, error)
                }
            case .fail(let error):
                callback(dest, error)
            }
        }
    }
}
