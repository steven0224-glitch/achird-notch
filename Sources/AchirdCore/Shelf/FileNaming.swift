import Foundation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Dropbox/UniqueFileName.swift (AGPL-3.0):
//   이름이 비어 있으면 대체 이름을 쓰고, 확장자가 없으면 점을 붙이지 않으며, 있는 이름이면 2 부터 번호를 올리는 구조.
//   번호 앞 구분자를 공백 대신 "-" 로, 접미사(suffix)와 NFC 정규화를 더했다.

/// 같은 폴더의 기존 파일을 덮어쓰지 않는 이름 짓기.
public enum FileNaming {
    /// `<base><suffix>.<ext>`, 이미 있으면 `<base><suffix>-2.<ext>`, `-3`… . 이름은 NFC 로 정규화한다(NFD 로 들어온 한글 대비).
    /// 실측(macOS 27.2): `appendingPathComponent`·`URL(fileURLWithPath:)` 는 이름을 NFD 로 바꾸므로
    /// 파일 시스템 표현 바이트로 URL 을 만든다. 이 URL 로 `Data.write`·`copyfile` 하면 NFC 이름이 그대로 남는다
    /// (`FileManager.copyItem`·`createFile(atPath:)` 는 다시 NFD 로 바꾼다).
    public static func uniqueURL(in dir: URL, base: String, ext: String, suffix: String? = nil) -> URL {
        let stem = ((base.isEmpty ? String(localized: "이름 없음") : base) + (suffix ?? "")).precomposedStringWithCanonicalMapping
        let ext = ext.precomposedStringWithCanonicalMapping
        func name(_ n: Int?) -> String {
            let s = n.map { "\(stem)-\($0)" } ?? stem
            return ext.isEmpty ? s : "\(s).\(ext)"
        }
        func exists(_ n: Int?) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(name(n)).path) }
        var n: Int? = nil
        if exists(nil) {
            n = 2
            while exists(n) { n! += 1 }
        }
        return nfcFileURL(dir.path + "/" + name(n))
    }

    static func nfcFileURL(_ path: String) -> URL {
        path.withCString { URL(fileURLWithFileSystemRepresentation: $0, isDirectory: false, relativeTo: nil) }
    }
}
