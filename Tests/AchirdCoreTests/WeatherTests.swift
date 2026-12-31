import Synchronization
import XCTest
@testable import AchirdCore

private func fixture(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func seoulDate(_ iso: String) throws -> Date {
    try XCTUnwrap(ISO8601DateFormatter().date(from: iso + "+09:00"))
}

final class OpenMeteoURLTests: XCTestCase {
    func testPlaceClockFollowsLanguage() {
        let ko = Locale(identifier: "ko_KR"), us = Locale(identifier: "en_US"), gb = Locale(identifier: "en_GB")
        XCTAssertEqual([0, 9, 12, 18].map { placeClock($0, locale: us) }, ["12AM", "9AM", "12PM", "6PM"])
        XCTAssertEqual([ko, us, gb].map { placeClock(7, minute: 5, locale: $0) }, ["07:05", "7:05AM", "07:05"])
        XCTAssertFalse(placeClock(18, locale: ko).contains("PM"))
    }

    func testForecastURLRoundsTo2Decimals() throws {
        let url = OpenMeteo.forecastURL(latitude: 37.56789, longitude: 126.97812, unit: .celsius)
        XCTAssertEqual(url.host, "api.open-meteo.com")
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.path, "/v1/forecast")
        let q = url.query ?? ""
        XCTAssertTrue(q.contains("latitude=37.57&"), q)
        XCTAssertTrue(q.contains("longitude=126.98&"), q)
        XCTAssertFalse(q.contains("37.56"), q)
        XCTAssertFalse(q.contains("126.97"), q)
    }

    func testForecastURLQueryFields() {
        let q = OpenMeteo.forecastURL(latitude: 37.57, longitude: 126.98, unit: .celsius).query ?? ""
        XCTAssertTrue(q.contains("current=temperature_2m,weather_code,is_day"), q)
        XCTAssertTrue(q.contains("hourly=temperature_2m,weather_code,is_day"), q)
        XCTAssertTrue(q.contains("daily=temperature_2m_max,temperature_2m_min"), q)
        XCTAssertTrue(q.contains("timezone=auto"), q)
        XCTAssertTrue(q.contains("forecast_days=5"), q)
        XCTAssertTrue(q.contains("minutely_15=weather_code,precipitation"), q)
    }

    func testForecastURLNegativeCoordinates() {
        let q = OpenMeteo.forecastURL(latitude: -33.8688, longitude: -70.6693, unit: .celsius).query ?? ""
        XCTAssertTrue(q.contains("latitude=-33.87&longitude=-70.67&"), q)
    }

    func testFahrenheitParam() {
        let f = OpenMeteo.forecastURL(latitude: 37.57, longitude: 126.98, unit: .fahrenheit)
        XCTAssertTrue((f.query ?? "").hasSuffix("&temperature_unit=fahrenheit"))
        let c = OpenMeteo.forecastURL(latitude: 37.57, longitude: 126.98, unit: .celsius)
        XCTAssertFalse((c.query ?? "").contains("temperature_unit"))
    }

    func testGeocodeURLEncodesKorean() {
        let url = OpenMeteo.geocodeURL(query: "서울 마포구")
        XCTAssertEqual(url.host, "geocoding-api.open-meteo.com")
        XCTAssertEqual(url.path, "/v1/search")
        let q = url.query(percentEncoded: true) ?? ""
        XCTAssertTrue(q.hasPrefix("name=%EC%84%9C%EC%9A%B8%20%EB%A7%88%ED%8F%AC%EA%B5%AC&"), q)
        XCTAssertTrue(q.hasSuffix("count=5&language=ko"), q)
        XCTAssertFalse(url.absoluteString.contains("서울"))
    }

    func testGeocodeURLEscapesQuerySeparators() {
        let q = OpenMeteo.geocodeURL(query: "a&b+c=d#e").query(percentEncoded: true) ?? ""
        XCTAssertTrue(q.hasPrefix("name=a%26b%2Bc%3Dd%23e&count=5"), q)
    }

    func testOnlyOpenMeteoHostsAreAllowed() throws {
        XCTAssertTrue(OpenMeteo.isAllowed(OpenMeteo.forecastURL(latitude: 1, longitude: 2, unit: .celsius)))
        XCTAssertTrue(OpenMeteo.isAllowed(OpenMeteo.geocodeURL(query: "x")))
        XCTAssertFalse(OpenMeteo.isAllowed(try XCTUnwrap(URL(string: "https://api.weather.com/v1/forecast"))))
        XCTAssertFalse(OpenMeteo.isAllowed(try XCTUnwrap(URL(string: "http://api.open-meteo.com/v1/forecast"))))
        XCTAssertFalse(OpenMeteo.isAllowed(try XCTUnwrap(URL(string: "https://api.open-meteo.com.evil.example/x"))))
    }
}

