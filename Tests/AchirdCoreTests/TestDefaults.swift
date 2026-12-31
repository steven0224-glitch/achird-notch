import Foundation
import XCTest

extension XCTestCase {
    /// 시험용 UserDefaults 묶음. 이름을 절대 경로(임시 폴더 안 `achird.test.<name>.<UUID>`)로 주면 plist 가 `~/Library/Preferences` 가
    /// 아니라 그 경로에 생긴다. 예전에는 UUID 묶음마다 빈 plist 가 사용자 Preferences 폴더에 남아 실행할 때마다 쌓였다
    /// (`removePersistentDomain` 은 내용만 비우고, 비운 뒤 파일을 지워도 cfprefsd 가 늦게 다시 쓴다). 끝나면 도메인을 비우고 파일을 지운다.
    func makeTestDefaults(_ name: String) throws -> UserDefaults {
        let dir = FileManager.default.temporaryDirectory.appending(path: "achird-test-defaults", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = dir.appending(path: "achird.test.\(name).\(UUID().uuidString)").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(atPath: suite + ".plist")
        }
        return defaults
    }
}
