import Darwin
import Foundation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/App Settings/AppStorageModels.swift (AGPL-3.0), `StorageDeletionPolicy`:
//   · 지우기 직전에 종류·inode·수정 시각·크기를 스캔 때 값과 다시 비교한다(`revalidationReason`).
//   · 스캔한 폴더 안의 항목만 허용한다(`rejectionReason(for:within:)` 의 범위 검사, 링크를 푼 경로의 접두 비교).
//   · 홈 밖은 전부 거부하고(`isProtectedLocation` 이 `return true` 로 끝남) 예외는 볼륨 루트가 아닌 /Volumes 아래뿐, 홈 루트와 홈의 표준 폴더 자체는 거부.
//   · 민감 위치 목록(`isSensitiveLocation`: ~/Library 의 Keychains·Mail·Messages·Accounts·Cookies·MobileSync, *.photoslibrary).
//   Sapphire 에서 "주의"로만 분류하던 Mobile Documents·CloudStorage 는 여기서는 거부로 올렸고, 홈 바로 아래 점(.) 항목(.ssh·.gnupg …)은 통째로 거부한다(Sapphire 에는 없는 규칙).
//   영구 삭제 경로·캐시 안전도 분류는 가져오지 않았다(휴지통 이동만). 코드는 새로 썼다.

public enum Revalidation: Equatable, Sendable {
    /// 스캔 때와 같다.
    case ok
    /// 스캔 뒤 바뀌었거나(종류·inode·수정 시각·크기) 확인할 수 없다.
    case changed
    case missing
}

public enum DeletionError: Error, Equatable, Sendable {
    case protected
    /// 스캔한 폴더(roots) 의 안쪽이 아니다.
    case outsideScope
    case changed
    case missing
}

/// `moveToTrash` 결과 집계. 건너뛴 이유별 개수를 따로 센다.
public struct TrashSummary: Equatable, Sendable {
    public var moved = 0
    public var movedBytes: Int64 = 0
    public var skippedChanged = 0
    public var skippedMissing = 0
    /// 보호 경로이거나 스캔 범위 밖이라 건너뜀.
    public var skippedProtected = 0
    /// `trashItem` 자체가 실패한 경우.
    public var failed = 0

    public init(moved: Int = 0, movedBytes: Int64 = 0, skippedChanged: Int = 0, skippedMissing: Int = 0, skippedProtected: Int = 0, failed: Int = 0) {
        self.moved = moved
        self.movedBytes = movedBytes
        self.skippedChanged = skippedChanged
        self.skippedMissing = skippedMissing
        self.skippedProtected = skippedProtected
        self.failed = failed
    }
}

public enum DeletionPolicy {
    /// 지우기 직전의 다시 확인. 파일은 크기, 폴더는 안쪽까지 다시 합산한 크기가 스캔 때와 같아야 `.ok`.
    /// 폴더 합산은 오래 걸릴 수 있어 합산 뒤에 종류·inode·수정 시각을 한 번 더 본다.
    public static func revalidate(_ item: ScannedItem) -> Revalidation {
        guard let path = StorageScanner.fileSystemPath(item.url) else { return .changed }
        switch identity(of: item, at: path) {
        case .ok: break
        case let other: return other
        }
        guard StorageScanner.allocatedBytes(atPath: path, isCancelled: { false }) == item.allocatedSize else { return .changed }
        return identity(of: item, at: path)
    }

    /// 종류·inode·수정 시각이 스캔 때와 같은지(`lstat`, 링크는 따라가지 않는다).
    private static func identity(of item: ScannedItem, at path: String) -> Revalidation {
        var status = stat()
        if lstat(path, &status) != 0 { return errno == ENOENT || errno == ENOTDIR ? .missing : .changed }
        let type = status.st_mode & S_IFMT
        guard type == S_IFDIR || type == S_IFREG,
              StorageScanner.isDirectory(status) == item.isDirectory,
              UInt64(status.st_ino) == item.inode,
              StorageScanner.modified(status) == item.modified else { return .changed }
        return .ok
    }