/// 2026-12-31 서울: 눈이 오는데 `best_match` 만 이슬비라 했다.
final class OpenMeteoModelsTests: XCTestCase {
    private let day = "2026-12-31T"

    private func response(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Forecast {
        var hourly: [String: Any] = ["time": [day + "16:00", day + "17:00", day + "18:00"]]
        var slots: [String: Any] = ["time": [day + "16:45", day + "17:00"]]
        var daily: [String: Any] = ["time": ["2026-12-31"]]
        let rows: [(String, [Any], [Any], [Double], [Int], Double, Double)] = [
            ("best_match", [0.7, 0.5, 0.3], [53, 51, 1], [0.6, 0.5], [53, 51], 1.4, -7.7),
            ("ecmwf_ifs025", [0.7, 0.1, -0.8], [71, 71, 71], [1.2, 0.1], [73, 71], 3.3, -8.7),
            ("icon_seamless", [1.6, 0.9, 0.2], [3, 71, 3], [1.8, 0.9], [71, 71], 1.9, -7.9),
            ("gfs_seamless", [1.4, NSNull(), 0.1], [73, NSNull(), 3], [1.8, 0.1], [73, 73], 2.7, -6.7),
        ]
        for (model, temps, codes, slotTemps, slotCodes, high, low) in rows {
            hourly["temperature_2m_" + model] = temps
            hourly["weather_code_" + model] = codes
            hourly["is_day_" + model] = [1, 1, 0]
            slots["temperature_2m_" + model] = slotTemps
            slots["weather_code_" + model] = slotCodes
            slots["precipitation_" + model] = [0.1, 0.1]
            daily["temperature_2m_max_" + model] = [high]
            daily["temperature_2m_min_" + model] = [low]
            daily["sunrise_" + model] = [day + "07:46"]
            daily["sunset_" + model] = [day + "17:23"]
        }
        var json: [String: Any] = [
            "utc_offset_seconds": 32400,
            "current": ["time": day + "16:45", "temperature_2m": 0.6, "weather_code": 53, "is_day": 1, "cloud_cover": 92],
            "hourly": hourly, "minutely_15": slots, "daily": daily,
        ]
        edit(&json)
        return try OpenMeteo.decodeForecast(JSONSerialization.data(withJSONObject: json))
    }

    func testOneModelCannotTurnSnowIntoDrizzle() throws {
        let f = try response()
        XCTAssertEqual(f.weatherCode, 73)
        XCTAssertEqual(f.currentTemperature, 1.5, accuracy: 0.001)
        XCTAssertEqual(f.high, 2.3, accuracy: 0.001)
        XCTAssertEqual(f.low, -7.8, accuracy: 0.001)
        XCTAssertEqual(f.cloudCover, 92)
        XCTAssertEqual(f.sunEvents.map(\.clock), ["07:46", "17:23"])
        XCTAssertEqual(f.hourly.map(\.hour), [17, 18])
        XCTAssertEqual(f.hourly.map(\.weatherCode), [71, 3])
        XCTAssertEqual(f.hourly[0].temperature, 0.5, accuracy: 0.001, "값이 없는 모델은 빼고 센다")
        XCTAssertFalse(f.hourly[1].isDay)
    }

    func testCurrentStaysWhenThereIsNoMatchingSlot() throws {
        let f = try response { $0["minutely_15"] = nil }
        XCTAssertEqual(f.weatherCode, 53)
        XCTAssertEqual(f.currentTemperature, 0.6)
        XCTAssertEqual(f.hourly.map(\.weatherCode), [71, 3])
    }

    func testDaysAndExtras() throws {
        let f = try response { json in
            var daily = json["daily"] as! [String: Any], current = json["current"] as! [String: Any]
            daily["time"] = ["2026-12-31", "2027-01-01"]
            for model in OpenMeteo.models {
                daily["weather_code_" + model] = [73, 3]
                daily["temperature_2m_max_" + model] = [2, 5]
                daily["temperature_2m_min_" + model] = [-7, NSNull()] as [Any]
                daily["precipitation_probability_max_" + model] = [80, 10]
            }
            daily["uv_index_max_best_match"] = [1.4, 2.0]
            current["apparent_temperature"] = -3.4
            current["relative_humidity_2m"] = 88
            json["daily"] = daily
            json["current"] = current
        }
        XCTAssertEqual(f.days, [DayPoint(weekday: 5, weatherCode: 73, high: 2, low: -7, wetChance: 80, uvIndex: 1.4)], "최저가 없는 날은 뺀다")
        XCTAssertEqual(f.humidity, 88)
        XCTAssertEqual(try XCTUnwrap(f.apparentTemperature), -2.5, accuracy: 0.001, "기온을 0.6 → 1.5 로 바꾼 만큼 옮긴다")
    }

    func testAgreedCode() {
        XCTAssertNil(OpenMeteo.agreedCode([]))
        XCTAssertEqual(OpenMeteo.agreedCode([0, 1, 3, 61]), 1)
        XCTAssertEqual(OpenMeteo.agreedCode([3, 3, 61, 63]), 61, "절반이 비라 하면 비")
        XCTAssertEqual(OpenMeteo.agreedCode([61, 71, 73, 3]), 71)
        XCTAssertEqual(OpenMeteo.agreedCode([61, 63, 65, 71]), 63)
    }

    func testForecastAsksForSeveralModels() {
        let q = OpenMeteo.forecastURL(latitude: 37.57, longitude: 126.98, unit: .celsius).query ?? ""
        XCTAssertTrue(q.contains("models=best_match,ecmwf_ifs025,icon_seamless,gfs_seamless"), q)
    }
}

final class OpenMeteoDecodeTests: XCTestCase {
    func testDecodeForecastFixture() throws {
        let f = try OpenMeteo.decodeForecast(try fixture("openmeteo-forecast"))
        XCTAssertEqual(f.currentTemperature, 14.6)
        XCTAssertEqual(f.weatherCode, 0)
        XCTAssertTrue(f.isDay)
        XCTAssertEqual(f.high, 15.8)
        XCTAssertEqual(f.low, 8.9)
        // 현재 17:15 → 17시 정각 이후인 18시부터 6개.
        let expected = [
            HourPoint(time: try seoulDate("2026-11-05T18:00:00"), temperature: 13.6, weatherCode: 0, isDay: false, hour: 18),
            HourPoint(time: try seoulDate("2026-11-05T19:00:00"), temperature: 12.9, weatherCode: 1, isDay: false, hour: 19),
            HourPoint(time: try seoulDate("2026-11-05T20:00:00"), temperature: 12.7, weatherCode: 1, isDay: false, hour: 20),
            HourPoint(time: try seoulDate("2026-11-05T21:00:00"), temperature: 13.0, weatherCode: 1, isDay: false, hour: 21),
            HourPoint(time: try seoulDate("2026-11-05T22:00:00"), temperature: 13.2, weatherCode: 51, isDay: false, hour: 22),
            HourPoint(time: try seoulDate("2026-11-05T23:00:00"), temperature: 13.4, weatherCode: 51, isDay: false, hour: 23),
        ]
        XCTAssertEqual(f.hourly, expected)
        XCTAssertEqual(f.laterHours.map(\.hour), [0, 1, 2, 3])
        XCTAssertEqual(f.slots(now: try seoulDate("2026-11-05T17:15:00"), later: true).count, 10)
        XCTAssertEqual(f.days, [], "하루 날씨가 없는 응답")
    }

