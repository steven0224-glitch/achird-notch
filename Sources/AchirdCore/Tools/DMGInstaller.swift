import Darwin
import Foundation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Archive/ArchiveExtractor.swift, Sapphire/Services/System/ProcessRunner.swift (AGPL-3.0):
//   `/usr/bin/ditto` 로 복사하는 방식, 외부 도구를 시간 제한을 걸어 부르고(`terminate` → 잠깐 뒤 `SIGKILL`) 출력 파이프를 따로 읽는 구조.
// Sapphire 의 DMG 설치기(`Services/DMGInstaller/DMGInstallerManager.swift`)는 공개 저장소에 스텁뿐이라 코드는 없다.
// `docs/parity/vorssaint-gap-map.md` #11 이 적은 두 결함만 피했다: 꺼내기 대기가 메인 스레드를 막는 것(여기서는 모든 도구를 시간 제한과 함께 메인 밖에서 부른다)과
// 손으로 복사하면 프레임워크 심볼릭 링크가 폴더로 바뀌어 서명이 깨지는 것(여기서는 `ditto` 로 복사하고 복사본의 서명을 다시 확인한다).

public enum DMGError: Error, Equatable, Sendable {
    /// `hdiutil attach` 가 실패했다(이미지가 아니거나 깨졌거나 라이선스 동의가 필요하다).
    case attachFailed
    /// attach 는 됐지만 마운트된 볼륨이 없다. 이미지는 다시 꺼냈다.
    case noMountPoint
    case detachFailed
    case timedOut
    /// 앱 폴더가 아니거나(`.app` 디렉터리가 아님), 심볼릭 링크이거나, 없다.
    case sourceInvalid
    /// 대상에 같은 이름의 앱이 이미 있고 바꾸지 않기로 했다.
    case exists
    /// 기존 앱을 휴지통으로 옮기지 못했다. 기존 앱은 그대로이고 새 앱은 놓지 않았다.
    case trashFailed
    case copyFailed
    /// 원본은 서명이 확인됐는데 복사본은 확인되지 않는다. 복사본은 대상에 놓지 않았다.
    case copyVerificationFailed
    /// 새 앱을 놓지 못했고, 휴지통으로 보낸 기존 앱도 원래 자리로 되돌리지 못했다. 기존 앱은 휴지통에 있다.
    case oldAppInTrash
}

/// 이미지를 붙인 결과. `ownsImage` 가 false 면 사용자(Finder·Safari 등)가 이미 붙여 둔 이미지의 마운트를 빌려 쓰는 것이라 꺼내면 안 된다.
public struct Attachment: Sendable, Equatable {
    public let mount: URL
    public let image: URL
    public let ownsImage: Bool
}

public struct AppInfo: Equatable, Sendable {
    public var name: String
    public var version: String?
}

public struct Verification: Equatable, Sendable {
    public var codesignOK: Bool
    public var gatekeeperOK: Bool
    public var summary: String
}

/// DMG 를 열어 안의 `.app` 을 찾아 확인하고 설치한다. 모두 동기 함수라 부르는 쪽이 메인 스레드 밖에서 부른다.
/// 설치한 앱을 실행하지 않고, 파일을 지우는 일은 `FileManager.trashItem` 으로만 한다.
public enum DMGInstaller {
    private static let hdiutil = "/usr/bin/hdiutil"
    private static let codesign = "/usr/bin/codesign"

    /// 선반 메뉴 노출 판정: 확장자가 dmg 인 파일.
    public static func supports(fileURL: URL) -> Bool { fileURL.pathExtension.lowercased() == "dmg" }

    // MARK: 설치할 앱 찾기

    /// 마운트 최상위의 `.app` 디렉터리 중 심볼릭 링크가 아닌 첫 항목(이름순). 없으면 한 단계 아래 폴더까지 본다.
    public static func findInstallableApp(in mount: URL) -> URL? {
        if let app = firstApp(in: mount) { return app }
        for folder in children(of: mount) where isRealDirectory(folder) && !isApp(folder) {
            if let app = firstApp(in: folder) { return app }
        }
        return nil
    }

