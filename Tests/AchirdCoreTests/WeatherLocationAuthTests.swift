import CoreLocation
import XCTest
@testable import AchirdCore

@MainActor
final class WeatherLocationAuthTests: XCTestCase {
    private let seoul = City(name: "서울특별시", latitude: 37.566, longitude: 126.9784)
    private let busan: Coordinate = (lat: 35.1796, lon: 129.0756)

    private func forecastFixture() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "openmeteo-forecast", withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func makeService(mode: LocationMode, city: City? = nil, locator: ReactiveLocator,
                             fetchCount: @escaping @Sendable (URL) -> Void) throws -> (WeatherService, SettingsStore) {
        let defaults = try makeTestDefaults("weather-auth")
        let settings = SettingsStore(defaults: defaults)
        settings.settings.weatherLocationMode = mode
        settings.settings.weatherCity = city
        let data = try forecastFixture()
        let service = WeatherService(settings: settings, locator: locator,
                                     now: { Date(timeIntervalSince1970: 1_800_000_000) },
                                     fetch: { url in fetchCount(url); return data })
        return (service, settings)
    }

    func testAuthorizationTransitionPredicate() {
        XCTAssertTrue(LocationResolver.shouldNotifyAuthorizationGranted(previous: .notDetermined, current: .authorizedAlways, awaitingPermission: false))
        XCTAssertTrue(LocationResolver.shouldNotifyAuthorizationGranted(previous: .denied, current: .authorizedAlways, awaitingPermission: false))
        XCTAssertTrue(LocationResolver.shouldNotifyAuthorizationGranted(previous: nil, current: .authorizedAlways, awaitingPermission: false))
        XCTAssertFalse(LocationResolver.shouldNotifyAuthorizationGranted(previous: .authorizedAlways, current: .authorizedAlways, awaitingPermission: false),
                       "이미 허용된 상태의 초기 콜백은 무시해야 한다")
        XCTAssertFalse(LocationResolver.shouldNotifyAuthorizationGranted(previous: .notDetermined, current: .authorizedAlways, awaitingPermission: true),
                       "권한 창 응답을 기다리는 중인 요청은 자체적으로 requestLocation을 부른다")
        XCTAssertFalse(LocationResolver.shouldNotifyAuthorizationGranted(previous: .notDetermined, current: .denied, awaitingPermission: false))
    }

    func testLocationFailureIsToldApartFromNetworkFailure() async throws {
        let locator = ReactiveLocator(coordinate: nil)
        let (service, _) = try makeService(mode: .current, locator: locator) { _ in }
        XCTAssertFalse(service.isLocationMissing)
        await service.refresh()
        XCTAssertTrue(service.isLocationMissing)
    }

    func testLatePermissionGrantRetriesCurrentModeImmediatelyWithoutWaitingThrottle() async throws {
        let locator = ReactiveLocator(coordinate: nil)
        let box = URLBox()
        let (service, _) = try makeService(mode: .current, locator: locator) { box.append($0) }

        await service.refresh()
        XCTAssertNil(service.forecast)
        XCTAssertNotNil(service.lastError)
        XCTAssertEqual(locator.calls, 1)

        // 스로틀(30초)과 갱신 주기(30분)가 지나지 않았는데도 권한 허용 시 즉시 다시 찾는다.
        locator.coordinate = busan
        locator.grantAuthorization()
        await waitUntil { service.forecast != nil }

        XCTAssertEqual(locator.calls, 2)
        XCTAssertNil(service.lastError)
        XCTAssertEqual(service.locationLabel, "현재 위치")
        XCTAssertEqual(box.count, 1)
    }

    func testLatePermissionGrantSwitchesCurrentThenCityFromCityToCurrentImmediately() async throws {
        let locator = ReactiveLocator(coordinate: nil)
        let box = URLBox()
        let (service, _) = try makeService(mode: .currentThenCity, city: seoul, locator: locator) { box.append($0) }

        await service.refresh()
        XCTAssertEqual(service.locationLabel, "서울특별시")
        XCTAssertNil(service.lastError)

        // 도시 날씨를 받아 오류가 없는 상태에서도 다음 주기(30분)를 기다리지 않고 현재 위치로 갱신한다.
        locator.coordinate = busan
        locator.grantAuthorization()
        await waitUntil { service.locationLabel == "현재 위치" }

        XCTAssertEqual(locator.calls, 2)
        XCTAssertEqual(box.count, 2)
    }

    func testPermissionGrantDoesNotFetchInCityModeOrWhenWidgetDisabled() async throws {
        let locator = ReactiveLocator(coordinate: busan)
        let box = URLBox()
        let (service, settings) = try makeService(mode: .city, city: seoul, locator: locator) { box.append($0) }

        locator.grantAuthorization()
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(locator.calls, 0)
        XCTAssertEqual(box.count, 0)

        settings.settings.weatherLocationMode = .current
        settings.settings.enabledWidgets.remove(.weather)
        locator.grantAuthorization()
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(locator.calls, 0)
        XCTAssertEqual(box.count, 0)
        XCTAssertNil(service.forecast)
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<50 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
private final class ReactiveLocator: LocationProviding {
    var coordinate: Coordinate?
    var onAuthorizationGranted: (@MainActor () -> Void)?
    private(set) var calls = 0

    init(coordinate: Coordinate?) { self.coordinate = coordinate }

    func currentCoordinate() async -> Coordinate? {
        calls += 1
        return coordinate
    }

    func grantAuthorization() {
        onAuthorizationGranted?()
    }
}

private final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    var count: Int { lock.withLock { urls.count } }
    func append(_ url: URL) { lock.withLock { urls.append(url) } }
}