    func testDecodeGeocodeFixture() throws {
        let cities = try OpenMeteo.decodeGeocode(try fixture("openmeteo-geocode"))
        XCTAssertEqual(cities.count, 5)
        XCTAssertEqual(cities.first, City(name: "서울특별시", latitude: 37.566, longitude: 126.9784))
    }

    func testDecodeGeocodeWithoutResultsIsEmpty() throws {
        XCTAssertEqual(try OpenMeteo.decodeGeocode(Data(#"{"generationtime_ms":0.1}"#.utf8)), [])
    }

    func testDecodeRejectsGarbage() {
        XCTAssertThrowsError(try OpenMeteo.decodeForecast(Data("not json".utf8)))
        XCTAssertThrowsError(try OpenMeteo.decodeForecast(Data("{}".utf8)))
        XCTAssertThrowsError(try OpenMeteo.decodeGeocode(Data("[]".utf8)))
    }

    private func response(current: String = "2026-11-05T21:30", hours: [Int], daily: String = #""temperature_2m_max":[10],"temperature_2m_min":[2]"#,
                          temps: String? = nil) -> Data {
        let times = hours.map { #""2026-11-05T\#(String(format: "%02d", $0)):00""# }.joined(separator: ",")
        let values = hours.map { _ in "5.5" }.joined(separator: ",")
        let codes = hours.map { _ in "3" }.joined(separator: ",")
        let days = hours.map { _ in "1" }.joined(separator: ",")
        return Data("""
        {"utc_offset_seconds":32400,
         "current":{"time":"\(current)","temperature_2m":4.2,"weather_code":3,"is_day":0},
         "hourly":{"time":[\(times)],"temperature_2m":[\(temps ?? values)],"weather_code":[\(codes)],"is_day":[\(days)]},
         "daily":{\(daily)}}
        """.utf8)
    }

    func testLateEveningHasFewerThanSixHours() throws {
        let f = try OpenMeteo.decodeForecast(response(hours: Array(0...23)))
        XCTAssertEqual(f.hourly.map(\.hour), [22, 23]) // 21:30 → 22, 23 만 남는다
        XCTAssertFalse(f.isDay)
    }

    func testNullHourValuesAreSkipped() throws {
        let f = try OpenMeteo.decodeForecast(response(current: "2026-11-05T10:05", hours: [10, 11, 12, 13],
                                                      temps: "5.5,null,5.5,5.5"))
        XCTAssertEqual(f.hourly.map(\.hour), [12, 13])
    }

    /// 15분 칸 예보. `current` 21:30, 칸은 21:30 부터.
    private func wet(_ slots: [(code: Int, mm: Double)], currentCode: Int = 3) throws -> WetStart? {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: response(hours: [22])) as? [String: Any])
        var current = try XCTUnwrap(json["current"] as? [String: Any])
        current["weather_code"] = currentCode
        json["current"] = current
        json["minutely_15"] = [
            "time": slots.indices.map { String(format: "2026-11-05T%02d:%02d", 21 + (30 + $0 * 15) / 60, (30 + $0 * 15) % 60) },
            "weather_code": slots.map(\.code), "precipitation": slots.map(\.mm),
        ]
        return try OpenMeteo.decodeForecast(JSONSerialization.data(withJSONObject: json)).wetStart
    }

    func testWetStartFindsRainAndSnowWithinHour() throws {
        let now = Date(timeIntervalSince1970: 1_793_881_800) // 21:30
        let rain = try XCTUnwrap(wet([(3, 0), (3, 0), (51, 0.03), (61, 0.4), (61, 0.4), (61, 0.4)]))
        XCTAssertEqual(rain, WetStart(time: now + 30 * 60, isSnow: false), "이슬비 0.03 mm 는 건너뛴다")
        XCTAssertEqual(rain.title(now: now + 60), "30분 뒤 비")
        XCTAssertEqual(rain.title(now: now + 25 * 60), "곧 비")
        XCTAssertEqual(try wet([(3, 0), (3, 0), (3, 0), (3, 0), (3, 0), (73, 0.2)])?.title(now: now), "1시간 뒤 눈")
        XCTAssertNil(try wet([(61, 1), (61, 1)], currentCode: 61), "이미 오는 중")
        XCTAssertNil(try wet([(3, 0), (3, 0)]))
        XCTAssertNil(try OpenMeteo.decodeForecast(response(hours: [22])).wetStart, "항목이 없어도 날씨는 읽는다")
    }

    func testMissingDailyRangeThrows() {
        XCTAssertThrowsError(try OpenMeteo.decodeForecast(response(hours: [22], daily: #""temperature_2m_max":[null],"temperature_2m_min":[null]"#)))
    }

    func testHourUsesLocationOffsetNotMacZone() throws {
        // 한국 시각 2026-11-05T21:00 = UTC 12:00. 어느 시간대의 Mac 에서도 같은 순간이어야 한다.
        let f = try OpenMeteo.decodeForecast(response(current: "2026-11-05T20:10", hours: [21]))
        XCTAssertEqual(f.hourly.first?.time.timeIntervalSince1970, 1_793_880_000)
        XCTAssertEqual(f.hourly.first?.hour, 21)
    }
}

final class LocationResolveTests: XCTestCase {
    private let here: Coordinate = (lat: 35.1, lon: 129.0)
    private let seoul = City(name: "서울", latitude: 37.57, longitude: 126.98)

    func testResolveCurrentThenCity() {
        let fallback = resolveCoordinate(mode: .currentThenCity, current: nil, city: seoul)
        XCTAssertEqual(fallback?.lat, 37.57)
        XCTAssertEqual(fallback?.lon, 126.98)
        let preferred = resolveCoordinate(mode: .currentThenCity, current: here, city: seoul)
        XCTAssertEqual(preferred?.lat, 35.1)
    }

    func testResolveCityModeIgnoresCurrent() {
        let c = resolveCoordinate(mode: .city, current: here, city: seoul)
        XCTAssertEqual(c?.lat, 37.57)
        XCTAssertNil(resolveCoordinate(mode: .city, current: here, city: nil))
    }

    func testResolveCurrentModeIgnoresCity() {
        XCTAssertEqual(resolveCoordinate(mode: .current, current: here, city: seoul)?.lon, 129.0)
        XCTAssertNil(resolveCoordinate(mode: .current, current: nil, city: seoul))
    }

    func testResolveNilWhenNothing() {
        XCTAssertNil(resolveCoordinate(mode: .currentThenCity, current: nil, city: nil))
        XCTAssertNil(resolveCoordinate(mode: .city, current: nil, city: nil))
        XCTAssertNil(resolveCoordinate(mode: .current, current: nil, city: nil))
    }
}

final class WeatherDisplayTests: XCTestCase {
    func testWMOSymbolClearDay() {
        XCTAssertEqual(symbolName(forWMOCode: 0, isDay: true), "sun.max.fill")
        XCTAssertEqual(symbolName(forWMOCode: 0, isDay: false), "moon.stars.fill")
    }

    func testWMOSymbolGroups() {
        XCTAssertEqual(symbolName(forWMOCode: 2, isDay: true), "cloud.sun.fill")
        XCTAssertEqual(symbolName(forWMOCode: 2, isDay: false), "cloud.moon.fill")
        XCTAssertEqual(symbolName(forWMOCode: 3, isDay: false), "cloud.fill")
        XCTAssertEqual(symbolName(forWMOCode: 45, isDay: true), "cloud.fog.fill")
        XCTAssertEqual(symbolName(forWMOCode: 51, isDay: true), "cloud.drizzle.fill")
        XCTAssertEqual(symbolName(forWMOCode: 63, isDay: true), "cloud.rain.fill")
        XCTAssertEqual(symbolName(forWMOCode: 65, isDay: true), "cloud.heavyrain.fill")
        XCTAssertEqual(symbolName(forWMOCode: 73, isDay: true), "cloud.snow.fill")
        XCTAssertEqual(symbolName(forWMOCode: 95, isDay: false), "cloud.moon.bolt.fill")
        XCTAssertEqual(symbolName(forWMOCode: 99, isDay: true), "cloud.bolt.rain.fill")
        XCTAssertEqual(symbolName(forWMOCode: 1234, isDay: true), "questionmark.circle")
    }

    func testEveryDocumentedWMOCodeHasKoreanDescription() {
        let codes = [0, 1, 2, 3, 45, 48, 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 71, 73, 75, 77, 80, 81, 82, 85, 86, 95, 96, 99]
        for code in codes {
            XCTAssertNotEqual(weatherDescription(forWMOCode: code), "알 수 없음", "code \(code)")
            XCTAssertNotEqual(symbolName(forWMOCode: code, isDay: true), "questionmark.circle", "code \(code)")
        }
        XCTAssertEqual(weatherDescription(forWMOCode: 61), "비")
    }

    func testFormatTemperature() {
        XCTAssertEqual(formatTemperature(14.6), "15°")
        XCTAssertEqual(formatTemperature(-3.4), "-3°")
        XCTAssertEqual(formatTemperature(-0.2), "0°")
    }

    func testAgeText() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(ageText(since: t, now: t.addingTimeInterval(20)), "방금 전")
        XCTAssertEqual(ageText(since: t, now: t.addingTimeInterval(12 * 60 + 59)), "12분 전")
        XCTAssertEqual(ageText(since: t, now: t.addingTimeInterval(3 * 3600 + 100)), "3시간 전")
        XCTAssertEqual(ageText(since: t, now: t.addingTimeInterval(2 * 86400)), "2일 전")
        XCTAssertEqual(ageText(since: t, now: t.addingTimeInterval(-50)), "방금 전")
    }

    func testDecodeForecastHalfHourTimezoneUsesLocalHourStart() throws {
        // UTC+5:30 (IST, 19800초): 현지 14:40 일 때 다음 정시는 15:00 이다(14:00 은 과거).
        let json = """
        {
          "utc_offset_seconds": 19800,
          "current": { "time": "2026-12-09T14:40", "temperature_2m": 28.0, "weather_code": 0, "is_day": 1 },
          "hourly": {
            "time": ["2026-12-09T14:00", "2026-12-09T15:00", "2026-12-09T16:00"],
            "temperature_2m": [27.0, 29.0, 30.0],
            "weather_code": [0, 1, 2],
            "is_day": [1, 1, 1]
          },
          "daily": { "temperature_2m_max": [31.0], "temperature_2m_min": [20.0] }
        }
        """
        let forecast = try OpenMeteo.decodeForecast(Data(json.utf8))
        XCTAssertEqual(forecast.hourly.map(\.hour), [15, 16])
    }
}

// MARK: - WeatherService

private final class FetchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _urls: [URL] = []
    private var _result: Result<Data, Error>
    init(_ result: Result<Data, Error>) { _result = result }

    var urls: [URL] { lock.withLock { _urls } }
    func set(_ r: Result<Data, Error>) { lock.withLock { _result = r } }
    func fetch(_ url: URL) async throws -> Data {
        let r: Result<Data, Error> = lock.withLock { _urls.append(url); return _result }
        return try r.get()
    }
}

@MainActor
private final class FakeLocator: LocationProviding {
    var coordinate: Coordinate?
    private(set) var calls = 0
    init(_ c: Coordinate? = nil) { coordinate = c }
    func currentCoordinate() async -> Coordinate? { calls += 1; return coordinate }
}

@MainActor
private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

@MainActor
final class WeatherServiceTests: XCTestCase {
    private let seoul = City(name: "서울특별시", latitude: 37.566, longitude: 126.9784)

    private struct Rig {
        let service: WeatherService
        let settings: SettingsStore
        let fetch: FetchRecorder
        let locator: FakeLocator
        let clock: Clock
        let log: EventLog
    }

    private func rig(mode: LocationMode = .city, city: City? = nil, locator: Coordinate? = nil) throws -> Rig {
        let defaults = try makeTestDefaults("weather")
        let settings = SettingsStore(defaults: defaults)
        settings.settings.weatherLocationMode = mode
        settings.settings.weatherCity = city ?? seoul
        let dir = FileManager.default.temporaryDirectory.appending(path: "weather-log-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let log = EventLog(directory: dir)
        let fetch = FetchRecorder(.success(try fixture("openmeteo-forecast")))
        let fakeLocator = FakeLocator(locator)
        let clock = Clock()
        let service = WeatherService(settings: settings, locator: fakeLocator, eventLog: log,
                                     now: { clock.now }, fetch: { try await fetch.fetch($0) })
        return Rig(service: service, settings: settings, fetch: fetch, locator: fakeLocator, clock: clock, log: log)
    }

    func testRefreshInCityModeFetchesCityWithoutAskingLocation() async throws {
        let r = try rig()
        await r.service.refresh()
        XCTAssertEqual(r.locator.calls, 0)
        XCTAssertEqual(r.fetch.urls.count, 1)
        XCTAssertTrue(r.fetch.urls[0].query?.contains("latitude=37.57&longitude=126.98&") == true, "\(r.fetch.urls[0])")
        XCTAssertEqual(r.service.forecast, try OpenMeteo.decodeForecast(try fixture("openmeteo-forecast")))
        XCTAssertEqual(r.service.lastUpdated, r.clock.now)
        XCTAssertNil(r.service.lastError)
        XCTAssertEqual(r.service.locationLabel, "서울특별시")
    }

    func testWetNoticeOncePerThreeHoursAndRespectsSetting() async throws {
        let r = try rig()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture("openmeteo-forecast")) as? [String: Any])
        var current = try XCTUnwrap(json["current"] as? [String: Any])
        current["weather_code"] = 3
        json["current"] = current
        let day = try XCTUnwrap(current["time"] as? String).prefix(11)
        json["minutely_15"] = ["time": [day + "23:59"], "weather_code": [61], "precipitation": [1.0]]
        current["time"] = day + "23:30"
        json["current"] = current
        r.fetch.set(.success(try JSONSerialization.data(withJSONObject: json)))
        var notices = 0
        r.service.onWetSoon = { _ in notices += 1 }
        r.settings.settings.weatherWetNotice = false
        await r.service.refresh()
        XCTAssertEqual(notices, 0)
        r.settings.settings.weatherWetNotice = true
        await r.service.refresh()
        r.clock.now += 1800
        await r.service.refresh()
        XCTAssertEqual(notices, 1)
        r.clock.now += 3 * 3600
        await r.service.refresh()
        XCTAssertEqual(notices, 2)
    }

    func testCurrentThenCityPrefersCurrentLocation() async throws {
        let r = try rig(mode: .currentThenCity, locator: (lat: 35.1796, lon: 129.0756))
        await r.service.refresh()
        XCTAssertEqual(r.locator.calls, 1)
        XCTAssertTrue(r.fetch.urls[0].query?.contains("latitude=35.18&longitude=129.08&") == true, "\(r.fetch.urls[0])")
        XCTAssertEqual(r.service.locationLabel, "현재 위치")
    }

    func testCurrentThenCityFallsBackToCityWhenLocationDenied() async throws {
        let r = try rig(mode: .currentThenCity, locator: nil)
        await r.service.refresh()
        XCTAssertEqual(r.locator.calls, 1)
        XCTAssertTrue(r.fetch.urls[0].query?.contains("latitude=37.57&") == true)
        XCTAssertEqual(r.service.locationLabel, "서울특별시")
        XCTAssertNotNil(r.service.forecast)
    }

    func testNoLocationAtAllReportsErrorWithoutNetwork() async throws {
        let r = try rig(mode: .current, locator: nil)
        await r.service.refresh()
        XCTAssertTrue(r.fetch.urls.isEmpty)
        XCTAssertNil(r.service.forecast)
        XCTAssertEqual(r.service.lastError, "위치를 알 수 없습니다 — 설정에서 도시를 고르세요")
    }

    func testFahrenheitSettingGoesIntoRequest() async throws {
        let r = try rig()
        r.settings.settings.temperatureUnit = .fahrenheit
        await r.service.refresh()
        XCTAssertTrue(r.fetch.urls[0].query?.hasSuffix("temperature_unit=fahrenheit") == true)
    }

    func testFailureKeepsPreviousForecastAndTimestamp() async throws {
        let r = try rig()
        await r.service.refresh()
        let first = r.service.forecast
        let stamp = r.service.lastUpdated
        r.clock.now += 600
        r.fetch.set(.failure(URLError(.notConnectedToInternet)))
        await r.service.refresh()
        XCTAssertEqual(r.service.forecast, first)
        XCTAssertEqual(r.service.lastUpdated, stamp)
        XCTAssertEqual(r.service.lastError, "날씨 서버에 연결하지 못했습니다")
        // 복구되면 오류가 지워지고 시각이 갱신된다.
        r.fetch.set(.success(try fixture("openmeteo-forecast")))
        await r.service.refresh()
        XCTAssertNil(r.service.lastError)
        XCTAssertEqual(r.service.lastUpdated, r.clock.now)
    }

    func testFailureAfterChangingUnitDropsForecastOfOldUnit() async throws {
        let r = try rig()
        await r.service.refresh()
        XCTAssertNotNil(r.service.forecast)
        r.settings.settings.temperatureUnit = r.settings.settings.temperatureUnit == .celsius ? .fahrenheit : .celsius
        r.fetch.set(.failure(URLError(.notConnectedToInternet)))
        await r.service.refresh()
        XCTAssertNil(r.service.forecast, "섭씨 숫자가 화씨로 읽히지 않는다")
        XCTAssertNil(r.service.lastUpdated)
        XCTAssertNotNil(r.service.lastError)
    }

    func testUndecodableResponseKeepsPreviousForecast() async throws {
        let r = try rig()
        await r.service.refresh()
        let first = r.service.forecast
        r.fetch.set(.success(Data("<html>oops</html>".utf8)))
        await r.service.refresh()
        XCTAssertEqual(r.service.forecast, first)
        XCTAssertEqual(r.service.lastError, "날씨 응답을 읽지 못했습니다")
    }

    func testRefreshIfNeededSkipsFreshDataThenRefetchesAfterInterval() async throws {
        let r = try rig()
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 1) // 처음엔 데이터가 없어 가져온다
        r.clock.now += 29 * 60
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 1) // 갱신 주기(30분) 전
        r.clock.now += 61
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 2)
    }

