import Foundation

// Open-Meteo 요청 필드(current/hourly/daily 이름)와 WMO 코드 → SF Symbol 대응은 아래 소스를 참고했다.
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Weather/OpenMeteoService.swift, Sapphire/Widgets/Weather/WeatherIconMapper.swift (AGPL-3.0):
//   WMO 코드 묶음(0~3 맑음/구름, 45·48 안개, 5x 이슬비, 6x 비, 7x 눈, 8x 소나기, 9x 뇌우)과 낮/밤 아이콘 짝.
// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/managers/LockScreenWeatherManager.swift (GPL-3.0):
//   `is_day` 로 낮/밤 아이콘을 고르는 방식(`symbolAdjustedForDaylight`), 예보 응답을 Decodable 로 읽는 구조.

/// 위도·경도 한 쌍.
public typealias Coordinate = (lat: Double, lon: Double)

public struct HourPoint: Equatable, Sendable {
    public var time: Date
    public var temperature: Double
    public var weatherCode: Int
    public var isDay: Bool
    /// 그 지역의 현지 시(0~23). 응답의 현지 시각 문자열에서 읽는다(Mac 의 시간대와 무관).
    public var hour: Int

    public init(time: Date, temperature: Double, weatherCode: Int, isDay: Bool, hour: Int) {
        self.time = time
        self.temperature = temperature
        self.weatherCode = weatherCode
        self.isDay = isDay
        self.hour = hour
    }
}

/// 하루 예보.
public struct DayPoint: Equatable, Sendable {
    /// 1(일요일)…7(토요일).
    public var weekday: Int
    public var weatherCode: Int
    public var high: Double
    public var low: Double
    /// 비·눈이 올 확률 %, 자외선 지수 최댓값. 응답에 없으면 nil.
    public var wetChance: Double?
    public var uvIndex: Double?

    public init(weekday: Int, weatherCode: Int, high: Double, low: Double, wetChance: Double? = nil, uvIndex: Double? = nil) {
        self.weekday = weekday
        self.weatherCode = weatherCode
        self.high = high
        self.low = low
        self.wetChance = wetChance
        self.uvIndex = uvIndex
    }
}

/// 해가 지평선을 지나는 때.
public struct SunEvent: Equatable, Sendable {
    public var time: Date
    public var isRise: Bool
    /// 그 지역의 현지 시각 "17:21".
    public var clock: String

    public init(time: Date, isRise: Bool, clock: String) {
        self.time = time
        self.isRise = isRise
        self.clock = clock
    }
}

/// 그 지역의 시각. 12시간제를 쓰는 언어는 "6PM"·"5:21PM", 그 밖에는 "18시"·"17:21".
public func placeClock(_ hour: Int, minute: Int? = nil, locale: Locale = .current) -> String {
    let twelve = locale.language.languageCode != .korean && [.oneToTwelve, .zeroToEleven].contains(locale.hourCycle)
    let minutes = minute.map { String(format: ":%02d", $0) }
    if twelve { return "\((hour + 11) % 12 + 1)\(minutes ?? "")\(hour < 12 ? "AM" : "PM")" }
    return minutes.map { String(format: "%02d", hour) + $0 } ?? String(localized: "weather.hour", defaultValue: "\(hour)시")
}

/// 지금은 그쳐 있고 한 시간 안에 비·눈이 시작될 것으로 보인다.
public struct WetStart: Equatable, Sendable {
    public var time: Date
    public var isSnow: Bool

    public init(time: Date, isSnow: Bool) {
        self.time = time
        self.isSnow = isSnow
    }

    /// "30분 뒤 비". 예보가 15분 단위라 5분으로 맞추고, 10분이 안 남으면 "곧 비".
    public func title(now: Date) -> String {
        let minutes = Int((time.timeIntervalSince(now) / 300).rounded()) * 5
        let when = minutes < 10 ? String(localized: "곧") : minutes >= 60 ? String(localized: "1시간 뒤") : String(localized: "\(minutes)분 뒤")
        return String(localized: "weather.wetSoon", defaultValue: "\(when) \(isSnow ? String(localized: "눈") : String(localized: "비"))")
    }
}

