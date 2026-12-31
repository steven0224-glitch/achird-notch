import Darwin
import Foundation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/App Settings/AppStorageModels.swift (AGPL-3.0):
//   `DirectorySize.measure` 의 `fts_open(FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR)` 순회와 하드링크를 한 번만 세는 규칙,
//   `StoragePOSIXFileStatus.isDataless`(`st_flags & SF_DATALESS`) 로 iCloud 자리표시 파일을 크기 0 으로 건너뛰는 규칙,
//   `StorageCapacityPresentation` 의 용량 키(volumeTotalCapacity · volumeAvailableCapacityForImportantUsage).
//   카테고리 분류·중복 파일 해시·인사이트·캐시는 가져오지 않았다. 코드는 새로 썼다.

public struct VolumeCapacity: Equatable, Sendable {
    public var total: Int64
    public var availableImportant: Int64
    public var used: Int64 { max(0, total - availableImportant) }

    public init(total: Int64, availableImportant: Int64) {
        self.total = total
        self.availableImportant = availableImportant
    }
}

public enum StorageError: Error, Equatable, Sendable { case capacityUnavailable }

/// `url` 가 있는 볼륨의 전체 용량과 "중요한 용도로 쓸 수 있는" 여유 공간(지울 수 있는 캐시·스냅샷 포함, Finder 가 보여 주는 값).
public func volumeCapacity(for url: URL) throws -> VolumeCapacity {
    let values = try url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
    guard let total = values.volumeTotalCapacity, total > 0,
          let important = values.volumeAvailableCapacityForImportantUsage else { throw StorageError.capacityUnavailable }
    return VolumeCapacity(total: Int64(total), availableImportant: min(Int64(total), max(0, important)))
}

/// 메인 밖에서 읽고 마지막 요청의 결과만 메인에 넘긴다. 느린 볼륨에서 늦게 온 옛 값이 새 값을 덮지 않게.
@MainActor
public final class LatestRead {
    private var latest = 0

    public init() {}

    @discardableResult
    public func load<T: Sendable>(_ read: @escaping @Sendable () -> T, apply: @escaping @MainActor (T) -> Void) -> Task<Void, Never> {
        latest += 1
        let ticket = latest
        return Task {
            let value = await Task.detached(priority: .userInitiated, operation: read).value
            if ticket == latest { apply(value) }
        }
    }
}

public struct ScannedItem: Equatable, Sendable, Identifiable {
    /// 경로 문자열(같은 항목은 어느 스캔에서든 같은 id).
    public var id: String
    public var url: URL
    public var allocatedSize: Int64
    public var inode: UInt64
    public var modified: Date
    public var isDirectory: Bool

    public init(id: String, url: URL, allocatedSize: Int64, inode: UInt64, modified: Date, isDirectory: Bool) {
        self.id = id
        self.url = url
        self.allocatedSize = allocatedSize
        self.inode = inode
        self.modified = modified
        self.isDirectory = isDirectory
    }
}

public enum StorageScanner {
    /// `SF_DATALESS`(sys/stat.h): 내용이 iCloud 등에만 있는 자리표시 파일·폴더.
    static let datalessFlag: UInt32 = 0x4000_0000

    /// `root` 아래를 `depth` 단계까지 내려가 그 단계의 항목(파일·폴더) 하나하나의 디스크 점유 크기를 합산해 큰 순서로 돌려준다.
    /// `depth` 1 은 루트의 자식, 2 는 자식 폴더의 자식(파일은 단계 1 에서 이미 항목). 심볼릭 링크와 특수 파일은 목록에 넣지 않고 따라가지도 않는다.
    /// 취소되면 그때까지 끝난 항목만 돌려주지 않고 빈 배열을 돌려준다(일부만 잰 크기가 목록에 섞이지 않게).
    /// `progress(done, total)` 은 항목 하나를 잴 때마다 불린다. 호출한 스레드에서 동기로 돈다.
    public static func scan(root: URL, depth: Int = 1, isCancelled: () -> Bool,
                            progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) -> [ScannedItem] {
        guard let rootPath = fileSystemPath(root) else { return [] }
        var candidates: [(path: String, status: stat)] = []
        collect(rootPath, level: 1, depth: max(1, depth), into: &candidates, isCancelled: isCancelled)
        var items: [ScannedItem] = []
        for (index, candidate) in candidates.enumerated() {
            if isCancelled() { return [] }
            guard let size = allocatedBytes(atPath: candidate.path, isCancelled: isCancelled) else { return [] }
            items.append(ScannedItem(id: URL(filePath: candidate.path).path, url: URL(filePath: candidate.path),
                                     allocatedSize: size, inode: UInt64(candidate.status.st_ino),
                                     modified: modified(candidate.status), isDirectory: isDirectory(candidate.status)))
            progress(index + 1, candidates.count)
        }
        return items.sorted { $0.allocatedSize != $1.allocatedSize ? $0.allocatedSize > $1.allocatedSize : $0.id < $1.id }
    }