    func testRefreshIfNeededUsesRefreshMinutesSetting() async throws {
        let r = try rig()
        r.settings.settings.weatherRefreshMinutes = 5
        await r.service.refreshIfNeeded()
        r.clock.now += 4 * 60
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 1)
        r.clock.now += 61
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 2)
    }

    func testFailedRefreshRetriesOnlyAfterThrottle() async throws {
        let r = try rig()
        r.fetch.set(.failure(URLError(.timedOut)))
        await r.service.refreshIfNeeded()
        r.clock.now += 10
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 1) // 10초 뒤는 아직 재시도하지 않는다
        r.clock.now += 25
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 2)
    }

    func testChangingCityOrUnitRefreshesImmediately() async throws {
        let r = try rig()
        await r.service.refreshIfNeeded()
        r.settings.settings.hoverDelay = 0.5 // 날씨와 무관한 설정은 무시
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 1)
        r.settings.settings.temperatureUnit = .fahrenheit
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 2)
        r.settings.settings.weatherCity = City(name: "부산", latitude: 35.18, longitude: 129.08)
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 3)
        XCTAssertEqual(r.service.locationLabel, "부산")
    }

    func testRefreshIfNeededDoesNothingWhileWeatherWidgetIsDisabled() async throws {
        let r = try rig()
        r.settings.settings.enabledWidgets.remove(.weather)
        await r.service.refreshIfNeeded()
        XCTAssertTrue(r.fetch.urls.isEmpty)
        r.settings.settings.enabledWidgets.insert(.weather)
        await r.service.refreshIfNeeded()
        XCTAssertEqual(r.fetch.urls.count, 1)
    }

    func testLogsKindAndLatencyButNoLocation() async throws {
        let r = try rig()
        await r.service.refresh()
        r.fetch.set(.failure(URLError(.timedOut)))
        await r.service.refresh()
        let lines = r.log.recentLines.filter { $0.contains("\"cat\":\"weather\"") }
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("\"ok\":\"yes\"") && lines[0].contains("\"ms\":"), lines[0])
        XCTAssertTrue(lines[1].contains("\"ok\":\"no\"") && lines[1].contains("\"kind\":\"network\""), lines[1])
        for line in lines {
            XCTAssertFalse(line.contains("37.5"), line)
            XCTAssertFalse(line.contains("126.9"), line)
            XCTAssertFalse(line.contains("서울"), line)
        }
    }
}

/// Open-Meteo 요청을 다른 호스트로 리디렉션하는 스텁. 받은 요청의 호스트를 기록한다.
private final class RedirectingProtocol: URLProtocol {
    static let hosts = Mutex<[String]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        Self.hosts.withLock { $0.append(url.host() ?? "") }
        if url.host() == "evil.example" {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let target = URL(string: "https://evil.example/v1/forecast")!
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": target.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class WeatherFetchTests: XCTestCase {
    func testRedirectOutsideOpenMeteoIsNotFollowed() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RedirectingProtocol.self]
        let session = URLSession(configuration: config)
        RedirectingProtocol.hosts.withLock { $0 = [] }
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=37.57&longitude=126.98")!
        do {
            _ = try await WeatherService.fetch(url, session: session)
            XCTFail("허용 호스트 밖으로 가는 리디렉션은 실패해야 한다")
        } catch {}
        XCTAssertEqual(RedirectingProtocol.hosts.withLock { $0 }, ["api.open-meteo.com"], "evil.example 로 요청이 나가면 안 된다")
    }
}