    /// 항목마다 범위·보호 검사(`rejection`) → `revalidate` → `.ok` 일 때만 `FileManager.trashItem`. 같은 id 는 한 번만 처리한다.
    /// `roots` 는 스캔한 폴더들이고 항목은 그 안쪽이어야 한다(`roots` 가 비면 전부 거부). 영구 삭제(`removeItem`·`unlink`)는 어디에도 쓰지 않는다. 결과 순서는 입력 순서.
    /// `trash` 는 시험이 가짜 휴지통(임시 폴더)으로 바꿔 끼운다. 휴지통에 들어간 주소(모르면 nil)를 돌려준다.
    public static func moveToTrash(_ items: [ScannedItem], within roots: [URL], home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                   trash: (URL) throws -> URL? = { url in
                                       var trashed: NSURL?
                                       try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
                                       return trashed as URL?
                                   })
        -> [(ScannedItem, Result<URL, Error>)] {
        var seen = Set<String>()
        var results: [(ScannedItem, Result<URL, Error>)] = []
        for item in items where seen.insert(item.id).inserted {
            if let reason = rejection(for: item, within: roots, home: home) { results.append((item, .failure(reason))); continue }
            switch revalidate(item) {
            case .missing: results.append((item, .failure(DeletionError.missing)))
            case .changed: results.append((item, .failure(DeletionError.changed)))
            case .ok:
                // 다시 확인과 옮기기 사이에 바뀐 것을 한 번 더 거른다(값싼 lstat).
                guard let path = StorageScanner.fileSystemPath(item.url), identity(of: item, at: path) == .ok else {
                    results.append((item, .failure(DeletionError.changed)))
                    continue
                }
                do {
                    results.append((item, .success(try trash(item.url) ?? item.url)))
                } catch {
                    results.append((item, .failure(error)))
                }
            }
        }
        return results
    }

    public static func summarize(_ results: [(ScannedItem, Result<URL, Error>)]) -> TrashSummary {
        var summary = TrashSummary()
        for (item, result) in results {
            switch result {
            case .success:
                summary.moved += 1
                summary.movedBytes += item.allocatedSize
            case .failure(let error):
                switch error as? DeletionError {
                case .changed?: summary.skippedChanged += 1
                case .missing?: summary.skippedMissing += 1
                case .protected?, .outsideScope?: summary.skippedProtected += 1
                case nil: summary.failed += 1
                }
            }
        }
        return summary
    }

    // MARK: 범위·보호 경로

    /// 옮길 수 없는 이유(범위 밖 → 보호 순). nil 이면 이 검사는 통과(다시 확인은 따로).
    public static func rejection(for item: ScannedItem, within roots: [URL],
                                 home: URL = FileManager.default.homeDirectoryForCurrentUser) -> DeletionError? {
        if hasDotComponents(item.url) { return .protected }
        if !isWithin(item.url, roots: roots) { return .outsideScope }
        if isProtected(item.url, home: home) { return .protected }
        return nil
    }

    /// 링크를 푼 경로가 어느 `roots` 의 **진짜 안쪽**(자기 자신 제외)인지. 구성 요소 단위로 정확히(대소문자 포함) 비교한다.
    public static func isWithin(_ url: URL, roots: [URL]) -> Bool {
        let path = resolvedComponents(url)
        return roots.contains { root in
            let base = resolvedComponents(root)
            return path.count > base.count && path.starts(with: base)
        }
    }

    private static let protectedHomeFolders: Set<String> = ["library", "desktop", "documents", "downloads", "movies", "music", "pictures", "public", "applications"]
    /// `~/Library` 아래에서 통째로 거부하는 경로(소문자). 첫 줄은 Sapphire 의 민감 목록, 둘째 줄(iCloud Drive·OneDrive 등 동기화 폴더)은
    /// 여기서 더했다. 셋째 줄은 앱 데이터 통(Sapphire 가 "주의"로 두던 Containers·Group Containers 포함)과 주소록, 이 앱의 저장소(암호화한
    /// 클립보드 기록·선반 복사본): 실행 중인 앱이 빈 통을 다시 만들어 '되돌려놓기'가 이름 충돌로 막힌다.
    private static let sensitiveLibraryPaths: [[String]] = [
        ["keychains"], ["mail"], ["messages"], ["accounts"], ["cookies"], ["application support", "mobilesync"],
        ["mobile documents"], ["cloudstorage"],
        ["containers"], ["group containers"], ["safari"], ["calendars"], ["application support", "addressbook"],
        ["application support", "achird notch"],
    ]