public struct Forecast: Equatable, Sendable {
    public var currentTemperature: Double
    public var weatherCode: Int
    public var high: Double
    public var low: Double
    /// 현재 시각 이후 최대 6시간.
    public var hourly: [HourPoint]
    public var isDay: Bool
    /// 배경 하늘에만 쓴다. 응답에 없으면 nil. 풍속 km/h, 풍향은 불어오는 쪽(도), 구름양 %.
    public var windSpeed: Double?
    public var windDirection: Double?
    public var cloudCover: Double?
    public var wetStart: WetStart?
    /// 오늘과 내일의 해 뜨고 지는 때, 이른 순. 백야·극야이거나 응답에 없으면 비어 있다.
    public var sunEvents: [SunEvent]
    /// `hourly` 바로 뒤에 이어지는 시간. 넓은 카드에서만 쓴다.
    public var laterHours: [HourPoint] = []
    /// 오늘부터 닷새. 응답에 하루 날씨가 없으면 비어 있다.
    public var days: [DayPoint] = []
    public var apparentTemperature: Double?
    public var humidity: Double?

    public init(currentTemperature: Double, weatherCode: Int, high: Double, low: Double,
                hourly: [HourPoint], isDay: Bool,
                windSpeed: Double? = nil, windDirection: Double? = nil, cloudCover: Double? = nil, wetStart: WetStart? = nil,
                sunEvents: [SunEvent] = []) {
        self.currentTemperature = currentTemperature
        self.weatherCode = weatherCode
        self.high = high
        self.low = low
        self.hourly = hourly
        self.isDay = isDay
        self.windSpeed = windSpeed
        self.windDirection = windDirection
        self.cloudCover = cloudCover
        self.wetStart = wetStart
        self.sunEvents = sunEvents
    }

    /// 해가 뜨거나 지는 때까지 남은(지난) 분 가운데 가까운 쪽. 낮이면 양수, 밤이면 음수. 해 시각을 모르거나 예보가 오래돼 벗어났으면 nil.
    public func sunMinutes(at now: Date) -> Double? {
        let last = sunEvents.last { $0.time <= now }, next = sunEvents.first { $0.time > now }
        guard let isUp = last?.isRise ?? next.map({ !$0.isRise }) else { return nil }
        let near = [last, next].compactMap { $0.map { abs($0.time.timeIntervalSince(now)) } }.min() ?? 0
        guard near < 86400 / 2 else { return nil }
        return (isUp ? near : -near) / 60
    }

    /// 예보를 받은 뒤 해가 졌으면 밤이다.
    public func isDay(at now: Date) -> Bool { sunMinutes(at: now).map { $0 > 0 } ?? isDay }

    public enum Slot: Equatable, Sendable {
        case hour(HourPoint)
        case sun(SunEvent)

        public var time: Date {
            switch self {
            case let .hour(p): p.time
            case let .sun(e): e.time
            }
        }
    }

    /// 시간별 줄. 그사이 해가 뜨거나 지면 제시각 자리에 끼우고 칸 수는 그대로 둔다.
    public func slots(now: Date, later: Bool = false) -> [Slot] {
        let hourly = later ? hourly + laterHours : hourly
        guard let end = hourly.last?.time else { return [] }
        let sun = sunEvents.filter { $0.time > now && $0.time <= end }.map(Slot.sun)
        return Array((hourly.map(Slot.hour) + sun).sorted { $0.time < $1.time }.prefix(hourly.count))
    }
}

public enum OpenMeteo {
    public static let forecastHost = "api.open-meteo.com"
    public static let geocodeHost = "geocoding-api.open-meteo.com"
    /// 노치가 가져오는 시간 수.
    public static let hourlyCount = 6
    /// 넓은 카드에 더 보이는 시간 수와 날짜 수.
    static let laterCount = 4
    static let dayCount = 5
    /// 한 모델만 쓰면 지역에 따라 크게 빗나간다. 서울의 `best_match` 는 일본 모델 하나라 눈을 이슬비라 하거나 놓쳤다(2026-12-31 사용자 제보,
    /// 김포공항 관측과 비교해 확인). 네 예보의 가운데 값을 쓴다. 해 시각·바람·구름은 어느 모델이나 같거나 배경에만 쓰여 `best_match` 를 그대로 둔다.
    static let models = ["best_match", "ecmwf_ifs025", "icon_seamless", "gfs_seamless"]

