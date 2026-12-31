import Foundation

/// 날씨 카드 배경에 그릴 하늘. 예보 값에서 무엇을 얼마나 보일지만 정하고, 그리기는 앱 쪽이 맡는다.
public struct WeatherScene: Equatable, Sendable {
    /// 구름이 덮은 정도(0 맑음 … 1 흐림).
    public var cloud: Double
    /// 비·눈의 세기(0 없음 … 1 강함).
    public var rain: Double
    public var snow: Double
    public var fog: Bool
    public var thunder: Bool
    public var hail: Bool
    /// 해가 지평선에서 떨어진 분. 낮이면 양수, 밤이면 음수. 하늘을 매분 다시 짓지 않게 3분씩 묶고, 한낮·한밤은 ±90 으로 같다.
    public var sun: Double
    /// 바람이 미는 쪽과 세기(-1 왼쪽 … 1 오른쪽). 서풍이면 오른쪽으로 흐른다.
    public var wind: Double

    public init(code: Int, isDay: Bool, sunMinutes: Double? = nil, windSpeed: Double? = nil, windDirection: Double? = nil, cloudCover: Double? = nil) {
        var cloud = 1.0, rain = 0.0, snow = 0.0
        switch code {
        case 0: cloud = 0
        case 1: cloud = 0.2
        case 2: cloud = 0.45
        case 51, 56: rain = 0.12
        case 53: rain = 0.2
        case 55, 57: rain = 0.3
        case 61, 66: rain = 0.4
        case 80: (cloud, rain) = (0.6, 0.45)
        case 63, 81: rain = 0.65
        case 65, 67, 82: rain = 1
        case 95: rain = 0.7
        case 96, 99: rain = 0.9
        case 71, 85: snow = 0.35
        case 73: snow = 0.65
        case 77: snow = 0.5
        case 75, 86: snow = 1
        default: break // 3 흐림, 45·48 안개, 모르는 코드
        }
        // 맑음·구름 조금은 실제 구름양으로 세분한다. 문구와 어긋나지 않게 코드가 뜻하는 범위 안에서만.
        if let cover = cloudCover {
            switch code {
            case 0: cloud = min(max(cover / 100, 0), 0.12)
            case 1: cloud = min(max(cover / 100, 0.12), 0.3)
            case 2: cloud = min(max(cover / 100, 0.3), 0.6)
            default: break
            }
        }
        self.cloud = cloud
        self.rain = rain
        self.snow = snow
        fog = code == 45 || code == 48
        thunder = (95 ... 99).contains(code)
        hail = code == 96 || code == 99
        sun = sunMinutes.map { (min(max($0, -90), 90) / 3).rounded() * 3 } ?? (isDay ? 90 : -90)
        // 기상 풍향은 불어오는 쪽이다. 40 km/h 에서 가장 세게 흐른다.
        let side = windDirection.map { -sin($0 * .pi / 180) } ?? 0.4
        wind = side * min(max(windSpeed ?? 10, 0) / 40, 1)
    }

    public init(_ f: Forecast, at now: Date) {
        self.init(code: f.weatherCode, isDay: f.isDay, sunMinutes: f.sunMinutes(at: now), windSpeed: f.windSpeed, windDirection: f.windDirection, cloudCover: f.cloudCover)
    }

    /// 달의 위상(0 삭 … 0.5 보름 … 1 다시 삭). 평균 삭망월로 셈해 하루 안쪽으로 맞는다.
    public static func moonPhase(at date: Date) -> Double {
        let newMoon = 947_182_440.0 // 2000-01-06 18:14 UTC
        let age = (date.timeIntervalSince1970 - newMoon) / 86400 / 29.530588853
        return age - age.rounded(.down)
    }
}
