/// 같은 노치 자리를 쓰는 다른 앱 감지. 감지만 하고 종료시키지 않는다.
public enum Coexistence {
    public static let knownNotchApps: [String: String] = [
        "com.cshariq.sapphire": "Sapphire",
        "theboringteam.boringnotch": "boringNotch",
    ]

    /// 실행 중인 번들 ID 중 알려진 노치 앱의 표시 이름(중복 없이 정렬).
    public static func conflicts(running: [String]) -> [String] {
        Set(running.compactMap { knownNotchApps[$0] }).sorted()
    }

    /// 스펙 §9 의 "노치에 한 번 알림" 문구. 직전 목록에 없던 앱이 나타났을 때만(시작 시 이미 떠 있던 것 포함) 돌려준다.
    /// 날개는 글자 길이에 맞춰지지만 상한(`NotchLayout.wingMaxContentWidth`, 140 pt)을 넘으면 말줄임되므로 짧게 쓴다. 자세한 문구는 메뉴의 경고 줄에 있다.
    public static func notice(previous: [String], current: [String], warn: Bool) -> String? {
        let appeared = current.filter { !previous.contains($0) }
        guard warn, !appeared.isEmpty else { return nil }
        return appeared.count == 1 ? String(localized: "\(appeared[0]) 겹침") : String(localized: "노치 앱 \(appeared.count)개 겹침")
    }
}
