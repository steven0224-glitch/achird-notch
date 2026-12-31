import XCTest
@testable import AchirdCore

// 모든 스캔·삭제는 이 시험이 만든 임시 폴더 안에서만 한다. 실제 사용자 폴더는 스캔하지 않는다.
// 휴지통 시험은 실제 휴지통 대신 임시 폴더 안의 가짜 휴지통(`fakeTrash`)으로 보내고, 되돌려 놓는다.
final class StorageTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("StorageTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func write(_ url: URL, megabytes: Int) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: megabytes * 1_000_000)
        data.withUnsafeMutableBytes { buf in for i in stride(from: 0, to: buf.count, by: 4096) { buf[i] = 1 } }
        try data.write(to: url)
    }

    private func scan(_ dir: URL, depth: Int = 1) -> [ScannedItem] {
        StorageScanner.scan(root: dir, depth: depth, isCancelled: { false })
    }

    // MARK: 스캔

    func testScanSumsChildren() throws {
        try write(root.appendingPathComponent("a/one.bin"), megabytes: 2)
        try write(root.appendingPathComponent("a/sub/two.bin"), megabytes: 1)
        try write(root.appendingPathComponent("b.bin"), megabytes: 1)
        let items = scan(root)
        XCTAssertEqual(items.map { $0.url.lastPathComponent }, ["a", "b.bin"], "큰 것이 먼저")
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertFalse(items[1].isDirectory)
        XCTAssertGreaterThanOrEqual(items[0].allocatedSize, 3_000_000)
        XCTAssertLessThan(items[0].allocatedSize, 3_500_000)
        XCTAssertGreaterThanOrEqual(items[1].allocatedSize, 1_000_000)
        XCTAssertEqual(items[0].id, items[0].url.path)
    }

    func testDepthTwoListsGrandchildren() throws {
        try write(root.appendingPathComponent("a/one.bin"), megabytes: 2)
        try write(root.appendingPathComponent("a/two.bin"), megabytes: 1)
        try write(root.appendingPathComponent("b.bin"), megabytes: 1)
        let names = scan(root, depth: 2).map { $0.url.lastPathComponent }
        XCTAssertEqual(names.first, "one.bin")
        XCTAssertEqual(Set(names), ["one.bin", "two.bin", "b.bin"])
    }

    func testHardLinkCountedOnceAndSymlinkSkipped() throws {
        let dir = root.appendingPathComponent("d")
        try write(dir.appendingPathComponent("x.bin"), megabytes: 2)
        try fm.linkItem(at: dir.appendingPathComponent("x.bin"), to: dir.appendingPathComponent("y.bin"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: dir)
        let items = scan(root)
        XCTAssertEqual(items.map { $0.url.lastPathComponent }, ["d"], "심볼릭 링크는 따라가지도 목록에 넣지도 않는다")
        XCTAssertLessThan(items[0].allocatedSize, 2_500_000)
    }

    func testCancelledScanReturnsNoPartialItem() throws {
        try write(root.appendingPathComponent("a/one.bin"), megabytes: 1)
        try write(root.appendingPathComponent("b/two.bin"), megabytes: 1)
        var calls = 0
        let items = StorageScanner.scan(root: root, isCancelled: { calls += 1; return true })
        XCTAssertTrue(items.isEmpty)
        XCTAssertGreaterThan(calls, 0)
    }

    func testProgressReportsEveryChild() throws {
        try write(root.appendingPathComponent("a.bin"), megabytes: 1)
        try write(root.appendingPathComponent("b.bin"), megabytes: 1)
        var reports: [[Int]] = []
        _ = StorageScanner.scan(root: root, isCancelled: { false }, progress: { reports.append([$0, $1]) })
        XCTAssertEqual(reports, [[1, 2], [2, 2]])
    }

    func testKoreanPath() throws {
        try write(root.appendingPathComponent("정리 대상/파일.bin"), megabytes: 1)
        let items = scan(root)
        XCTAssertEqual(items.count, 1)
        let item = items[0]
        XCTAssertEqual(item.url.lastPathComponent, "정리 대상")
        XCTAssertEqual(DeletionPolicy.revalidate(item), .ok)
        let inner = scan(root.appendingPathComponent("정리 대상"))
        XCTAssertEqual(inner.first?.url.lastPathComponent, "파일.bin")
        XCTAssertEqual(DeletionPolicy.revalidate(inner[0]), .ok)
    }

    // MARK: 다시 확인

    func testRevalidateOkWhenUntouched() throws {
        try write(root.appendingPathComponent("a/one.bin"), megabytes: 1)
        try write(root.appendingPathComponent("b.bin"), megabytes: 1)
        for item in scan(root) { XCTAssertEqual(DeletionPolicy.revalidate(item), .ok) }
    }

    func testRevalidateChangedAfterModify() throws {
        let file = root.appendingPathComponent("b.bin")
        try write(file, megabytes: 1)
        let item = try XCTUnwrap(scan(root).first)
        try write(file, megabytes: 2)
        XCTAssertEqual(DeletionPolicy.revalidate(item), .changed)
    }

    func testRevalidateChangedWhenOnlyTimestampMoves() throws {
        let file = root.appendingPathComponent("b.bin")
        try write(file, megabytes: 1)
        let item = try XCTUnwrap(scan(root).first)
        try fm.setAttributes([.modificationDate: item.modified.addingTimeInterval(60)], ofItemAtPath: file.path)
        XCTAssertEqual(DeletionPolicy.revalidate(item), .changed)
    }

    func testRevalidateChangedWhenFileInsideFolderGrows() throws {
        try write(root.appendingPathComponent("a/one.bin"), megabytes: 1)
        let item = try XCTUnwrap(scan(root).first)
        try write(root.appendingPathComponent("a/one.bin"), megabytes: 3)
        XCTAssertEqual(DeletionPolicy.revalidate(item), .changed)
    }

    func testRevalidateChangedWhenReplacedByAnotherFile() throws {
        let file = root.appendingPathComponent("b.bin")
        try write(file, megabytes: 1)
        let item = try XCTUnwrap(scan(root).first)
        try fm.removeItem(at: file)
        try write(file, megabytes: 1)
        XCTAssertEqual(DeletionPolicy.revalidate(item), .changed, "같은 이름·크기여도 inode 가 다르면 다른 파일")
    }

    func testRevalidateMissing() throws {
        let file = root.appendingPathComponent("b.bin")
        try write(file, megabytes: 1)
        let item = try XCTUnwrap(scan(root).first)
        try fm.removeItem(at: file)
        XCTAssertEqual(DeletionPolicy.revalidate(item), .missing)
    }

    // MARK: 휴지통

    /// 가짜 홈(임시 폴더 안)과 그 안의 스캔 폴더. 삭제 시험은 항상 이 안에서만 한다.
    private func fakeHome() throws -> (home: URL, scanRoot: URL) {
        let home = root.appendingPathComponent("home")
        let scanRoot = home.appendingPathComponent("Scan")
        try fm.createDirectory(at: scanRoot, withIntermediateDirectories: true)
        return (home, scanRoot)
    }

    /// `DeletionPolicy.moveToTrash` 의 휴지통 자리. 시험 임시 폴더 안이라 `~/.Trash` 에 아무것도 남지 않는다.
    private func fakeTrash(_ url: URL) throws -> URL? {
        let dir = root.appendingPathComponent("fake-trash/\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let moved = dir.appendingPathComponent(url.lastPathComponent)
        try fm.moveItem(at: url, to: moved)
        return moved
    }

    /// 휴지통으로 간 항목은 어떤 단언보다 먼저 `defer` 로 원래 자리에 되돌린다.
    private func restoreFromTrash(_ results: [(ScannedItem, Result<URL, Error>)]) {
        for (item, result) in results {
            guard case .success(let trashed) = result else { continue }
            do { try fm.moveItem(at: trashed, to: item.url) } catch {
                XCTFail("휴지통에서 시험 파일을 되돌리지 못함: \(trashed.path) (\(error))")
            }
        }
    }

    func testMoveToTrashOnlyOk() throws {
        let (home, scanRoot) = try fakeHome()
        let okFile = scanRoot.appendingPathComponent("AchirdTest-ok-\(UUID().uuidString.prefix(8)).bin")
        let changedFile = scanRoot.appendingPathComponent("changed.bin")
        let goneFile = scanRoot.appendingPathComponent("gone.bin")
        try write(okFile, megabytes: 1)
        try write(changedFile, megabytes: 1)
        try write(goneFile, megabytes: 1)
        let items = scan(scanRoot)
        XCTAssertEqual(items.count, 3)
        try write(changedFile, megabytes: 2)
        try fm.removeItem(at: goneFile)

        let results = DeletionPolicy.moveToTrash(items, within: [scanRoot], home: home, trash: fakeTrash)
        defer { restoreFromTrash(results) }
        XCTAssertEqual(results.count, 3)
        for (item, result) in results {
            switch item.url.lastPathComponent {
            case okFile.lastPathComponent:
                guard case .success = result else { XCTFail("ok 항목은 옮겨져야 함: \(result)"); continue }
            case "changed.bin":
                guard case .failure(let error) = result else { XCTFail("변경된 항목은 옮기면 안 됨"); continue }
                XCTAssertEqual(error as? DeletionError, .changed)
            default:
                guard case .failure(let error) = result else { XCTFail("없는 항목"); continue }
                XCTAssertEqual(error as? DeletionError, .missing)
            }
        }
        XCTAssertFalse(fm.fileExists(atPath: okFile.path), "ok 항목은 원래 자리에서 사라짐")
        XCTAssertTrue(fm.fileExists(atPath: changedFile.path), "변경된 항목은 그대로 남음")
        let summary = DeletionPolicy.summarize(results)
        XCTAssertEqual(summary.moved, 1)
        XCTAssertEqual(summary.skippedChanged, 1)
        XCTAssertEqual(summary.skippedMissing, 1)
        XCTAssertEqual(summary.skippedProtected, 0)
        XCTAssertGreaterThanOrEqual(summary.movedBytes, 1_000_000)
    }

    func testDuplicateIDsTrashedOnce() throws {
        let (home, scanRoot) = try fakeHome()
        try write(scanRoot.appendingPathComponent("AchirdTest-dup-\(UUID().uuidString.prefix(8)).bin"), megabytes: 1)
        let item = try XCTUnwrap(scan(scanRoot).first)
        let results = DeletionPolicy.moveToTrash([item, item], within: [scanRoot], home: home, trash: fakeTrash)
        defer { restoreFromTrash(results) }
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(DeletionPolicy.summarize(results).moved, 1)
    }

    // MARK: 범위·보호 경로

    private func fakeItem(_ url: URL, isDirectory: Bool = true) -> ScannedItem {
        ScannedItem(id: url.path, url: url, allocatedSize: 0, inode: 0, modified: .distantPast, isDirectory: isDirectory)
    }

    func testItemOutsideScanRootsRejected() throws {
        // 같은 홈 안이지만 스캔한 폴더 밖인 항목은 실제로 존재하고 보호 경로도 아니어도 거부된다.
        let (home, scanRoot) = try fakeHome()
        let other = home.appendingPathComponent("Elsewhere/outside.bin")
        try write(other, megabytes: 1)
        try write(scanRoot.appendingPathComponent("inside.bin"), megabytes: 1)
        let outside = try XCTUnwrap(scan(other.deletingLastPathComponent()).first)
        XCTAssertFalse(DeletionPolicy.isProtected(other, home: home), "보호 경로는 아님 — 거부 이유는 범위뿐")
        let results = DeletionPolicy.moveToTrash([outside], within: [scanRoot], home: home, trash: fakeTrash)
        defer { restoreFromTrash(results) }
        guard case .failure(let error) = results[0].1 else { return XCTFail("범위 밖 항목은 옮기면 안 됨") }
        XCTAssertEqual(error as? DeletionError, .outsideScope)
        XCTAssertTrue(fm.fileExists(atPath: other.path))
        XCTAssertEqual(DeletionPolicy.summarize(results).skippedProtected, 1)

        // 스캔 폴더 자체, 이름만 비슷한 형제 폴더, 빈 roots 도 거부. 링크로 범위 안에서 밖을 가리켜도 거부.
        let sibling = home.appendingPathComponent("Scan-other/x.bin")
        try write(sibling, megabytes: 1)
        try fm.createSymbolicLink(at: scanRoot.appendingPathComponent("link.bin"), withDestinationURL: other)
        for item in [fakeItem(scanRoot), fakeItem(sibling, isDirectory: false), fakeItem(scanRoot.appendingPathComponent("link.bin"), isDirectory: false)] {
            XCTAssertEqual(DeletionPolicy.rejection(for: item, within: [scanRoot], home: home), .outsideScope, item.url.path)
        }
        XCTAssertEqual(DeletionPolicy.rejection(for: fakeItem(scanRoot.appendingPathComponent("inside.bin"), isDirectory: false), within: [], home: home), .outsideScope)
        XCTAssertNil(DeletionPolicy.rejection(for: fakeItem(scanRoot.appendingPathComponent("inside.bin"), isDirectory: false), within: [scanRoot], home: home))
        XCTAssertTrue(fm.fileExists(atPath: sibling.path))
    }

    func testProtectedPathRejected() throws {
        // 가짜 홈 폴더로 검사한다. 보호가 뚫려도 임시 폴더만 영향을 받는다.
        let home = root.appendingPathComponent("home")
        try fm.createDirectory(at: home.appendingPathComponent("Library/Caches/com.x"), withIntermediateDirectories: true)
        try write(home.appendingPathComponent("Library/Caches/com.x/c.bin"), megabytes: 1)
        try write(home.appendingPathComponent("Downloads/d.bin"), megabytes: 1)

        let library = home.appendingPathComponent("Library")
        let downloads = home.appendingPathComponent("Downloads")
        let results = DeletionPolicy.moveToTrash([fakeItem(library), fakeItem(home), fakeItem(downloads)], within: [home], home: home, trash: fakeTrash)
        defer { restoreFromTrash(results) }
        XCTAssertEqual(results.count, 3)
        var errors: [DeletionError?] = []
        for (_, result) in results {
            guard case .failure(let error) = result else { return XCTFail("보호 경로는 실패해야 함") }
            errors.append(error as? DeletionError)
        }
        XCTAssertEqual(errors, [.protected, .outsideScope, .protected], "홈 루트는 roots 의 자기 자신이라 범위 밖")
        XCTAssertTrue(fm.fileExists(atPath: library.path))
        XCTAssertTrue(fm.fileExists(atPath: downloads.path))

        // 순수 판정(부작용 없음): 홈 밖은 전부 보호(`/etc`·`/private/etc`·`/Users/Shared`·`/opt` 포함), 홈 루트·표준 폴더·`~/Library` 자체는 보호.
        for path in ["/", "/System", "/System/Library/Foo", "/Library", "/Library/Caches/x", "/Applications", "/Applications/Safari.app", "/usr/bin/true",
                     "/private/etc/hosts", "/etc/hosts", "/private", "/var/db/x", "/private/var/db/x", "/opt/homebrew", "/Users", "/Users/Shared/x", "/Users/someone-else/Documents/x"] {
            XCTAssertTrue(DeletionPolicy.isProtected(URL(filePath: path), home: home), path)
        }
        XCTAssertTrue(DeletionPolicy.isProtected(home, home: home))
        XCTAssertTrue(DeletionPolicy.isProtected(library, home: home))
        XCTAssertTrue(DeletionPolicy.isProtected(URL(filePath: library.path.uppercased()), home: URL(filePath: home.path.uppercased())), "대소문자 무시")
        XCTAssertFalse(DeletionPolicy.isProtected(library.appendingPathComponent("Caches/com.x"), home: home))
        XCTAssertFalse(DeletionPolicy.isProtected(downloads.appendingPathComponent("d.bin"), home: home))
        XCTAssertTrue(DeletionPolicy.isProtected(home.appendingPathComponent(".Trash/old.bin"), home: home), "이미 휴지통 안")
        // 볼륨: 부팅 디스크로 풀리는 별칭·없는 볼륨은 보호(`/Volumes/Macintosh HD` 는 `/` 로 가는 링크).
        for path in ["/Volumes", "/Volumes/Backup", "/Volumes/Backup/old", "/Volumes/Macintosh HD/Users/Shared/x", "/Volumes/Macintosh HD/System/x"] {
            XCTAssertTrue(DeletionPolicy.isProtected(URL(filePath: path), home: home), path)
        }
        // 보호 경로를 가리키는 링크도 풀어서 판정한다.
        try fm.createSymbolicLink(at: downloads.appendingPathComponent("sys"), withDestinationURL: URL(filePath: "/System"))
        XCTAssertTrue(DeletionPolicy.isProtected(downloads.appendingPathComponent("sys"), home: home))
    }

    func testSensitiveLocationsInsideHomeProtected() throws {
        let home = root.appendingPathComponent("home")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let sensitive = [".ssh/id_ed25519", ".ssh", ".gnupg/x", ".config/x", ".zshrc", ".aws/credentials", ".Trash/x",
                         "Library/Keychains/login.keychain-db", "Library/Keychains", "Library/Mail/V10/x", "Library/Messages/chat.db",
                         "Library/Accounts/Accounts4.sqlite", "Library/Cookies/Cookies.binarycookies", "Library/Application Support/MobileSync/Backup/x",
                         "Library/Mobile Documents/com~apple~CloudDocs/x", "Library/CloudStorage/OneDrive-개인/문서/x", "Pictures/Photos Library.photoslibrary",
                         "Pictures/Photos Library.photoslibrary/originals/x", "Documents/Old.PhotosLibrary/x"]
        for rel in sensitive {
            let url = home.appendingPathComponent(rel)
            XCTAssertTrue(DeletionPolicy.isProtected(url, home: home), rel)
            XCTAssertEqual(DeletionPolicy.rejection(for: fakeItem(url), within: [home], home: home), .protected, rel)
        }
        // 일부러 만든 실제 파일도 지워지지 않는다(.ssh 를 스캔 폴더로 줘도).
        try write(home.appendingPathComponent(".ssh/known_hosts"), megabytes: 1)
        let ssh = home.appendingPathComponent(".ssh")
        let item = try XCTUnwrap(scan(ssh).first)
        let results = DeletionPolicy.moveToTrash([item], within: [ssh], home: home, trash: fakeTrash)
        defer { restoreFromTrash(results) }
        guard case .failure(let error) = results[0].1 else { return XCTFail("민감 경로는 옮기면 안 됨") }
        XCTAssertEqual(error as? DeletionError, .protected)
        XCTAssertTrue(fm.fileExists(atPath: item.url.path))
        // 보호가 아닌 이웃은 그대로 허용.
        for rel in ["Library/Caches/com.x", "Library/Application Support/Foo", "Downloads/a.dmg", "Desktop/b.mov", "Projects/x"] {
            XCTAssertFalse(DeletionPolicy.isProtected(home.appendingPathComponent(rel), home: home), rel)
        }
    }

    func testAncestorsOfSensitivePathsProtected() throws {
        // root=~/Library 로 스캔하면 `Application Support`(안에 MobileSync 기기 백업이 있음)를 통째로 체크해 옮길 수 있던 틈.
        let home = root.appendingPathComponent("home")
        let library = home.appendingPathComponent("Library")
        try write(library.appendingPathComponent("Application Support/MobileSync/Backup/x.bin"), megabytes: 1)
        try write(library.appendingPathComponent("Application Support/Foo/y.bin"), megabytes: 1)
        try write(library.appendingPathComponent("Caches/foo/z.bin"), megabytes: 1)
        let items = scan(library)
        XCTAssertEqual(Set(items.map { $0.url.lastPathComponent }), ["Application Support", "Caches"])
        let results = DeletionPolicy.moveToTrash(items, within: [library], home: home, trash: fakeTrash)
        defer { restoreFromTrash(results) }
        for (item, result) in results {
            switch item.url.lastPathComponent {
            case "Application Support":
                guard case .failure(let error) = result else { XCTFail("민감 경로의 조상은 옮기면 안 됨"); continue }
                XCTAssertEqual(error as? DeletionError, .protected)
            default: // Caches 는 `~/Library/Caches` 자체라 허용(안의 항목이 아니라 폴더 통째라도 보호 대상이 아님)
                guard case .success = result else { XCTFail("보호 대상이 아닌 형제: \(result)"); continue }
            }
        }
        XCTAssertTrue(fm.fileExists(atPath: library.appendingPathComponent("Application Support/MobileSync/Backup/x.bin").path))
        for rel in ["Application Support/Foo", "Caches/foo", "Preferences", "Logs"] {
            XCTAssertFalse(DeletionPolicy.isProtected(library.appendingPathComponent(rel), home: home), rel)
        }
        for rel in ["Application Support", "Application Support/MobileSync", "Mail", "Mobile Documents"] {
            XCTAssertTrue(DeletionPolicy.isProtected(library.appendingPathComponent(rel), home: home), rel)
        }
    }

    func testAppDataUnderLibraryIsLocked() throws {
        // root=~/Library 로 스캔하면 앱 데이터 통(Containers·Group Containers·Safari·Calendars)과 주소록·이 앱의 저장소가
        // 체크박스로 보였다. 옮기면 실행 중인 앱이 빈 통을 다시 만들어 '되돌려놓기'가 이름 충돌로 막힌다.
        let home = root.appendingPathComponent("home")
        let library = home.appendingPathComponent("Library")
        for rel in ["Containers/com.apple.Notes/Data/x.bin", "Group Containers/group.com.apple.notes/y.bin", "Safari/History.db",
                    "Calendars/z.bin", "Caches/foo/c.bin"] {
            try write(library.appendingPathComponent(rel), megabytes: 1)
        }
        let items = scan(library)
        XCTAssertEqual(Set(items.map { $0.url.lastPathComponent }), ["Containers", "Group Containers", "Safari", "Calendars", "Caches"])
        let results = DeletionPolicy.moveToTrash(items, within: [library], home: home, trash: fakeTrash)
        defer { restoreFromTrash(results) }
        for (item, result) in results where item.url.lastPathComponent != "Caches" {
            guard case .failure(let error) = result else { XCTFail("잠가야 함: \(item.url.lastPathComponent)"); continue }
            XCTAssertEqual(error as? DeletionError, .protected, item.url.lastPathComponent)
        }
        for rel in ["Containers", "Containers/com.apple.Notes", "Group Containers/group.x", "Safari", "Calendars/x",
                    "Application Support/AddressBook", "Application Support/AddressBook/Sources/x",
                    "Application Support/achird notch", "Application Support/achird notch/Shelf/Files/a",
                    "Mobile Documents", "Downloads/sub/Old.photoslibrary/x"] {
            let url = rel.hasPrefix("Downloads") ? home.appendingPathComponent(rel) : library.appendingPathComponent(rel)
            XCTAssertTrue(DeletionPolicy.isProtected(url, home: home), rel)
        }
        for rel in ["Application Support/Foo", "Caches/com.x", "Logs/x"] {
            XCTAssertFalse(DeletionPolicy.isProtected(library.appendingPathComponent(rel), home: home), rel)
        }
    }

    func testSymlinkNamedLikeSensitivePathProtectedByItsName() throws {
        // `~/Library/Mail` 이라는 이름의 링크가 홈 안의 평범한 폴더를 가리킨다: 풀면 허용 경로지만 이름은 민감하다.
        let home = root.appendingPathComponent("home")
        let real = home.appendingPathComponent("Elsewhere/real")
        try write(real.appendingPathComponent("a.bin"), megabytes: 1)
        try fm.createDirectory(at: home.appendingPathComponent("Library"), withIntermediateDirectories: true)
        let link = home.appendingPathComponent("Library/Mail")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertFalse(DeletionPolicy.isProtected(real, home: home), "가리키는 곳 자체는 허용 경로")
        XCTAssertTrue(DeletionPolicy.isProtected(link, home: home))
        XCTAssertEqual(DeletionPolicy.rejection(for: fakeItem(link), within: [home.appendingPathComponent("Library")], home: home), .outsideScope,
                       "링크가 가리키는 곳은 root 밖이므로 범위에서도 걸린다")
        XCTAssertEqual(DeletionPolicy.rejection(for: fakeItem(link), within: [home], home: home), .protected)
    }

    func testDotComponentsRejected() throws {
        let (home, scanRoot) = try fakeHome()
        try write(scanRoot.appendingPathComponent("a.bin"), megabytes: 1)
        // 표준화하면 스캔 폴더 안의 파일이 되는 경로: 구성 요소에 `..`/`.` 가 있으면 처음부터 거부.
        for path in [scanRoot.path + "/sub/../a.bin", scanRoot.path + "/./a.bin", scanRoot.path + "/../Scan/a.bin"] {
            let item = fakeItem(URL(filePath: path), isDirectory: false)
            XCTAssertTrue(item.url.pathComponents.contains { $0 == ".." || $0 == "." }, path)
            XCTAssertEqual(DeletionPolicy.rejection(for: item, within: [scanRoot], home: home), .protected, path)
            XCTAssertTrue(DeletionPolicy.isProtected(item.url, home: home), path)
            let results = DeletionPolicy.moveToTrash([item], within: [scanRoot], home: home, trash: fakeTrash)
            defer { restoreFromTrash(results) }
            guard case .failure = results[0].1 else { return XCTFail("`..` 경로는 옮기면 안 됨: \(path)") }
        }
        XCTAssertTrue(fm.fileExists(atPath: scanRoot.appendingPathComponent("a.bin").path))
    }

    // MARK: 폴더 설정

    func testScanFoldersExpandTilde() {
        let home = URL(filePath: "/Users/tester")
        let urls = StorageFolders.resolve(["~/Downloads", "~/Library/Caches", "~", " ~/Desktop ", "/tmp/x", "relative/path", "", "~/Downloads/", "~/Downloads/../Downloads"], home: home)
        XCTAssertEqual(urls.map(\.path), ["/Users/tester/Downloads", "/Users/tester/Library/Caches", "/Users/tester", "/Users/tester/Desktop", "/tmp/x"])
    }

    // MARK: 용량

    func testVolumeCapacity() throws {
        let c = try volumeCapacity(for: root)
        XCTAssertGreaterThan(c.total, 0)
        XCTAssertGreaterThan(c.availableImportant, 0)
        XCTAssertLessThanOrEqual(c.availableImportant, c.total)
        XCTAssertEqual(c.used, c.total - c.availableImportant)
        XCTAssertThrowsError(try volumeCapacity(for: root.appendingPathComponent("없음")))
    }
}

@MainActor
final class LatestReadTests: XCTestCase {
    func testSlowOlderReadRunsOffMainAndCannotOverwriteNewerValue() async {
        let latest = LatestRead()
        let gate = DispatchSemaphore(value: 0)
        var applied: [String] = []
        let old = latest.load({ gate.wait(); return "old" }) { applied.append($0) }
        let new = latest.load({ Thread.isMainThread ? "main" : "new" }) { applied.append($0) }
        await new.value
        gate.signal()
        await old.value
        XCTAssertEqual(applied, ["new"])
    }
}