    /// 좌표는 소수 둘째 자리(약 1 km)로 줄여 보낸다.
    // 브리프의 URL 에서 둘을 바꿨다: `is_day`(current·hourly, symbolName 의 isDay 입력)를 더했고,
    // `forecast_days` 는 닷새 예보와 자정을 넘는 시간별 예보에 맞춘다. 일 최고·최저는 첫 날 것이다.
    public static func forecastURL(latitude: Double, longitude: Double, unit: TemperatureUnit) -> URL {
        var s = "https://\(forecastHost)/v1/forecast"
            + "?latitude=\(String(format: "%.2f", latitude))&longitude=\(String(format: "%.2f", longitude))"
            + "&current=temperature_2m,weather_code,is_day,wind_speed_10m,wind_direction_10m,cloud_cover,apparent_temperature,relative_humidity_2m"
            + "&hourly=temperature_2m,weather_code,is_day"
            + "&minutely_15=weather_code,precipitation,temperature_2m&forecast_minutely_15=6"
            + "&daily=temperature_2m_max,temperature_2m_min,sunrise,sunset,weather_code,precipitation_probability_max,uv_index_max"
            + "&forecast_days=\(dayCount)&timezone=auto&models=\(models.joined(separator: ","))"
        if unit == .fahrenheit { s += "&temperature_unit=fahrenheit" }
        return URL(string: s)! // 고정 접두어 + 숫자뿐이라 항상 유효
    }

    /// `language` 는 이름을 돌려줄 언어(기본 ko). 한국어로 0건인 이름은 `searchCities` 가 en 으로 한 번 더 묻는다.
    public static func geocodeURL(query: String, language: String = "ko") -> URL {
        // `&`·`+`·`=`·`#` 까지 인코딩하려고 urlQueryAllowed 대신 비예약 문자만 남긴다.
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let name = query.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        return URL(string: "https://\(geocodeHost)/v1/search?name=\(name)&count=5&language=\(language)")!
    }

    /// 앱이 부를 수 있는 URL: https 이고 Open-Meteo 두 호스트뿐.
    public static func isAllowed(_ url: URL) -> Bool {
        url.scheme == "https" && (url.host == forecastHost || url.host == geocodeHost)
    }

    // MARK: 여러 모델 합치기