    private static let listedKeys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]

    private static func children(of dir: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: listedKeys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// 심볼릭 링크를 따라가지 않고 디렉터리인지 본다.
    private static func isRealDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: Set(listedKeys))
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    private static func isApp(_ url: URL) -> Bool { url.pathExtension.lowercased() == "app" }

    private static func firstApp(in dir: URL) -> URL? {
        children(of: dir).first { isApp($0) && isRealDirectory($0) }
    }

    // MARK: 열기·꺼내기

    /// `hdiutil attach -plist` 출력에서 마운트 지점(`system-entities[].mount-point`)을 찾는다.
    public static func parseMountPoint(fromAttachPlist data: Data) -> URL? {
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        return firstMountPoint(in: plist["system-entities"] as? [[String: Any]])
    }

    private static func firstMountPoint(in entities: [[String: Any]]?) -> URL? {
        entities?.lazy.compactMap { $0["mount-point"] as? String }.first.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// 마운트 지점만 돌려주는 단순판: 이미 붙어 있던 이미지인지 알려 주지 않으므로 `detach` 로 짝을 맞추면 사용자가 연 볼륨을 꺼낼 수 있다.
    /// 앱 흐름은 `attachTracked` / `release` 를 쓴다.
    public static func attach(_ dmg: URL) throws -> URL { try attachTracked(dmg).mount }

    /// 읽기 전용·`-nobrowse`(Finder·바탕화면에 안 보임)로 붙인다. 같은 이미지(해석된 파일 경로 기준)가 이미 붙어 있으면 다시 붙이지 않고
    /// 그 마운트를 쓰며 `ownsImage == false` 로 알린다. 실측(macOS 27.2): 사용자가 `-nobrowse` 로 붙여 둔 이미지에 다시 attach 하면 같은 마운트를 돌려주고,
    /// 일반(Finder 더블클릭 같은) attach 로 붙인 이미지에는 "리소스 사용 중" 으로 실패한다. 어느 쪽이든 사용자의 이미지는 건드리지 않는다.
    /// 새로 붙이다 실패하면 이미지를 남기지 않는다.
    public static func attachTracked(_ dmg: URL) throws -> Attachment {
        // 붙어 있는지 알 수 없으면 붙이지 않는다(사용자의 이미지를 우리 것으로 착각해 꺼내는 일을 막는다).
        // Finder 가 막 붙이거나 꺼내는 중이면 이미지는 있는데 마운트 지점이 잠깐 없다. 붙거나 사라질 때까지 3초쯤 기다린다.
        for wait in 0 ... 10 {
            guard let attached = attachedImages() else { throw DMGError.attachFailed }
            guard let existing = attached.first(where: { isImage($0, at: dmg) }) else { break }
            if let mount = firstMountPoint(in: existing["system-entities"] as? [[String: Any]]) {
                return Attachment(mount: mount, image: dmg, ownsImage: false)
            }
            guard wait < 10 else { throw DMGError.noMountPoint }
            Thread.sleep(forTimeInterval: 0.3)
        }
        let result = run(hdiutil, ["attach", "-nobrowse", "-readonly", "-noautoopen", "-plist", fsPath(dmg)],
                         timeout: 300, captureOutput: true)
        return try finishAttach(result, for: dmg)
    }

    /// attach 결과를 마운트로 바꾸거나, 이쪽이 이미지를 남겼을 수 있을 때만(시간 초과로 죽인 attach, 볼륨 없이 성공한 attach) 꺼내고 던진다.
    /// 그냥 실패한 attach 는 아무것도 붙이지 않았다. 그때 붙어 있는 이미지는 그 사이 사용자(Finder·Safari)가 붙인 것일 수 있어 건드리지 않는다.
    static func finishAttach(_ result: ToolResult, for dmg: URL) throws -> Attachment {
        if result.succeeded, let mount = parseMountPoint(fromAttachPlist: result.output) {
            return Attachment(mount: mount, image: dmg, ownsImage: true)
        }
        // shortcut: 시간 초과 쪽은 그 사이 사용자가 같은 이미지를 붙였어도 꺼낸다(hdiutil 이 누가 붙였는지 알려 주지 않는다). 5분 attach 와 겹칠 때만이라 두었다.
        if result.timedOut || result.succeeded { detachImage(at: dmg) }
        if result.timedOut { throw DMGError.timedOut }
        throw result.succeeded ? DMGError.noMountPoint : DMGError.attachFailed
    }

    /// 이 쪽이 붙인 이미지만 꺼낸다(사용자가 이미 붙여 둔 이미지는 건드리지 않고 true). 마운트 지점으로 안 꺼지면 이미지 경로로 디스크 단위로 한 번 더 시도한다.
    /// 반환값은 "이미지가 더 이상 붙어 있지 않다".
    public static func release(_ attachment: Attachment) -> Bool { release(attachment, retryDelay: 1) }

    static func release(_ attachment: Attachment, retryDelay: TimeInterval) -> Bool {
        guard attachment.ownsImage else { return true }
        if (try? detach(attachment.mount, retryDelay: retryDelay)) == nil { detachImage(at: attachment.image) }
        return isAttached(attachment.image).map { !$0 } ?? !FileManager.default.fileExists(atPath: fsPath(attachment.mount))
    }

    /// 꺼낸다. 사용 중이면 잠깐 뒤 두 번 더 시도하고, 그래도 안 되면 `-force` 로 한 번 시도한다. 자기가 붙인 마운트에만 쓴다.
    public static func detach(_ mount: URL) throws { try detach(mount, retryDelay: 1) }

    static func detach(_ mount: URL, retryDelay: TimeInterval) throws {
        let path = fsPath(mount)
        for attempt in 0..<3 {
            if attempt > 0 { Thread.sleep(forTimeInterval: retryDelay) }
            if run(hdiutil, ["detach", path], timeout: 60).succeeded { return }
        }
        if run(hdiutil, ["detach", "-force", path], timeout: 60).succeeded { return }
        throw DMGError.detachFailed
    }

    /// 이미지 파일 경로로 붙어 있는 이미지를 찾아 디스크 단위로 강제로 꺼낸다(마운트 지점을 모르거나 마운트 지점으로 안 꺼질 때). 이쪽이 붙인 이미지에만 쓴다.
    static func detachImage(at dmg: URL) {
        for image in attachedImages() ?? [] where isImage(image, at: dmg) {
            if let dev = (image["system-entities"] as? [[String: Any]])?.first?["dev-entry"] as? String {
                _ = run(hdiutil, ["detach", "-force", dev], timeout: 60)
            }
        }
    }

    /// `hdiutil info -plist` 의 `images`. 읽지 못하면 nil.
    static func attachedImages() -> [[String: Any]]? {
        let info = run(hdiutil, ["info", "-plist"], timeout: 30, captureOutput: true)
        guard info.succeeded, let plist = (try? PropertyListSerialization.propertyList(from: info.output, format: nil)) as? [String: Any] else { return nil }
        return plist["images"] as? [[String: Any]] ?? []
    }

    static func isAttached(_ dmg: URL) -> Bool? { attachedImages()?.contains { isImage($0, at: dmg) } }

    /// 같은 파일인지 심볼릭 링크를 풀어 비교한다(`/var` ↔ `/private/var`).
    private static func isImage(_ image: [String: Any], at dmg: URL) -> Bool {
        guard let path = image["image-path"] as? String else { return false }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path(percentEncoded: false)
            == dmg.resolvingSymlinksInPath().path(percentEncoded: false)
    }

    // MARK: 확인·정보

    public static func appInfo(of app: URL) -> AppInfo {
        let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let plist = data.flatMap { (try? PropertyListSerialization.propertyList(from: $0, format: nil)) as? [String: Any] } ?? [:]
        func text(_ key: String) -> String? { (plist[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return AppInfo(name: text("CFBundleDisplayName") ?? text("CFBundleName") ?? app.deletingPathExtension().lastPathComponent,
                       version: text("CFBundleShortVersionString") ?? text("CFBundleVersion"))
    }

    /// `codesign --verify --deep --strict` 와 `spctl --assess --type execute` 의 종료 코드. 앱을 실행하지 않는다.
    public static func verify(app: URL) -> Verification {
        let path = fsPath(app)
        let sign = run(codesign, ["--verify", "--deep", "--strict", path], timeout: 180)
        let gate = run("/usr/sbin/spctl", ["--assess", "--type", "execute", path], timeout: 120)
        func label(_ r: ToolResult, ok: String, bad: String) -> String { r.timedOut ? String(localized: "시간 초과") : r.succeeded ? ok : bad }
        return Verification(codesignOK: sign.succeeded, gatekeeperOK: gate.succeeded,
                            summary: String(localized: "서명 \(label(sign, ok: String(localized: "확인됨"), bad: String(localized: "확인 실패"))) · Gatekeeper \(label(gate, ok: String(localized: "통과"), bad: String(localized: "거부")))"))
    }

    // MARK: 설치

    /// 대상 폴더에 같은 이름(NFC/NFD 무시)의 항목이 있으면 그 주소.
    public static func existingCopy(of app: URL, in destination: URL) -> URL? {
        let target = targetURL(for: app, in: destination)
        return exists(target) ? target : nil
    }

    /// `app` 을 `destination` 에 복사한다. 같은 이름이 있으면 `replaceExisting` 일 때만 기존 것을 휴지통으로 옮기고 바꾼다(아니면 `.exists`).
    /// `sourceCodesignOK` 는 이미 확인한 원본 서명 결과(nil 이면 여기서 확인한다). 원본 서명이 확인되는데 복사본이 안 되면 `.copyVerificationFailed`.
    public static func install(app: URL, into destination: URL, replaceExisting: Bool, sourceCodesignOK: Bool? = nil) throws -> URL {
        try install(app: app, into: destination, replaceExisting: replaceExisting, sourceCodesignOK: sourceCodesignOK,
                    copy: dittoCopy, trash: trashItem)
    }

    /// 시험이 복사와 휴지통 이동을 바꿔 끼울 수 있게 한 본체. `trash` 는 휴지통에 들어간 주소(모르면 nil)를 돌려준다.
    ///
    /// 순서: 대상과 같은 볼륨의 숨김 임시 폴더에 복사 → 복사본 서명 확인 → (바꾸는 경우) 기존 앱을 제 자리에서 휴지통으로 → 이름 바꾸기 한 번으로 제자리에 놓기.
    /// 기존 앱은 원래 경로에서 휴지통으로 보내야 Finder 의 "되돌려놓기" 가 맞는 곳을 가리킨다. 놓기가 실패하면 휴지통의 기존 앱을 되돌려 놓는다.
    static func install(app: URL, into destination: URL, replaceExisting: Bool, sourceCodesignOK: Bool?,
                        copy: (URL, URL) throws -> Void, trash: (URL) throws -> URL?) throws -> URL {
        guard isApp(app), isRealDirectory(app) else { throw DMGError.sourceInvalid }
        let target = targetURL(for: app, in: destination)
        let replacing = exists(target)
        if replacing && !replaceExisting { throw DMGError.exists }

        let expectsSignature = sourceCodesignOK ?? codesignPasses(app)
        let staging = FileNaming.nfcFileURL(fsPath(destination) + "/.achird-install-" + UUID().uuidString)
        let staged = FileNaming.nfcFileURL(fsPath(staging) + "/" + target.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        } catch {
            throw DMGError.copyFailed
        }
        var placed = false
        defer { if !placed { discard(staging, trash: trash) } }

        do {
            try copy(app, staged)
        } catch let error as DMGError {
            throw error
        } catch {
            throw DMGError.copyFailed
        }
        if expectsSignature && !codesignPasses(staged) { throw DMGError.copyVerificationFailed }

        var trashed: URL?
        if replacing {
            do { trashed = try trash(target) } catch { throw DMGError.trashFailed }
        }
        let failure = renamex(staged, target, flags: UInt32(RENAME_EXCL))
        guard failure == 0 else {
            // 기존 앱을 이미 휴지통으로 보냈다면 되돌려 놓는다. 휴지통 경로가 없거나 되돌리지 못하면 그 사실을 알린다.
            if replacing {
                guard let trashed, renamex(trashed, target, flags: UInt32(RENAME_EXCL)) == 0 else {
                    throw DMGError.oldAppInTrash
                }
            }
            throw failure == EEXIST ? DMGError.exists : DMGError.copyFailed
        }
        placed = true
        rmdir(fsPath(staging))
        return target
    }

    /// `ditto` 는 심볼릭 링크·권한·확장 속성(격리 표시 포함)을 그대로 옮긴다.
    static func dittoCopy(_ source: URL, _ destination: URL) throws {
        let result = run("/usr/bin/ditto", [fsPath(source), fsPath(destination)], timeout: 900)
        if result.timedOut { throw DMGError.timedOut }
        guard result.succeeded else { throw DMGError.copyFailed }
    }

    private static func trashItem(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    private static func codesignPasses(_ app: URL) -> Bool {
        run(codesign, ["--verify", "--deep", "--strict", fsPath(app)], timeout: 180).succeeded
    }

    /// 실패한 설치의 임시 폴더를 정리한다. 안에 뭔가 있으면 지우지 않고 휴지통으로 보내고, 비었으면 `rmdir` 로 치운다.
    private static func discard(_ staging: URL, trash: (URL) throws -> URL?) {
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: fsPath(staging)), !contents.isEmpty {
            _ = try? trash(staging)
        }
        rmdir(fsPath(staging))
    }

    /// 대상 이름은 NFC 로 만든다(NFD 로 들어온 한글 이름 대비). 이미 있는지는 APFS 가 NFC/NFD 를 같게 보고 찾는다.
    private static func targetURL(for app: URL, in destination: URL) -> URL {
        FileNaming.nfcFileURL(fsPath(destination) + "/" + app.lastPathComponent.precomposedStringWithCanonicalMapping)
    }

    /// 깨진 심볼릭 링크도 "있음" 으로 본다.
    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return url.withUnsafeFileSystemRepresentation { $0.map { lstat($0, &info) == 0 } ?? false }
    }

    /// 0 이면 성공, 아니면 errno. `RENAME_EXCL` 은 대상이 이미 있으면 덮어쓰지 않고 `EEXIST` 로 실패한다.
    private static func renamex(_ from: URL, _ to: URL, flags: UInt32) -> Int32 {
        from.withUnsafeFileSystemRepresentation { f in
            to.withUnsafeFileSystemRepresentation { t in
                guard let f, let t else { return EINVAL }
                return renamex_np(f, t, flags) == 0 ? 0 : errno
            }
        }
    }

    /// 파일 시스템 표현 그대로의 경로 문자열(`URL.path` 와 달리 NFC/NFD 를 바꾸지 않는다).
    private static func fsPath(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path(percentEncoded: false)
    }

    // MARK: 외부 도구 실행

    struct ToolResult {
        var status: Int32
        var output: Data
        var timedOut: Bool
        var succeeded: Bool { status == 0 && !timedOut }
    }

    /// 도구를 부르고 끝나길 기다린다. `timeout` 을 넘기면 `terminate`, 1초 뒤에도 살아 있으면 `SIGKILL`. 표준 입력·오류는 비운다.
    /// 실행 자체를 못 하면 status -1.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval, captureOutput: Bool = false) -> ToolResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = captureOutput ? Pipe() : nil
        if let pipe { process.standardOutput = pipe } else { process.standardOutput = FileHandle.nullDevice }
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return ToolResult(status: -1, output: Data(), timedOut: false) }
        let reader = pipe.map { OutputReader($0.fileHandleForReading) }

        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 2)
            }
        }
        return ToolResult(status: process.isRunning ? -1 : process.terminationStatus, output: reader?.finish() ?? Data(), timedOut: timedOut)
    }

    /// 파이프를 끝까지 읽는다(꽉 차서 도구가 멈추는 일이 없게 도구가 도는 동안 따로 읽는다).
    private final class OutputReader: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let done = DispatchSemaphore(value: 0)

        init(_ handle: FileHandle) {
            DispatchQueue.global(qos: .utility).async { [self] in
                let chunk = (try? handle.readToEnd()) ?? nil
                lock.lock()
                data = chunk ?? Data()
                lock.unlock()
                done.signal()
            }
        }

        /// 도구가 끝난 뒤 남은 출력을 잠깐(1초) 기다려 가져온다. 손자 프로세스가 파이프를 쥐고 있으면 못 받은 채 돌려준다.
        func finish() -> Data {
            _ = done.wait(timeout: .now() + 1)
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }
}
