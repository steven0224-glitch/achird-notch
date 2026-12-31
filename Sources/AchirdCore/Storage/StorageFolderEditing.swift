import Foundation

extension StorageFolders {
    /// 설정에 저장하는 표기: 홈 안이면 `~` / `~/…`, 아니면 절대 경로. 문자열만 다루며 파일 시스템을 보지 않는다.
    public static func abbreviate(_ url: URL, home: URL) -> String {
        let path = url.standardizedFileURL.path
        let base = home.standardizedFileURL.path
        if path == base { return "~" }
        if path.hasPrefix(base + "/") { return "~/" + path.dropFirst(base.count + 1) }
        return path
    }

    /// `raw` 에 폴더를 더한 목록. 이미 같은 폴더가 있으면(표기가 달라도 표준화한 경로가 같으면) nil.
    /// 사용자가 더한 폴더도 그냥 하나의 스캔 루트다 — 지우기 범위·보호 판정은 `DeletionPolicy` 가 따로 한다.
    public static func adding(_ url: URL, to raw: [String], home: URL) -> [String]? {
        let existing = Set(resolve(raw, home: home).map(\.path))
        guard !existing.contains(url.standardizedFileURL.path) else { return nil }
        return raw + [abbreviate(url, home: home)]
    }
}
