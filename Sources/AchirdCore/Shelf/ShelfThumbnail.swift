import Foundation
import UniformTypeIdentifiers

/// 선반 칸에 실제 미리보기(썸네일)를 요청해도 되는지. OneDrive·iCloud 의 자리표시(dataless) 파일은 내용을 읽는 순간
/// 파일 제공자가 내려받으므로 요청하지 않고 아이콘으로 둔다. 판정은 메타데이터(`stat`)만 읽어 내려받기를 일으키지 않는다.
public enum ShelfThumbnail {
    /// `stat` 의 `st_flags` 에 `SF_DATALESS` 가 없으면 요청해도 된다.
    public static func allows(statFlags: UInt32) -> Bool { statFlags & StorageScanner.datalessFlag == 0 }

    /// 30 pt 칸에 줄여도 알아볼 수 있는 종류인가. 글 파일의 첫 장은 새하얀 네모로만 보여 종류 아이콘이 낫다.
    public static func isLegible(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return true }
        return !type.conforms(to: .text) || type.conforms(to: .image)
    }

    /// 요청해도 되면 캐시 키(경로 + 수정 시각, 파일이 고쳐지면 바뀐다), 아니면 nil(없음·읽을 수 없음·자리표시).
    public static func cacheKey(fileAt url: URL) -> String? {
        var st = stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { stat($0, &st) } }) == 0,
              allows(statFlags: st.st_flags) else { return nil }
        return "\(url.path(percentEncoded: false))|\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
    }
}
