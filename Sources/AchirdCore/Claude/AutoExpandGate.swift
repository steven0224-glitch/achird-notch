/// Claude 앱을 보고 있으면 같은 승인 창이 앞에 떠 있으므로 노치를 스스로 펼치지 않는다.
/// 답하지 않은 채 다른 앱으로 옮기면 그때 펼친다.
public struct AutoExpandGate: Sendable {
    private var waiting = false
    public init() {}

    /// 요청이 왔다. 지금 펼쳐도 되면 true.
    public mutating func arrived(front: String?) -> Bool {
        waiting = front == ClaudeDeepLink.bundleId
        return !waiting
    }

    /// 다른 앱이 앞으로 왔다. 미뤄 둔 펼침을 지금 할 때면 true. 화면이 잠길 때 오는 loginwindow 는 옮긴 것이 아니다.
    public mutating func activated(_ app: String?) -> Bool {
        guard waiting, app != ClaudeDeepLink.bundleId, app != "com.apple.loginwindow" else { return false }
        waiting = false
        return true
    }

    /// 기다리는 요청이 없어졌다.
    public mutating func cleared() { waiting = false }
}
