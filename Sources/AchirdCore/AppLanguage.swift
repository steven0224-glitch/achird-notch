import Foundation

/// 앱이 지금 보이는 언어. 문구는 한국어가 키이고 `Resources/Localizable.xcstrings` 가 영어를 준다.
public enum AppLanguage {
    public static let isKorean = Bundle.main.preferredLocalizations.first.map { $0.hasPrefix("ko") } ?? true
    /// 문장에 넣는 날짜·시각. 문장과 같은 언어로 써야 "Resets 오전 3:19" 처럼 섞이지 않는다.
    public static let locale = Locale(identifier: isKorean ? "ko_KR" : "en_US")
}