    /// 모델마다 따로 온 값(`temperature_2m_gfs_seamless` …)을 모델이 하나일 때의 이름으로 합친다. `current` 는 첫 모델 것만 오므로
    /// 같은 시각의 15분 칸으로 바꾼다. 모델이 하나인 응답은 그대로 둔다. 값이 없는 모델은 빼고 센다.
    static func merged(_ d: Data) -> Data {
        guard var root = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return d }
        for section in ["hourly", "minutely_15", "daily"] {
            guard var table = root[section] as? [String: Any] else { continue }
            let suffix = "_" + models[0]
            for name in table.keys.filter({ $0.hasSuffix(suffix) }).map({ String($0.dropLast(suffix.count)) }) {
                let columns = models.compactMap { table["\(name)_\($0)"] as? [Any] }
                table[name] = (0 ..< (columns.map(\.count).max() ?? 0)).map { i -> Any in
                    let values = columns.compactMap { $0.indices.contains(i) && !($0[i] is NSNull) ? $0[i] : nil }
                    let numbers = values.compactMap { ($0 as? NSNumber)?.doubleValue }
                    if name == "weather_code" { return agreedCode(numbers.map { Int($0) }) ?? NSNull() }
                    if name.hasPrefix("temperature") || name.hasPrefix("precipitation") { return median(numbers) ?? NSNull() }
                    return values.first ?? NSNull()
                }
            }
            root[section] = table
        }
        if var current = root["current"] as? [String: Any], let slots = root["minutely_15"] as? [String: Any],
           let i = (slots["time"] as? [String])?.firstIndex(where: { $0 == current["time"] as? String }) {
            let before = (current["temperature_2m"] as? NSNumber)?.doubleValue
            for name in ["temperature_2m", "weather_code"] {
                if let column = slots[name] as? [Any], column.indices.contains(i), column[i] is NSNumber { current[name] = column[i] }
            }
            // 체감은 첫 모델의 기온에서 나온 값이라, 기온을 바꾼 만큼 함께 옮긴다.
            if let before, let after = (current["temperature_2m"] as? NSNumber)?.doubleValue, let feels = (current["apparent_temperature"] as? NSNumber)?.doubleValue {
                current["apparent_temperature"] = feels + after - before
            }
            root["current"] = current
        }
        return (try? JSONSerialization.data(withJSONObject: root)) ?? d
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// 절반이 비·눈이라 하면 비·눈, 그 가운데 절반이 눈이라 하면 눈. 고른 갈래의 가운데 코드를 쓴다.
    static func agreedCode(_ codes: [Int]) -> Int? {
        func majority(_ codes: [Int], _ test: (Int) -> Bool) -> [Int] {
            let yes = codes.filter(test)
            return yes.count * 2 >= codes.count ? yes : codes.filter { !test($0) }
        }
        var group = majority(codes) { $0 >= 51 }
        if (group.first ?? 0) >= 51 { group = majority(group, isSnow) }
        return group.isEmpty ? nil : group.sorted()[(group.count - 1) / 2]
    }

    static func isSnow(_ code: Int) -> Bool { (71 ... 77).contains(code) || code == 85 || code == 86 }

    // MARK: 디코딩

    private struct ForecastResponse: Decodable {
        struct Current: Decodable {
            var time: String
            var temperature: Double
            var weatherCode: Int
            var isDay: Int
            var windSpeed: Double?
            var windDirection: Double?
            var cloudCover: Double?
            var apparent: Double?
            var humidity: Double?
            enum CodingKeys: String, CodingKey {
                case time, temperature = "temperature_2m", weatherCode = "weather_code", isDay = "is_day"
                case windSpeed = "wind_speed_10m", windDirection = "wind_direction_10m", cloudCover = "cloud_cover"
                case apparent = "apparent_temperature", humidity = "relative_humidity_2m"
            }
        }
        struct Hourly: Decodable {
            var time: [String]
            var temperature: [Double?]
            var weatherCode: [Int?]
            var isDay: [Int?]
            enum CodingKeys: String, CodingKey {
                case time, temperature = "temperature_2m", weatherCode = "weather_code", isDay = "is_day"
            }
        }
        struct Daily: Decodable {
            var max: [Double?]
            var min: [Double?]
            var sunrise: [String?]?
            var sunset: [String?]?
            var time: [String]?
            var weatherCode: [Int?]?
            var wetChance: [Double?]?
            var uvIndex: [Double?]?
            enum CodingKeys: String, CodingKey {
                case max = "temperature_2m_max", min = "temperature_2m_min", sunrise, sunset, time
                case weatherCode = "weather_code", wetChance = "precipitation_probability_max", uvIndex = "uv_index_max"
            }
        }
        var utcOffsetSeconds: Int
        var current: Current
        var hourly: Hourly
        var daily: Daily
        enum CodingKeys: String, CodingKey {
            case utcOffsetSeconds = "utc_offset_seconds", current, hourly, daily
        }
    }

    /// "지금"은 응답의 `current.time`(현지 시각)이다. 그 시(時)의 정각보다 뒤인 시간별 값 중 앞 6개를 담는다.
    public static func decodeForecast(_ d: Data) throws -> Forecast {
        let d = merged(d)
        let r = try JSONDecoder().decode(ForecastResponse.self, from: d)

        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: r.utcOffsetSeconds)
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm"

