// Ported from wxtsky/CodeIsland @03c77e9 Sources/CodeIslandCore/ClaudeDesktopCodeSession.swift (MIT)
import Foundation

/// 데스크탑 앱의 Code 세션 하나로 가는 링크. 훅의 `session_id`(CLI id)는 받지 않고 데스크탑이 정한 `local_…` 만 받는다.
public enum ClaudeDeepLink {
    /// Claude 데스크탑 앱. 링크를 못 열거나 id 가 없으면 이 앱만 앞으로 가져온다.
    public static let bundleId = "com.anthropic.claudefordesktop"

    /// `claude://code/continue?session=<id>`. id 가 `^local_[A-Za-z0-9-]{1,64}$` 가 아니면 nil(추측한 URL 을 열지 않는다).
    public static func url(hostSessionId: String) -> URL? {
        let prefix = "local_"
        guard hostSessionId.hasPrefix(prefix) else { return nil }
        let body = hostSessionId.dropFirst(prefix.count)
        guard (1...64).contains(body.count),
              body.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") })
        else { return nil }
        return URL(string: "claude://code/continue?session=\(hostSessionId)")
    }
}
