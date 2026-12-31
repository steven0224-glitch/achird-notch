import XCTest
@testable import AchirdCore

// 실제 `hdiutil`·`codesign`·`ditto` 를 쓴다. 설치 대상은 모두 임시 폴더이고 /Applications 는 건드리지 않는다.
// 이 시험이 연 디스크 이미지는 구현이 틀려도 tearDown 에서 모두 꺼낸다.
final class DMGInstallerTests: XCTestCase {
    private var root: URL!
    private var mounts: [URL] = []
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("DMGInstallerTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for mount in mounts { _ = Self.tool("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
        Self.detachImages(under: root)
        try? fm.removeItem(at: root)
    }

    // MARK: 선반 메뉴 노출

    func testSupportsOnlyDMGFiles() {
        XCTAssertTrue(DMGInstaller.supports(fileURL: URL(fileURLWithPath: "/tmp/Foo.dmg")))
        XCTAssertTrue(DMGInstaller.supports(fileURL: URL(fileURLWithPath: "/tmp/Foo.DMG")))
        XCTAssertFalse(DMGInstaller.supports(fileURL: URL(fileURLWithPath: "/tmp/Foo.pkg")))
        XCTAssertFalse(DMGInstaller.supports(fileURL: URL(fileURLWithPath: "/tmp/Foo.zip")))
        XCTAssertFalse(DMGInstaller.supports(fileURL: URL(fileURLWithPath: "/tmp/dmg")))
    }

    // MARK: 설치할 앱 찾기

