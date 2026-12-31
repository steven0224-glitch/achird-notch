import Foundation

/// 메뉴의 "다시 시작": 이 프로세스가 끝나기를 기다렸다가 같은 앱을 다시 띄우는 `/bin/sh` 인자.
/// 두 인스턴스가 동시에 떠서 저장 파일·메뉴바 아이콘이 겹치지 않게, 새 실행은 옛 프로세스가 사라진 뒤에 한다.
public enum Relaunch {
    /// `$1` 이 살아 있는 동안 최대 10초 기다린 뒤 나머지 인자를 실행한다. 경로는 위치 인자로만 받는다(공백·따옴표 안전).
    public static let waitThenRun = #"n=0; while kill -0 "$1" 2>/dev/null && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n+1)); done; shift; exec "$@""#

    /// .app 번들이면 `open` 으로 열고, 번들이 아니면(개발 중 `swift run`) 실행 파일을 바로 띄운다. 둘 다 없으면 nil.
    public static func shellArguments(pid: Int32, bundleURL: URL, executableURL: URL?) -> [String]? {
        let target: [String]
        if bundleURL.pathExtension == "app" {
            target = ["/usr/bin/open", bundleURL.path]
        } else if let executableURL {
            target = [executableURL.path]
        } else {
            return nil
        }
        return ["-c", waitThenRun, "sh", String(pid)] + target
    }
}
