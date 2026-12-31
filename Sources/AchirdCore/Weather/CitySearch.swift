import Foundation

/// 지오코딩 결과 한 건: 설정에 저장할 `city` 와, 같은 이름을 가려 보일 "지역, 나라" 문자열.
public struct GeocodeResult: Equatable, Sendable {
    public var city: City
    public var region: String

    public init(city: City, region: String) {
        self.city = city
        self.region = region
    }
}

public enum GeocodeDecision: Equatable, Sendable {
    case found
    case retry(language: String)
    case noMatch(hint: String)
}

/// 한 번 검색한 뒤 무엇을 할지. Open-Meteo 지오코딩은 `language=ko` 에서 결과가 0건인 이름이 있어(예: "서울" 은 0건, "Seoul"·"부산" 은 나옴)
/// 한 번만 `language=en` 으로 다시 묻고, 그래도 0건이면 안내 문구를 보인다.
public func geocodeDecision(resultCount: Int, language: String) -> GeocodeDecision {
    if resultCount > 0 { return .found }
    return language == "ko" ? .retry(language: "en") : .noMatch(hint: String(localized: "영문 도시명으로 검색해 보세요"))
}

public enum CitySearchOutcome: Equatable, Sendable {
    case results([GeocodeResult])
    case noMatch(hint: String)
    /// 두 글자 미만(API 가 빈 결과를 돌려준다) — 요청을 보내지 않았다.
    case tooShort
    /// 네트워크 또는 응답 해석 실패.
    case failed
}

/// 도시 이름으로 찾는다. 요청은 Open-Meteo 지오코딩 호스트로 이름만 보내고, 호스트는 `OpenMeteo.isAllowed` 로 다시 확인한다.
public func searchCities(_ query: String, language: String = "ko", fetch: @Sendable (URL) async throws -> Data) async -> CitySearchOutcome {
    let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard name.count >= 2 else { return .tooShort }
    var language = language
    while true {
        let url = OpenMeteo.geocodeURL(query: name, language: language)
        guard OpenMeteo.isAllowed(url), let data = try? await fetch(url),
              let results = try? OpenMeteo.decodeGeocodeResults(data) else { return .failed }
        switch geocodeDecision(resultCount: results.count, language: language) {
        case .found: return .results(results)
        case .retry(let next): language = next
        case .noMatch(let hint): return .noMatch(hint: hint)
        }
    }
}
