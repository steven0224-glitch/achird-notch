import Foundation
import XCTest
@testable import AchirdCore

final class WeatherSceneTests: XCTestCase {
    func testCodesChooseWhatFalls() {
        let clear = WeatherScene(code: 0, isDay: true)
        XCTAssertEqual([clear.cloud, clear.rain, clear.snow], [0, 0, 0])
        XCTAssertTrue(WeatherScene(code: 45, isDay: true).fog)
        XCTAssertGreaterThan(WeatherScene(code: 65, isDay: true).rain, WeatherScene(code: 61, isDay: true).rain)
        XCTAssertGreaterThan(WeatherScene(code: 61, isDay: true).rain, WeatherScene(code: 51, isDay: true).rain)
        XCTAssertGreaterThan(WeatherScene(code: 75, isDay: true).snow, 0)
        XCTAssertEqual(WeatherScene(code: 75, isDay: true).rain, 0)
        let storm = WeatherScene(code: 95, isDay: false), hail = WeatherScene(code: 99, isDay: false)
        XCTAssertTrue(storm.thunder && !storm.hail && storm.rain > 0)
        XCTAssertTrue(hail.thunder && hail.hail)
    }

    /// 위젯이 이름을 아는 모든 코드가 문구와 같은 하늘을 그린다.
    func testSceneMatchesDescription() {
        for code in 0 ... 99 where weatherDescription(forWMOCode: code) != "알 수 없음" {
            let text = weatherDescription(forWMOCode: code), scene = WeatherScene(code: code, isDay: true)
            XCTAssertEqual(scene.snow > 0, text.contains("눈"), "\(code) \(text)")
            XCTAssertEqual(scene.rain > 0, text.contains("비") || text.contains("소나기") && !text.contains("눈") || text.contains("뇌우"), "\(code) \(text)")
            XCTAssertEqual(scene.fog, text == "안개", "\(code)")
        }
    }

    func testCloudCoverStaysWithinWhatTheTextSays() {
        XCTAssertLessThanOrEqual(WeatherScene(code: 0, isDay: true, cloudCover: 90).cloud, 0.12)
        XCTAssertEqual(WeatherScene(code: 2, isDay: true, cloudCover: 50).cloud, 0.5)
        XCTAssertEqual(WeatherScene(code: 3, isDay: true, cloudCover: 10).cloud, 1)
    }

    func testWindPushesAwayFromWhereItBlows() {
        XCTAssertGreaterThan(WeatherScene(code: 61, isDay: true, windSpeed: 40, windDirection: 270).wind, 0.99)
        XCTAssertLessThan(WeatherScene(code: 61, isDay: true, windSpeed: 40, windDirection: 90).wind, -0.99)
        XCTAssertEqual(WeatherScene(code: 61, isDay: true, windSpeed: 0, windDirection: 90).wind, 0)
        XCTAssertLessThanOrEqual(WeatherScene(code: 61, isDay: true, windSpeed: 200, windDirection: 270).wind, 1)
    }

    /// 서울 2026-12-29: 07:46 에 뜨고 17:21 에 진다. 시각은 앱이 받은 응답과 같은 모양이다.
    private func winterDay(rise: String = "2026-12-29T07:46", set: String = "2026-12-29T17:21") throws -> Forecast {
        let hours = (15 ... 23).map { #""2026-12-29T\#($0):00""# }.joined(separator: ",")
        let fives = Array(repeating: "5", count: 9).joined(separator: ",")
        let zeros = Array(repeating: "0", count: 9).joined(separator: ",")
        return try OpenMeteo.decodeForecast(Data("""
        {"utc_offset_seconds":32400,"current":{"time":"2026-12-29T15:10","temperature_2m":1,"weather_code":0,"is_day":1},
         "hourly":{"time":[\(hours)],"temperature_2m":[\(fives)],"weather_code":[\(zeros)],"is_day":[\(zeros)]},
         "daily":{"temperature_2m_max":[4],"temperature_2m_min":[-3],"sunrise":["\(rise)"],"sunset":["\(set)"]}}
        """.utf8))
    }

    private let sunset = Date(timeIntervalSince1970: 1_798_532_460) // 2026-12-29 17:21 KST

    func testSunSinksAfterTheForecastWasFetched() throws {
        let f = try winterDay()
        XCTAssertEqual(f.sunEvents.last, SunEvent(time: sunset, isRise: false, clock: "17:21"))
        XCTAssertTrue(f.isDay(at: sunset - 60))
        XCTAssertFalse(f.isDay(at: sunset + 60), "받을 때 낮이었어도 해가 지면 밤")
        XCTAssertEqual(WeatherScene(f, at: sunset - 4 * 3600).sun, 90)
        XCTAssertEqual(WeatherScene(f, at: sunset - 30 * 60).sun, 30)
        XCTAssertEqual(WeatherScene(f, at: sunset + 20 * 60).sun, -21)
        XCTAssertEqual(WeatherScene(f, at: sunset + 5 * 3600).sun, -90)
        XCTAssertNil(f.sunMinutes(at: sunset + 86400), "하루 지난 예보로는 해를 모른다")
    }

    func testSunsetTakesItsPlaceAmongHours() throws {
        let f = try winterDay()
        let slots = f.slots(now: sunset - 2 * 3600)
        XCTAssertEqual(slots.count, 6)
        XCTAssertEqual(slots[2], .sun(f.sunEvents[1]), "16시·17시 다음")
        XCTAssertEqual(f.slots(now: sunset + 60), f.hourly.map(Forecast.Slot.hour), "지난 일몰은 넣지 않는다")
    }

    /// 극야(같은 시각)와 백야(자정~자정)에서는 `is_day` 를 따른다.
    func testPolarDaysFallBackToIsDay() throws {
        for set in ["2026-12-29T00:00", "2026-12-30T00:00"] {
            let f = try winterDay(rise: "2026-12-29T00:00", set: set)
            XCTAssertEqual(f.sunEvents, [])
            XCTAssertEqual(WeatherScene(f, at: sunset + 3600).sun, 90)
        }
    }

    func testMoonPhaseOnKnownDates() {
        // 2024-04-08 개기 일식(삭), 2025-09-07 개기 월식(보름).
        let eclipse = WeatherScene.moonPhase(at: Date(timeIntervalSince1970: 1_712_600_400))
        XCTAssertLessThan(min(eclipse, 1 - eclipse), 0.03)
        XCTAssertEqual(WeatherScene.moonPhase(at: Date(timeIntervalSince1970: 1_757_268_720)), 0.5, accuracy: 0.03)
    }

    func testWindAndCloudAreOptionalInTheResponse() throws {
        func json(_ extra: String) -> Data {
            Data(#"{"utc_offset_seconds":32400,"current":{"time":"2026-12-26T02:00","temperature_2m":1,"weather_code":3,"is_day":0\#(extra)},"hourly":{"time":[],"temperature_2m":[],"weather_code":[],"is_day":[]},"daily":{"temperature_2m_max":[4],"temperature_2m_min":[-3]}}"#.utf8)
        }
        XCTAssertNil(try OpenMeteo.decodeForecast(json("")).windSpeed)
        let f = try OpenMeteo.decodeForecast(json(#","wind_speed_10m":12.4,"wind_direction_10m":300,"cloud_cover":88"#))
        XCTAssertEqual([f.windSpeed, f.windDirection, f.cloudCover], [12.4, 300, 88])
    }
}