    // MARK: 후보 모으기

    private static func collect(_ dir: String, level: Int, depth: Int, into out: inout [(path: String, status: stat)],
                                isCancelled: () -> Bool) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        for name in names {
            if isCancelled() { return }
            let path = dir + "/" + name
            guard let status = lstatus(path) else { continue }
            let type = status.st_mode & S_IFMT
            if type == S_IFDIR {
                if level < depth { collect(path, level: level + 1, depth: depth, into: &out, isCancelled: isCancelled) }
                else { out.append((path, status)) }
            } else if type == S_IFREG {
                out.append((path, status))
            }
        }
    }

    // MARK: 크기

    private struct FileKey: Hashable { let device: Int32; let inode: UInt64 }

    /// `path` 아래(자기 포함)의 디스크 점유 바이트. `FTS_XDEV` 로 다른 볼륨은 들어가지 않는다. 취소되면 nil.
    /// 같은 하드링크는 한 번만 세고, 내용이 없는(dataless) 파일·폴더는 0 으로 건너뛴다. 읽을 수 없는 곳은 건너뛴다.
    static func allocatedBytes(atPath path: String, isCancelled: () -> Bool) -> Int64? {
        guard let cPath = strdup(path) else { return 0 }
        defer { free(cPath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let stream = paths.withUnsafeMutableBufferPointer({ fts_open($0.baseAddress, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) }) else { return 0 }
        defer { fts_close(stream) }

        var total: Int64 = 0
        var seen = Set<FileKey>()
        var rootDevice: Int32?
        while let entry = fts_read(stream) {
            if isCancelled() { return nil }
            let info = entry.pointee.fts_info
            if info == FTS_DP { continue }
            if info == FTS_DNR || info == FTS_ERR || info == FTS_NS || info == FTS_DC {
                if info == FTS_DNR || info == FTS_DC { fts_set(stream, entry, FTS_SKIP) }
                continue
            }
            guard let statPointer = entry.pointee.fts_statp else { continue }
            let status = statPointer.pointee
            if rootDevice == nil { rootDevice = status.st_dev }
            if status.st_dev != rootDevice {
                if info == FTS_D { fts_set(stream, entry, FTS_SKIP) }
                continue
            }
            if status.st_flags & datalessFlag != 0 {
                if info == FTS_D { fts_set(stream, entry, FTS_SKIP) }
                continue
            }
            if info != FTS_D, status.st_nlink > 1, !seen.insert(FileKey(device: status.st_dev, inode: UInt64(status.st_ino))).inserted { continue }
            total += Int64(status.st_blocks) * 512
        }
        return total
    }

    // MARK: stat

    static func fileSystemPath(_ url: URL) -> String? {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } }
    }

    static func lstatus(_ path: String) -> stat? {
        var status = stat()
        return lstat(path, &status) == 0 ? status : nil
    }

    static func isDirectory(_ status: stat) -> Bool { status.st_mode & S_IFMT == S_IFDIR }

    static func modified(_ status: stat) -> Date {
        Date(timeIntervalSince1970: Double(status.st_mtimespec.tv_sec) + Double(status.st_mtimespec.tv_nsec) / 1_000_000_000)
    }
}

/// 설정의 스캔 폴더 문자열(`~/Downloads` 처럼 글자 그대로의 `~` 포함)을 실제 폴더 URL 로 바꾼다.
public enum StorageFolders {
    /// 앞뒤 공백 제거 → `~` / `~/…` 는 `home` 기준으로 펼침 → 절대 경로만 남김(상대 경로·빈 문자열은 버림) → 표준화 → 중복 제거(순서 유지).
    public static func resolve(_ raw: [String], home: URL) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for entry in raw {
            let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            let expanded: String
            if text == "~" { expanded = home.path }
            else if text.hasPrefix("~/") { expanded = home.path + "/" + text.dropFirst(2) }
            else { expanded = text }
            guard expanded.hasPrefix("/") else { continue }
            let url = URL(filePath: expanded).standardizedFileURL
            if seen.insert(url.path).inserted { result.append(url) }
        }
        return result
    }
}