    /// 항상 거부하는 경로. 기본이 거부이고 아래만 예외로 허용한다.
    ///  · 홈 안: 홈 루트, 홈의 표준 폴더 자체(`~/Library` · `~/Downloads` …), 홈 바로 아래 점(.) 항목과 그 안쪽(`.ssh` `.gnupg` `.Trash` …),
    ///    `~/Library` 의 민감 경로, `*.photoslibrary` 안은 거부. 나머지(`~/Library/Caches/<앱>`, `~/Downloads/<파일>`)는 허용.
    ///  · 홈 밖: 전부 거부(`/System` `/Library` `/Applications` `/etc` `/private` `/Users` 의 다른 사용자 …). 예외는 홈과 다른 볼륨의
    ///    `/Volumes/<볼륨>/<항목>`(볼륨 루트·그 바로 아래 점 항목·`*.photoslibrary` 는 거부). 볼륨을 확인하지 못하면 거부.
    /// 링크는 푼 경로로 판정하고 대소문자는 구분하지 않는다(과하게 막는 쪽이 안전).
    public static func isProtected(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        if hasDotComponents(url) { return true }
        // 링크를 풀기 전의 경로도 따로 본다: `~/Library/Mail` 이라는 이름의 링크가 다른 곳을 가리켜도 그 이름은 민감 경로다.
        if homeRuleProtects(url.standardizedFileURL.pathComponents.map { $0.lowercased() },
                            home: home.standardizedFileURL.pathComponents.map { $0.lowercased() }) { return true }
        let actual = resolvedComponents(url)
        let path = actual.map { $0.lowercased() }
        let homePath = resolvedComponents(home).map { $0.lowercased() }
        if path == homePath { return true }
        if path.starts(with: homePath) { return homeRuleProtects(path, home: homePath) }
        // 홈 밖: /Volumes/<볼륨>/<항목> 만 예외.
        guard path.count >= 4, path[1] == "volumes" else { return true }
        if path[3].hasPrefix(".") || path.contains(where: { $0.hasSuffix(".photoslibrary") }) { return true }
        var volume = stat(), homeStatus = stat()
        let volumePath = "/" + actual[1...2].joined(separator: "/")
        let homePathString = "/" + resolvedComponents(home).dropFirst().joined(separator: "/")
        guard stat(volumePath, &volume) == 0, stat(homePathString, &homeStatus) == 0 else { return true }
        return volume.st_dev == homeStatus.st_dev
    }

    /// 경로(소문자 구성 요소)가 홈 안이면서 보호 규칙에 걸리는지. 홈 밖이면 false(그 판단은 호출한 쪽이 한다).
    /// 민감 경로의 **조상**(`~/Library/Application Support` 는 안에 MobileSync 가 있다)도 막아, 폴더째 체크해 옮기는 길을 없앤다.
    private static func homeRuleProtects(_ path: [String], home: [String]) -> Bool {
        guard path.count > home.count, path.starts(with: home) else { return path == home }
        let relative = Array(path.dropFirst(home.count))
        if relative[0].hasPrefix(".") { return true }
        if relative.count == 1, protectedHomeFolders.contains(relative[0]) { return true }
        if relative.contains(where: { $0.hasSuffix(".photoslibrary") }) { return true }
        if relative[0] == "library" {
            let rest = relative.dropFirst()
            if sensitiveLibraryPaths.contains(where: { rest.starts(with: $0) || $0.starts(with: rest) }) { return true }
        }
        return false
    }

    /// `.` 이나 `..` 구성 요소가 든 경로는 표준화하면 다른 곳이 되므로 처음부터 거부한다.
    private static func hasDotComponents(_ url: URL) -> Bool {
        url.pathComponents.contains { $0 == ".." || $0 == "." }
    }

    private static func resolvedComponents(_ url: URL) -> [String] {
        url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    }
}
