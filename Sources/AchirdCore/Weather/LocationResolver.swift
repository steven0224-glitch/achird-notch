import CoreLocation
import Foundation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Weather/WeatherService.swift (AGPL-3.0):
//   권한 상태별 분기(허용 → requestLocation, 거부·제한 → 포기), 위치 요청 타임아웃, 위치 확정 못 하면 포기하고 다음 수단으로.
// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/managers/LockScreenWeatherManager.swift (GPL-3.0):
//   `requestLocation()` 한 번에 CheckedContinuation 하나를 매다는 구조.
// 역지오코딩(CLGeocoder)은 Apple 서버를 부르므로 쓰지 않는다. 현재 위치의 이름은 "현재 위치"로 표시한다.

/// 위치 모드에 따라 쓸 좌표를 정한다. `.city` 는 현재 위치를, `.current` 는 도시를 보지 않는다.
public func resolveCoordinate(mode: LocationMode, current: Coordinate?, city: City?) -> Coordinate? {
    let cityCoordinate = city.map { (lat: $0.latitude, lon: $0.longitude) }
    switch mode {
    case .current: return current
    case .city: return cityCoordinate
    case .currentThenCity: return current ?? cityCoordinate
    }
}

/// 현재 위치를 한 번 알려 준다. 못 알면(권한 거부·시간 초과·오류) nil.
@MainActor
public protocol LocationProviding: AnyObject {
    func currentCoordinate() async -> Coordinate?
    /// 거부·미결정이던 위치 권한이 허용으로 바뀐 직후 불린다.
    var onAuthorizationGranted: (@MainActor () -> Void)? { get set }
}

public extension LocationProviding {
    var onAuthorizationGranted: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
}

/// `CLLocationManager` 한 번 요청. 정확도는 `kCLLocationAccuracyReduced`(대략 위치)로 충분하다.
/// 권한이 아직 정해지지 않았으면 이 호출이 When-In-Use 권한 창을 띄운다.
@MainActor
public final class LocationResolver: NSObject, LocationProviding, CLLocationManagerDelegate {
    public var onAuthorizationGranted: (@MainActor () -> Void)?
    // 처음 쓸 때 만든다: 도시 모드만 쓰면 CoreLocation 을 건드리지 않는다.
    private lazy var manager: CLLocationManager = {
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyReduced
        lastStatus = m.authorizationStatus
        return m
    }()
    private var waiter: CheckedContinuation<Coordinate?, Never>?
    private var timeout: Task<Void, Never>?
    private var awaitingPermission = false
    private var lastStatus: CLAuthorizationStatus?
    private var lastLocation: CLLocation?
    static let fallbackAge: TimeInterval = 12 * 3600

    public override init() { super.init() }

    static func isAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        status != .notDetermined && status != .denied && status != .restricted
    }

    /// 대기 중인 권한 요청이 없을 때 비허용에서 허용으로 바뀐 경우에만 재조회 신호를 보낸다.
    static func shouldNotifyAuthorizationGranted(previous: CLAuthorizationStatus?,
                                                 current: CLAuthorizationStatus,
                                                 awaitingPermission: Bool) -> Bool {
        !awaitingPermission && !(previous.map(isAuthorized) ?? false) && isAuthorized(current)
    }

    /// 허용했는데도 지금 위치를 못 찾으면(Wi-Fi 꺼짐 등) 최근 위치로 답한다. 몇 시간 전 날씨를 계속 보이는 것보다 그곳의 지금 날씨가 낫다.
    static func fallback(_ last: CLLocation?, now: Date = Date()) -> Coordinate? {
        guard let last, last.horizontalAccuracy >= 0, CLLocationCoordinate2DIsValid(last.coordinate),
              now.timeIntervalSince(last.timestamp) < fallbackAge else { return nil }
        return (lat: last.coordinate.latitude, lon: last.coordinate.longitude)
    }

    /// 후보 가운데 유효하고 가장 최근인 위치를 고른다(만료된 캐시가 시스템 최근 위치를 가리지 않게).
    static func fallback(candidates: [CLLocation?], now: Date = Date()) -> Coordinate? {
        candidates.compactMap { $0 }
            .sorted { $0.timestamp > $1.timestamp }
            .lazy.compactMap { fallback($0, now: now) }.first
    }

    private func finishWithoutFix() {
        finish(Self.isAuthorized(manager.authorizationStatus) ? Self.fallback(candidates: [lastLocation, manager.location]) : nil)
    }

    public func currentCoordinate() async -> Coordinate? {
        guard waiter == nil else { return nil } // 이미 기다리는 요청이 있으면 겹치지 않는다
        let status = manager.authorizationStatus
        lastStatus = status
        if status == .denied || status == .restricted { return nil }
        let patience: Duration = status == .notDetermined ? .seconds(60) : .seconds(15) // 권한 창 응답 시간 포함
        return await withCheckedContinuation { continuation in
            waiter = continuation
            timeout = Task { [weak self] in
                try? await Task.sleep(for: patience)
                if !Task.isCancelled { self?.finishWithoutFix() }
            }
            if status == .notDetermined {
                awaitingPermission = true
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
        }
    }

    private func finish(_ coordinate: Coordinate?) {
        timeout?.cancel()
        timeout = nil
        awaitingPermission = false
        guard let continuation = waiter else { return }
        waiter = nil
        continuation.resume(returning: coordinate)
    }

    private func authorizationChanged(_ status: CLAuthorizationStatus) {
        let previous = lastStatus
        lastStatus = status
        if status == .denied || status == .restricted { lastLocation = nil }
        if waiter != nil, awaitingPermission {
            switch status {
            case .denied, .restricted: finish(nil)
            case .notDetermined: break
            default:
                awaitingPermission = false
                manager.requestLocation()
            }
            return
        }
        // 늦게 허용했거나 시스템 설정에서 허용으로 바뀌면 다음 주기를 기다리지 않고 바로 다시 찾게 알린다.
        if Self.shouldNotifyAuthorizationGranted(previous: previous, current: status, awaitingPermission: false) {
            onAuthorizationGranted?()
        }
    }

    nonisolated public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.authorizationChanged(status) }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        let coordinate: Coordinate = (lat: last.coordinate.latitude, lon: last.coordinate.longitude)
        Task { @MainActor in
            self.lastLocation = last
            self.finish(coordinate)
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Task { @MainActor in self.finishWithoutFix() }
    }
}