        guard let now = parser.date(from: r.current.time),
              let high = r.daily.max.first.flatMap({ $0 }), let low = r.daily.min.first.flatMap({ $0 }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "missing current time or daily range"))
        }
        let offset = TimeInterval(r.utcOffsetSeconds)
        let hourStart = Date(timeIntervalSince1970: ((now.timeIntervalSince1970 + offset) / 3600).rounded(.down) * 3600 - offset)

        var points: [HourPoint] = []
        for (i, text) in r.hourly.time.enumerated() {
            guard let time = parser.date(from: text), time > hourStart,
                  r.hourly.temperature.indices.contains(i), let t = r.hourly.temperature[i],
                  r.hourly.weatherCode.indices.contains(i), let code = r.hourly.weatherCode[i],
                  text.count >= 13, let hour = Int(text.dropFirst(11).prefix(2)) else { continue }
            let day = r.hourly.isDay.indices.contains(i) ? (r.hourly.isDay[i] ?? 1) == 1 : true
            points.append(HourPoint(time: time, temperature: t, weatherCode: code, isDay: day, hour: hour))
            if points.count == hourlyCount + laterCount { break }
        }
        var forecast = Forecast(currentTemperature: r.current.temperature, weatherCode: r.current.weatherCode,
                        high: high, low: low, hourly: Array(points.prefix(hourlyCount)), isDay: r.current.isDay == 1,
                        windSpeed: r.current.windSpeed, windDirection: r.current.windDirection, cloudCover: r.current.cloudCover,
                        wetStart: wetStart(d, now: now, currentCode: r.current.weatherCode, parse: parser.date(from:)),
                        sunEvents: sunEvents(r.daily, parse: parser.date(from:)))
        forecast.laterHours = Array(points.dropFirst(hourlyCount))
        forecast.days = days(r.daily)
        forecast.apparentTemperature = r.current.apparent
        forecast.humidity = r.current.humidity
        return forecast
    }

    private static func days(_ daily: ForecastResponse.Daily) -> [DayPoint] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        func value<T>(_ column: [T?]?, _ i: Int) -> T? { column.flatMap { $0.indices.contains(i) ? $0[i] : nil } }
        return (daily.time ?? []).prefix(dayCount).enumerated().compactMap { i, text in
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                  let code = value(daily.weatherCode, i), let high = value(daily.max, i), let low = value(daily.min, i) else { return nil }
            return DayPoint(weekday: calendar.component(.weekday, from: date), weatherCode: code, high: high, low: low,
                            wetChance: value(daily.wetChance, i), uvIndex: value(daily.uvIndex, i))
        }
    }

    /// 백야·극야에는 뜨고 지는 때가 같은 시각이거나 자정부터 자정까지로 온다.
    private static func sunEvents(_ daily: ForecastResponse.Daily, parse: (String) -> Date?) -> [SunEvent] {
        zip(daily.sunrise ?? [], daily.sunset ?? []).prefix(2).flatMap { rise, set -> [SunEvent] in
            guard let rise, let set, let up = parse(rise), let down = parse(set), (1 ..< 86400).contains(down.timeIntervalSince(up)) else { return [] }
            return [SunEvent(time: up, isRise: true, clock: String(rise.suffix(5))), SunEvent(time: down, isRise: false, clock: String(set.suffix(5)))]
        }
    }

    private struct MinutelyResponse: Decodable {
        struct Slots: Decodable {
            var time: [String]
            var weatherCode: [Int?]
            var precipitation: [Double?]
            enum CodingKeys: String, CodingKey { case time, weatherCode = "weather_code", precipitation }
        }
        var slots: Slots
        enum CodingKeys: String, CodingKey { case slots = "minutely_15" }
    }

    /// 15분에 이보다 적은 비·눈은 알리지 않는다(mm). 이슬비 0.03 mm 같은 값에 "비"라고 하지 않는다.
    static let wetThreshold = 0.1

    /// 칸의 강수량은 그 시각까지 15분 동안의 합이라 시작은 한 칸 앞이다. 이 항목이 없거나 깨져도 날씨는 그대로 보인다.
    private static func wetStart(_ d: Data, now: Date, currentCode: Int, parse: (String) -> Date?) -> WetStart? {
        guard currentCode < 51, let slots = (try? JSONDecoder().decode(MinutelyResponse.self, from: d))?.slots else { return nil }
        for ((text, code), amount) in zip(zip(slots.time, slots.weatherCode), slots.precipitation) {
            guard let end = parse(text), end > now, let code, code >= 51, let amount, amount >= wetThreshold else { continue }
            let start = max(now, end.addingTimeInterval(-900))
            guard start.timeIntervalSince(now) <= 3600 else { return nil }
            return WetStart(time: start, isSnow: isSnow(code))
        }
        return nil
    }

    private struct GeocodeResponse: Decodable {
        struct Result: Decodable {
            var name: String
            var latitude: Double
            var longitude: Double
            var admin1: String?
            var country: String?
        }
        var results: [Result]? // 결과가 없으면 키 자체가 없다
    }

    public static func decodeGeocode(_ d: Data) throws -> [City] {
        try decodeGeocodeResults(d).map(\.city)
    }

    /// 설정 화면의 후보 목록용: 도시와 "지역, 나라" 문자열(같은 이름을 가려 보이기 위함).
    public static func decodeGeocodeResults(_ d: Data) throws -> [GeocodeResult] {
        try JSONDecoder().decode(GeocodeResponse.self, from: d).results?.map {
            GeocodeResult(city: City(name: $0.name, latitude: $0.latitude, longitude: $0.longitude),
                          region: [$0.admin1, $0.country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        } ?? []
    }
}

// MARK: - WMO 코드 표시

/// WMO 코드 → SF Symbol. 밤에는 해 대신 달 아이콘.
public func symbolName(forWMOCode code: Int, isDay: Bool) -> String {
    switch code {
    case 0: isDay ? "sun.max.fill" : "moon.stars.fill"
    case 1: isDay ? "sun.max.fill" : "moon.stars.fill"
    case 2: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
    case 3: "cloud.fill"
    case 45, 48: "cloud.fog.fill"
    case 51, 53, 55: "cloud.drizzle.fill"
    case 56, 57, 66, 67: "cloud.sleet.fill"
    case 61, 63, 81: "cloud.rain.fill"
    case 65, 82: "cloud.heavyrain.fill"
    case 71, 73, 75, 77, 85, 86: "cloud.snow.fill"
    case 80: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
    case 95: isDay ? "cloud.sun.bolt.fill" : "cloud.moon.bolt.fill"
    case 96, 99: "cloud.bolt.rain.fill"
    default: "questionmark.circle"
    }
}

/// 아이콘의 접근성 설명이자 위젯의 한 줄 상태.
public func weatherDescription(forWMOCode code: Int) -> String {
    switch code {
    case 0: String(localized: "맑음")
    case 1: String(localized: "대체로 맑음")
    case 2: String(localized: "구름 조금")
    case 3: String(localized: "흐림")
    case 45, 48: String(localized: "안개")
    case 51, 53, 55: String(localized: "이슬비")
    case 56, 57: String(localized: "어는 이슬비")
    case 61, 63, 65: String(localized: "비")
    case 66, 67: String(localized: "어는 비")
    case 71, 73, 75: String(localized: "눈")
    case 77: String(localized: "싸락눈")
    case 80, 81, 82: String(localized: "소나기")
    case 85, 86: String(localized: "눈 소나기")
    case 95: String(localized: "뇌우")
    case 96, 99: String(localized: "우박 동반 뇌우")
    default: String(localized: "알 수 없음")
    }
}

/// "14°" 형태. 단위(C/F)는 설정에서 정해지므로 기호만 붙인다.
public func formatTemperature(_ value: Double) -> String { "\(Int(value.rounded()))°" }

/// 마지막 갱신으로부터 지난 시간. 오프라인일 때 위젯이 "N분 전"으로 보인다.
public func ageText(since date: Date, now: Date) -> String {
    let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
    switch minutes {
    case 0: return String(localized: "방금 전")
    case ..<60: return String(localized: "\(minutes)분 전")
    case ..<1440: return String(localized: "\(minutes / 60)시간 전")
    default: return String(localized: "\(minutes / 1440)일 전")
    }
}