    func testFindAppIgnoresApplicationsSymlink() throws {
        let mount = root.appendingPathComponent("vol")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: mount.appendingPathComponent("Applications").path, withDestinationPath: "/Applications")
        // 이름순으로 Foo 보다 앞서는 가짜: 일반 파일 하나와 다른 앱을 가리키는 심볼릭 링크.
        try Data().write(to: mount.appendingPathComponent("Aaa.app"))
        try fm.createSymbolicLink(atPath: mount.appendingPathComponent("Bbb.app").path, withDestinationPath: "/System/Applications/Calculator.app")
        try makeApp("Foo", in: mount)
        XCTAssertEqual(DMGInstaller.findInstallableApp(in: mount)?.lastPathComponent, "Foo.app")
    }

    func testFindAppPicksFirstByNameIgnoringCase() throws {
        let mount = root.appendingPathComponent("vol")
        for name in ["b", "A", "c"] { try makeApp(name, in: mount) }
        XCTAssertEqual(DMGInstaller.findInstallableApp(in: mount)?.lastPathComponent, "A.app")
    }

    func testFindAppLooksOneFolderDownOnlyWhenTopLevelHasNone() throws {
        let mount = root.appendingPathComponent("vol")
        try makeApp("Nested", in: mount.appendingPathComponent("Install"))
        try makeApp("TooDeep", in: mount.appendingPathComponent("A/B"))
        XCTAssertEqual(DMGInstaller.findInstallableApp(in: mount)?.lastPathComponent, "Nested.app")

        try makeApp("Top", in: mount)
        XCTAssertEqual(DMGInstaller.findInstallableApp(in: mount)?.lastPathComponent, "Top.app")
    }

    func testFindAppReturnsNilWhenNoApp() throws {
        let mount = root.appendingPathComponent("vol")
        try makeApp("TooDeep", in: mount.appendingPathComponent("A/B"))
        try fm.createSymbolicLink(atPath: mount.appendingPathComponent("Applications").path, withDestinationPath: "/Applications")
        XCTAssertNil(DMGInstaller.findInstallableApp(in: mount))
        XCTAssertNil(DMGInstaller.findInstallableApp(in: root.appendingPathComponent("missing")))
    }

    // MARK: attach 출력 해석

    func testParseMountPoint() throws {
        let data = try fixture("hdiutil-attach", "plist")
        XCTAssertEqual(DMGInstaller.parseMountPoint(fromAttachPlist: data)?.path, "/Volumes/Foo 설치")
    }

    func testParseMountPointRejectsPlistsWithoutVolume() {
        let noVolume = Data("""
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>system-entities</key><array>
        <dict><key>dev-entry</key><string>/dev/disk9</string></dict></array></dict></plist>
        """.utf8)
        XCTAssertNil(DMGInstaller.parseMountPoint(fromAttachPlist: noVolume))
        XCTAssertNil(DMGInstaller.parseMountPoint(fromAttachPlist: Data("not a plist".utf8)))
        XCTAssertNil(DMGInstaller.parseMountPoint(fromAttachPlist: Data()))
    }

    // MARK: 실제 DMG

    func testRoundTripRealDMG() throws {
        let src = root.appendingPathComponent("src")
        try makeApp("Foo", in: src)
        try fm.createSymbolicLink(atPath: src.appendingPathComponent("Applications").path, withDestinationPath: "/Applications")
        let dmg = root.appendingPathComponent("foo.dmg")
        try createDMG(from: src, volumeName: "Foo 설치", to: dmg)
        let dest = root.appendingPathComponent("dest")
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        let mount = try DMGInstaller.attach(dmg)
        mounts.append(mount)
        XCTAssertTrue(mount.path.hasPrefix("/Volumes/"))
        XCTAssertTrue(fm.fileExists(atPath: mount.path))

        let app = try XCTUnwrap(DMGInstaller.findInstallableApp(in: mount))
        XCTAssertEqual(app.lastPathComponent, "Foo.app")
        XCTAssertEqual(DMGInstaller.appInfo(of: app), AppInfo(name: "Foo", version: "1.0"))

        let installed = try install(app: app, into: dest, replaceExisting: false)
        XCTAssertEqual(installed.lastPathComponent, "Foo.app")
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("Foo.app/Contents/Info.plist").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), ["Foo.app"], "임시 폴더가 남으면 안 된다")

        try DMGInstaller.detach(mount)
        XCTAssertFalse(fm.fileExists(atPath: mount.path))
        XCTAssertNil(Self.attachedImagePaths().first { $0.hasSuffix("foo.dmg") })
    }

    func testAttachRejectsFileThatIsNotAnImage() throws {
        let fake = root.appendingPathComponent("fake.dmg")
        try Data("not a disk image".utf8).write(to: fake)
        XCTAssertThrowsError(try DMGInstaller.attach(fake)) { XCTAssertEqual($0 as? DMGError, .attachFailed) }
        XCTAssertNil(Self.attachedImagePaths().first { $0.hasSuffix("fake.dmg") })
    }

    func testDetachImageFindsAStrayAttachByItsFilePath() throws {
        let src = root.appendingPathComponent("src")
        try makeApp("Foo", in: src)
        let dmg = root.appendingPathComponent("stray.dmg")
        try createDMG(from: src, volumeName: "Stray", to: dmg)
        XCTAssertEqual(Self.tool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", dmg.path]).status, 0)
        XCTAssertNotNil(Self.attachedImagePaths().first { $0.hasSuffix("stray.dmg") })

        DMGInstaller.detachImage(at: dmg)
        XCTAssertNil(Self.attachedImagePaths().first { $0.hasSuffix("stray.dmg") })
    }

    func testPlainAttachFailureNeverDetachesAnImageSomeoneElseAttached() throws {
        // 우리 attach 가 "리소스 사용 중" 으로 실패하는 사이 사용자(또는 Safari)의 attach 가 끝난 경우: 그 이미지는 사용자의 것이다.
        let src = root.appendingPathComponent("src")
        try makeApp("Foo", in: src)
        let dmg = root.appendingPathComponent("users.dmg")
        try createDMG(from: src, volumeName: "Users", to: dmg)
        XCTAssertEqual(Self.tool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", dmg.path]).status, 0)

        let plainFailure = DMGInstaller.ToolResult(status: 1, output: Data(), timedOut: false)
        XCTAssertThrowsError(try DMGInstaller.finishAttach(plainFailure, for: dmg)) { XCTAssertEqual($0 as? DMGError, .attachFailed) }
        XCTAssertNotNil(Self.attachedImagePaths().first { $0.hasSuffix("users.dmg") }, "아무것도 붙이지 못한 시도는 남의 이미지를 꺼내지 않는다")

        // 시간 초과로 죽인 attach 는 이미지를 남겼을 수 있으므로 꺼낸다.
        let timedOut = DMGInstaller.ToolResult(status: 15, output: Data(), timedOut: true)
        XCTAssertThrowsError(try DMGInstaller.finishAttach(timedOut, for: dmg)) { XCTAssertEqual($0 as? DMGError, .timedOut) }
        XCTAssertNil(Self.attachedImagePaths().first { $0.hasSuffix("users.dmg") })
    }

    func testPreAttachedImageIsUsedButNeverDetached() async throws {
        let (src, dest) = try dirs()
        try makeApp("Foo", in: src, version: "2.0")
        let dmg = root.appendingPathComponent("user.dmg")
        try createDMG(from: src, volumeName: "UserMounted", to: dmg)
        func imageAttached() -> Bool { Self.attachedImagePaths().contains { $0.hasSuffix("user.dmg") } }

        // 사용자가 먼저 연 이미지: Finder 더블클릭 같은 일반 attach(이쪽 attach 가 "리소스 사용 중" 으로 실패하는 경우)와
        // `-nobrowse` attach(이쪽 attach 가 같은 마운트를 돌려주는 경우)를 둘 다 본다.
        let cases: [(label: String, options: [String], answer: Bool)] = [
            ("browsable", [], false), ("nobrowse", ["-nobrowse", "-readonly", "-noautoopen"], true),
        ]
        for testCase in cases {
            let recorder = Recorder()
            let user = Self.tool("/usr/bin/hdiutil", ["attach"] + testCase.options + ["-plist", dmg.path])
            XCTAssertEqual(user.status, 0, testCase.label)
            let userMount = try XCTUnwrap(DMGInstaller.parseMountPoint(fromAttachPlist: user.output), testCase.label)

            let report = await DMGInstallFlow.run(dmg: dmg, destination: dest, log: recorder.log, stage: { await recorder.stage($0) },
                                                  confirm: { recorder.confirm($0, answer: testCase.answer) })

            XCTAssertEqual(report.outcome, testCase.answer ? .installed : .cancelled, testCase.label)
            XCTAssertTrue(report.detached, "꺼낼 것이 없으므로 이미지가 붙어 있어도 실패가 아니다: \(testCase.label)")
            XCTAssertTrue(imageAttached(), "사용자가 연 이미지를 꺼냈다: \(testCase.label)")
            XCTAssertTrue(fm.fileExists(atPath: userMount.path), "사용자의 볼륨이 사라졌다: \(testCase.label)")
            XCTAssertEqual(recorder.plans.first?.app.deletingLastPathComponent().path, userMount.path, "사용자의 마운트를 읽어야 한다")
            XCTAssertEqual(recorder.logs.first { $0.event == "attach" }?.fields["owned"], "no")
            XCTAssertEqual(recorder.logs.first { $0.event == "detach" }?.fields["owned"], "no")
            Self.detachImages(under: root)
            XCTAssertFalse(imageAttached(), "시험이 사용자 역할로 붙인 이미지를 치워야 한다: \(testCase.label)")
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), ["Foo.app"])

        // 소유 표시: 처음 붙이면 이쪽 것, 이미 붙어 있으면 빌린 것이고 빌린 것을 release 해도 그대로다.
        let first = try DMGInstaller.attachTracked(dmg)
        mounts.append(first.mount)
        XCTAssertTrue(first.ownsImage)
        let second = try DMGInstaller.attachTracked(dmg)
        XCTAssertFalse(second.ownsImage)
        XCTAssertEqual(second.mount.path, first.mount.path)
        XCTAssertTrue(DMGInstaller.release(second))
        XCTAssertTrue(imageAttached())
        XCTAssertTrue(DMGInstaller.release(first))
        XCTAssertFalse(imageAttached())
    }

    func testReleaseFallsBackToTheImagePathWhenTheMountPointWillNotDetach() throws {
        let src = root.appendingPathComponent("src")
        try makeApp("Foo", in: src)
        let dmg = root.appendingPathComponent("stuck.dmg")
        try createDMG(from: src, volumeName: "Stuck", to: dmg)
        let real = try DMGInstaller.attachTracked(dmg)
        mounts.append(real.mount)
        XCTAssertEqual(DMGInstaller.isAttached(dmg), true)

        // 마운트 지점으로는 꺼지지 않는 경우(존재하지 않는 지점)에도 이쪽이 붙인 이미지는 이미지 경로로 꺼낸다.
        let wrongMount = Attachment(mount: URL(fileURLWithPath: "/Volumes/achird-no-such-volume"), image: dmg, ownsImage: true)
        XCTAssertTrue(DMGInstaller.release(wrongMount, retryDelay: 0))
        XCTAssertEqual(DMGInstaller.isAttached(dmg), false)

        // 빌린 이미지는 마운트 지점이 틀려도 건드리지 않는다.
        let again = try DMGInstaller.attachTracked(dmg)
        mounts.append(again.mount)
        let borrowed = Attachment(mount: again.mount, image: dmg, ownsImage: false)
        XCTAssertTrue(DMGInstaller.release(borrowed, retryDelay: 0))
        XCTAssertEqual(DMGInstaller.isAttached(dmg), true)
        XCTAssertTrue(DMGInstaller.release(again))
    }

    func testDetachOfMissingVolumeThrows() {
        XCTAssertThrowsError(try DMGInstaller.detach(URL(fileURLWithPath: "/Volumes/achird-no-such-volume"), retryDelay: 0)) {
            XCTAssertEqual($0 as? DMGError, .detachFailed)
        }
    }

    // MARK: 설치

    func testExistingWithoutReplaceThrows() throws {
        let (src, dest) = try dirs()
        let existing = try makeApp("Foo", in: dest, version: "1.0", marker: "old")
        let new = try makeApp("Foo", in: src, version: "2.0")

        XCTAssertEqual(DMGInstaller.existingCopy(of: new, in: dest)?.lastPathComponent, "Foo.app")
        XCTAssertThrowsError(try install(app: new, into: dest, replaceExisting: false)) {
            XCTAssertEqual($0 as? DMGError, .exists)
        }
        XCTAssertEqual(try String(contentsOf: existing.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8), "old")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), ["Foo.app"])
    }

    func testReplaceMovesOldToTrash() throws {
        let (src, dest) = try dirs()
        // 실제 휴지통 대신 시험 폴더 안의 가짜 휴지통으로 보내고, 확인한 뒤 시험 폴더로 되돌려(삭제 아님) 임시 폴더와 함께 치운다.
        let name = "AchirdTest-\(UUID().uuidString.prefix(8))"
        try makeApp(name, in: dest, version: "1.0", marker: "old")
        let new = try makeApp(name, in: src, version: "2.0")

        var trashed: [URL] = []
        let installed = try DMGInstaller.install(app: new, into: dest, replaceExisting: true, sourceCodesignOK: nil,
                                                 copy: DMGInstaller.dittoCopy, trash: { url in
            let moved = try fakeTrash(url)
            trashed.append(try XCTUnwrap(moved))
            return moved
        })

        XCTAssertEqual(installed.lastPathComponent, "\(name).app")
        XCTAssertEqual(DMGInstaller.appInfo(of: installed).version, "2.0")
        XCTAssertFalse(fm.fileExists(atPath: installed.appendingPathComponent("Contents/Resources/marker.txt").path),
                       "이전 앱의 파일이 새 앱에 섞이면 안 된다")
        XCTAssertEqual(trashed.count, 1)
        let old = try XCTUnwrap(trashed.first)
        defer {
            do { try fm.moveItem(at: old, to: root.appendingPathComponent("from-trash.app")) } catch {
                XCTFail("시험용 앱을 가짜 휴지통에서 되돌리지 못했다(\(old.path)): \(error)")
            }
        }
        XCTAssertEqual(try String(contentsOf: old.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8), "old")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), ["\(name).app"])
    }

    func testFailedPlacementPutsTheOldAppBack() throws {
        let (src, dest) = try dirs()
        try makeApp("Foo", in: dest, version: "1.0", marker: "old")
        let new = try makeApp("Foo", in: src, version: "2.0")
        let fakeTrash = root.appendingPathComponent("fake-trash")
        try fm.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        var movedAway = 0

        XCTAssertThrowsError(try DMGInstaller.install(app: new, into: dest, replaceExisting: true, sourceCodesignOK: nil,
                                                      copy: DMGInstaller.dittoCopy, trash: { url in
            movedAway += 1
            let moved = fakeTrash.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: moved)
            // 기존 앱이 휴지통으로 간 직후 복사본이 사라지게 해 제자리에 놓기를 실패시킨다.
            for name in try FileManager.default.contentsOfDirectory(atPath: dest.path) where name.hasPrefix(".achird-install-") {
                try FileManager.default.removeItem(at: dest.appendingPathComponent(name).appendingPathComponent("Foo.app"))
            }
            return moved
        })) { XCTAssertEqual($0 as? DMGError, .copyFailed) }

        XCTAssertEqual(movedAway, 1)
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("Foo.app/Contents/Resources/marker.txt"), encoding: .utf8), "old",
                       "실패하면 기존 앱이 원래 자리에 있어야 한다")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: fakeTrash.path), [], "휴지통에서 되돌려졌어야 한다")
    }

    func testTrashFailureLeavesTheOldAppUntouched() throws {
        let (src, dest) = try dirs()
        try makeApp("Foo", in: dest, version: "1.0", marker: "old")
        let new = try makeApp("Foo", in: src, version: "2.0")

        XCTAssertThrowsError(try DMGInstaller.install(app: new, into: dest, replaceExisting: true, sourceCodesignOK: nil,
                                                      copy: DMGInstaller.dittoCopy, trash: { _ in throw CocoaError(.fileWriteNoPermission) })) {
            XCTAssertEqual($0 as? DMGError, .trashFailed)
        }
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("Foo.app/Contents/Resources/marker.txt"), encoding: .utf8), "old")
        XCTAssertEqual(DMGInstaller.appInfo(of: dest.appendingPathComponent("Foo.app")).version, "1.0")
    }

    func testOldAppThatCannotBePutBackIsReported() throws {
        let (src, dest) = try dirs()
        try makeApp("Foo", in: dest, version: "1.0", marker: "old")
        let new = try makeApp("Foo", in: src, version: "2.0")
        let fakeTrash = root.appendingPathComponent("fake-trash")
        try fm.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        XCTAssertThrowsError(try DMGInstaller.install(app: new, into: dest, replaceExisting: true, sourceCodesignOK: nil,
                                                      copy: DMGInstaller.dittoCopy, trash: { url in
            let moved = fakeTrash.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: moved)
            // 기존 앱이 휴지통으로 간 직후 누가 같은 이름을 만들었다: 제자리에 놓기도 되돌려 놓기도 덮어쓰지 못한다.
            if url.lastPathComponent == "Foo.app" { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
            return moved
        })) { XCTAssertEqual($0 as? DMGError, .oldAppInTrash) }

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.appendingPathComponent("Foo.app").path), [], "끼어든 폴더를 덮어쓰면 안 된다")
        let inTrash = try fm.contentsOfDirectory(atPath: fakeTrash.path).map { fakeTrash.appendingPathComponent($0) }
        XCTAssertTrue(inTrash.contains { (try? String(contentsOf: $0.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8)) == "old" },
                      "기존 앱은 휴지통에 그대로 있어야 한다")
    }

    func testSymlinksPermissionsAndSignatureSurviveInstall() throws {
        let (src, dest) = try dirs()
        let app = try makeApp("Signed", in: src, signable: true)
        let resources = app.appendingPathComponent("Contents/Resources")
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("real".utf8).write(to: resources.appendingPathComponent("real.txt"))
        try fm.createSymbolicLink(atPath: resources.appendingPathComponent("alias.txt").path, withDestinationPath: "real.txt")
        try signAdHoc(app)
        let before = DMGInstaller.verify(app: app)
        XCTAssertTrue(before.codesignOK)

        let installed = try install(app: app, into: dest, replaceExisting: false, sourceCodesignOK: before.codesignOK)

        let alias = installed.appendingPathComponent("Contents/Resources/alias.txt").path
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: alias), "real.txt", "심볼릭 링크가 폴더·파일로 바뀌면 서명이 깨진다")
        let exe = installed.appendingPathComponent("Contents/MacOS/run").path
        XCTAssertEqual((try fm.attributesOfItem(atPath: exe)[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        XCTAssertTrue(DMGInstaller.verify(app: installed).codesignOK)
    }

    func testCopyThatNoLongerVerifiesIsRejectedAndCleanedUp() throws {
        let (src, dest) = try dirs()
        let app = try makeApp("Signed", in: src, signable: true)
        try signAdHoc(app)
        let fakeTrash = root.appendingPathComponent("fake-trash")
        try fm.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        var trashedCount = 0

        XCTAssertThrowsError(try DMGInstaller.install(app: app, into: dest, replaceExisting: false, sourceCodesignOK: nil, copy: { from, to in
            try DMGInstaller.dittoCopy(from, to)
            try Data("tampered".utf8).write(to: to.appendingPathComponent("Contents/Info.plist"))
        }, trash: { url in
            trashedCount += 1
            try FileManager.default.moveItem(at: url, to: fakeTrash.appendingPathComponent(UUID().uuidString))
            return nil
        })) { XCTAssertEqual($0 as? DMGError, .copyVerificationFailed) }

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), [], "깨진 복사본이 대상에 남으면 안 된다")
        XCTAssertEqual(trashedCount, 1)
    }

    func testUnsignedSourceNeedsNoSignedCopy() throws {
        let (src, dest) = try dirs()
        let app = try makeApp("Plain", in: src)
        XCTAssertFalse(DMGInstaller.verify(app: app).codesignOK)
        XCTAssertNoThrow(try install(app: app, into: dest, replaceExisting: false))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), ["Plain.app"])
    }

    func testKoreanNameIsInstalledNFCAndConflictsAreFoundAcrossNormalization() throws {
        let (src, dest) = try dirs()
        let nfc = "한글 앱"
        let app = try makeApp(nfc.decomposedStringWithCanonicalMapping, in: src)

        _ = try install(app: app, into: dest, replaceExisting: false)
        let names = try fm.contentsOfDirectory(atPath: dest.path)
        XCTAssertEqual(names.count, 1)
        XCTAssertEqual(Array(try XCTUnwrap(names.first).unicodeScalars), Array("\(nfc).app".unicodeScalars), "설치된 이름은 NFC")

        XCTAssertThrowsError(try install(app: app, into: dest, replaceExisting: false)) {
            XCTAssertEqual($0 as? DMGError, .exists)
        }
        XCTAssertNotNil(DMGInstaller.existingCopy(of: app, in: dest))
    }

    func testInvalidSourcesAreRejected() throws {
        let (src, dest) = try dirs()
        let real = try makeApp("Real", in: src)
        let link = src.appendingPathComponent("Link.app")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: real.path)
        let notApp = src.appendingPathComponent("folder")
        try fm.createDirectory(at: notApp, withIntermediateDirectories: true)
        for bad in [src.appendingPathComponent("Missing.app"), link, notApp] {
            XCTAssertThrowsError(try install(app: bad, into: dest, replaceExisting: false)) {
                XCTAssertEqual($0 as? DMGError, .sourceInvalid)
            }
        }
        XCTAssertThrowsError(try install(app: real, into: root.appendingPathComponent("no-such-dest"), replaceExisting: false)) {
            XCTAssertEqual($0 as? DMGError, .copyFailed)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), [])
    }

    // MARK: 확인·정보

    func testVerifyReportsCodesignAndGatekeeper() throws {
        let plain = try makeApp("Plain", in: root)
        let unsigned = DMGInstaller.verify(app: plain)
        XCTAssertFalse(unsigned.codesignOK)
        XCTAssertFalse(unsigned.gatekeeperOK)

        let signedApp = try makeApp("Signed", in: root, signable: true)
        try signAdHoc(signedApp)
        let signed = DMGInstaller.verify(app: signedApp)
        XCTAssertTrue(signed.codesignOK)
        XCTAssertFalse(signed.gatekeeperOK, "ad-hoc 서명은 Gatekeeper 가 받아들이지 않는다")
        XCTAssertFalse(signed.summary.isEmpty)
        XCTAssertNotEqual(signed.summary, unsigned.summary)
    }

    func testAppInfoPrefersDisplayNameThenFallsBack() throws {
        let app = try makeApp("Raw", in: root, version: "3.4")
        XCTAssertEqual(DMGInstaller.appInfo(of: app), AppInfo(name: "Raw", version: "3.4"))

        let plist = app.appendingPathComponent("Contents/Info.plist")
        var dict = try XCTUnwrap(NSDictionary(contentsOf: plist) as? [String: Any])
        dict["CFBundleDisplayName"] = "예쁜 이름"
        dict["CFBundleShortVersionString"] = nil
        dict["CFBundleVersion"] = "77"
        try (dict as NSDictionary).write(to: plist)
        XCTAssertEqual(DMGInstaller.appInfo(of: app), AppInfo(name: "예쁜 이름", version: "77"))

        let bare = root.appendingPathComponent("Bare.app")
        try fm.createDirectory(at: bare, withIntermediateDirectories: true)
        XCTAssertEqual(DMGInstaller.appInfo(of: bare), AppInfo(name: "Bare", version: nil))
    }

    // MARK: 외부 도구 실행

    func testRunKillsToolThatExceedsTimeout() {
        let started = Date()
        let result = DMGInstaller.run("/bin/sleep", ["30"], timeout: 0.3)
        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let ok = DMGInstaller.run("/bin/echo", ["hi"], timeout: 5, captureOutput: true)
        XCTAssertEqual(ok.status, 0)
        XCTAssertFalse(ok.timedOut)
        XCTAssertEqual(String(decoding: ok.output, as: UTF8.self), "hi\n")
        XCTAssertEqual(DMGInstaller.run("/nonexistent/tool", [], timeout: 1).status, -1)
    }

    // MARK: 설치 순서 (어떤 결과로 끝나도 이미지를 꺼낸다)

    func testFlowDetachesWhetherCancelledFailedOrInstalled() async throws {
        let (src, dest) = try dirs()
        try makeApp("Foo", in: src, version: "2.0")
        let dmg = root.appendingPathComponent("flow.dmg")
        try createDMG(from: src, volumeName: "Flow", to: dmg)
        let recorder = Recorder()

        // 1) 같은 이름 앱이 이미 있는데 취소: 아무것도 바뀌지 않고, 확인 창에는 기존 앱이 있다고 알린다.
        try makeApp("Foo", in: dest, version: "1.0", marker: "old")
        let cancelled = await DMGInstallFlow.run(dmg: dmg, destination: dest, log: recorder.log, stage: { await recorder.stage($0) },
                                                 confirm: { recorder.confirm($0, answer: false) })
        XCTAssertEqual(cancelled.outcome, .cancelled)
        XCTAssertTrue(cancelled.detached)
        XCTAssertNil(Self.attachedImagePaths().first { $0.hasSuffix("flow.dmg") })
        XCTAssertEqual(recorder.plans.first?.existing, AppInfo(name: "Foo", version: "1.0"))
        XCTAssertEqual(recorder.plans.first?.info, AppInfo(name: "Foo", version: "2.0"))
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("Foo.app/Contents/Resources/marker.txt"), encoding: .utf8), "old")
        XCTAssertEqual(recorder.stages, [.opening, .verifying, .awaitingConfirmation])

        // 2) 확인했지만 복사가 실패(대상 폴더 없음): 실패로 끝나도 이미지는 꺼진다.
        recorder.reset()
        let failed = await DMGInstallFlow.run(dmg: dmg, destination: root.appendingPathComponent("no-such-dest"), log: recorder.log,
                                              stage: { await recorder.stage($0) }, confirm: { recorder.confirm($0, answer: true) })
        XCTAssertEqual(failed.outcome, .failed(.copyFailed))
        XCTAssertTrue(failed.detached)
        XCTAssertNil(Self.attachedImagePaths().first { $0.hasSuffix("flow.dmg") })
        XCTAssertEqual(recorder.stages.last, .installing)

        // 3) 확인하고 설치. 기존 앱은 시험 도구가 직접 치워 휴지통을 거치지 않는다.
        try fm.removeItem(at: dest.appendingPathComponent("Foo.app"))
        recorder.reset()
        let installed = await DMGInstallFlow.run(dmg: dmg, destination: dest, log: recorder.log, stage: { await recorder.stage($0) },
                                                 confirm: { recorder.confirm($0, answer: true) })
        XCTAssertEqual(installed.outcome, .installed)
        XCTAssertTrue(installed.detached)
        XCTAssertNil(Self.attachedImagePaths().first { $0.hasSuffix("flow.dmg") })
        XCTAssertNil(recorder.plans.first?.existing)
        XCTAssertEqual(recorder.stages, [.opening, .verifying, .awaitingConfirmation, .installing])
        XCTAssertEqual(DMGInstaller.appInfo(of: dest.appendingPathComponent("Foo.app")).version, "2.0")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), ["Foo.app"])

        // 로그: 이름·경로·마운트 지점이 없고 종류와 예/아니오만 있다.
        let values = recorder.logs.flatMap { $0.fields.values }
        XCTAssertFalse(values.contains { $0.contains("Foo") || $0.contains(root.path) || $0.contains("/Volumes") || $0.contains("Flow") })
        XCTAssertEqual(recorder.logs.map(\.event), ["attach", "verify", "decision", "install", "detach"])
        XCTAssertEqual(recorder.logs.first { $0.event == "verify" }?.fields["codesign"], "no")
    }

    func testFlowWithoutAppDetachesAndNeverAsks() async throws {
        let src = root.appendingPathComponent("src")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("읽어 보세요".utf8).write(to: src.appendingPathComponent("README.txt"))
        let dmg = root.appendingPathComponent("noapp.dmg")
        try createDMG(from: src, volumeName: "NoApp", to: dmg)
        let recorder = Recorder()

        let report = await DMGInstallFlow.run(dmg: dmg, destination: root, log: recorder.log, stage: { await recorder.stage($0) },
                                              confirm: { recorder.confirm($0, answer: true) })
        XCTAssertEqual(report.outcome, .noApp)
        XCTAssertTrue(report.detached)
        XCTAssertTrue(recorder.plans.isEmpty)
        XCTAssertNil(Self.attachedImagePaths().first { $0.hasSuffix("noapp.dmg") })
    }

    func testFlowReportsAttachFailure() async throws {
        let fake = root.appendingPathComponent("fake.dmg")
        try Data("not a disk image".utf8).write(to: fake)
        let report = await DMGInstallFlow.run(dmg: fake, destination: root, stage: { _ in }, confirm: { _ in true })
        XCTAssertEqual(report.outcome, .failed(.attachFailed))
        XCTAssertTrue(report.detached)
    }

    // MARK: 도우미

    private func fixture(_ name: String, _ ext: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// 공개 `install` 과 같은 본체를 쓰되 휴지통 자리는 가짜 휴지통이다(실패 경로의 임시 폴더 치우기도 `~/.Trash` 로 가지 않게).
    private func install(app: URL, into destination: URL, replaceExisting: Bool, sourceCodesignOK: Bool? = nil) throws -> URL {
        try DMGInstaller.install(app: app, into: destination, replaceExisting: replaceExisting, sourceCodesignOK: sourceCodesignOK,
                                 copy: DMGInstaller.dittoCopy, trash: fakeTrash)
    }

    /// 시험 임시 폴더 안의 휴지통 자리. 휴지통에 들어간 주소를 돌려준다.
    private func fakeTrash(_ url: URL) throws -> URL? {
        let dir = root.appendingPathComponent("fake-trash/\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let moved = dir.appendingPathComponent(url.lastPathComponent)
        try fm.moveItem(at: url, to: moved)
        return moved
    }

    private func dirs() throws -> (src: URL, dest: URL) {
        let src = root.appendingPathComponent("src"), dest = root.appendingPathComponent("dest")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        return (src, dest)
    }

    /// 가짜 앱. `signable` 이면 실행 파일이 진짜 Mach-O(`/usr/bin/true` 복사본)라 ad-hoc 서명이 된다.
    @discardableResult
    private func makeApp(_ name: String, in dir: URL, version: String = "1.0", marker: String? = nil, signable: Bool = false) throws -> URL {
        let app = dir.appendingPathComponent("\(name).app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleName": name, "CFBundleExecutable": "run", "CFBundlePackageType": "APPL",
            "CFBundleIdentifier": "local.achird.test.\(UUID().uuidString.prefix(8))", "CFBundleShortVersionString": version,
        ]
        try (info as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let exe = macOS.appendingPathComponent("run")
        if signable {
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: exe)
        } else {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        if let marker {
            let resources = app.appendingPathComponent("Contents/Resources")
            try fm.createDirectory(at: resources, withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: resources.appendingPathComponent("marker.txt"))
        }
        return app
    }

    private func signAdHoc(_ app: URL) throws {
        let result = Self.tool("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", app.path])
        XCTAssertEqual(result.status, 0)
    }

    private func createDMG(from folder: URL, volumeName: String, to dmg: URL) throws {
        let result = Self.tool("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", folder.path, "-volname", volumeName, "-format", "UDZO", dmg.path])
        XCTAssertEqual(result.status, 0)
    }

    private static func tool(_ path: String, _ args: [String]) -> (status: Int32, output: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return (-1, Data()) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }

    private static func attachedImages() -> [[String: Any]] {
        let plist = try? PropertyListSerialization.propertyList(from: tool("/usr/bin/hdiutil", ["info", "-plist"]).output, format: nil)
        return ((plist as? [String: Any])?["images"] as? [[String: Any]]) ?? []
    }

    private static func attachedImagePaths() -> [String] { attachedImages().compactMap { $0["image-path"] as? String } }

    /// 이 시험의 임시 폴더 안에 있는 이미지를 디스크 단위(첫 dev-entry)로 강제로 꺼낸다.
    private static func detachImages(under dir: URL) {
        let prefix = dir.resolvingSymlinksInPath().path
        for image in attachedImages() where (image["image-path"] as? String)?.hasPrefix(prefix) == true {
            let entries = image["system-entities"] as? [[String: Any]]
            if let dev = entries?.first?["dev-entry"] as? String { _ = tool("/usr/bin/hdiutil", ["detach", "-force", dev]) }
        }
    }

    /// 흐름이 부른 단계·확인·로그를 모은다(여러 스레드에서 불린다).
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _stages: [DMGInstallFlow.Stage] = []
        private var _plans: [DMGInstallFlow.Plan] = []
        private var _logs: [(event: String, fields: [String: String])] = []

        var stages: [DMGInstallFlow.Stage] { lock.withLock { _stages } }
        var plans: [DMGInstallFlow.Plan] { lock.withLock { _plans } }
        var logs: [(event: String, fields: [String: String])] { lock.withLock { _logs } }

        func reset() { lock.withLock { _stages = []; _plans = []; _logs = [] } }
        func stage(_ stage: DMGInstallFlow.Stage) async { lock.withLock { _stages.append(stage) } }
        func confirm(_ plan: DMGInstallFlow.Plan, answer: Bool) -> Bool { lock.withLock { _plans.append(plan) }; return answer }
        var log: @Sendable (String, [String: String]) -> Void {
            { [self] event, fields in lock.withLock { _logs.append((event, fields)) } }
        }
    }
}
