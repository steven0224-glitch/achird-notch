import Foundation
import Observation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Weather/WeatherService.swift, OpenMeteoService.swift (AGPL-3.0):
//   요청 타임아웃(요청 10초·전체 15초), 실패해도 직전 캐시를 계속 보여 주는 구조, 갱신 중복 방지.
// Sapphire 의 weather.com 키 경로와 CLGeocoder 역지오코딩은 가져오지 않았다(외부 호스트는 Open-Meteo 둘뿐).

/// 날씨 한 벌. 값은 메인 액터에서만 바뀌고, 실패하면 이전 `forecast` 를 그대로 둔다.
@MainActor @Observable
public final class WeatherService {
    public private(set) var forecast: Forecast?
    /// 마지막으로 **성공한** 시각. 오프라인일 때 "N분 전"의 기준이다.
    public private(set) var lastUpdated: Date?
    /// 마지막 시도가 실패했으면 사용자에게 보일 한국어 문장. 성공하면 nil.
    public private(set) var lastError: String?
    /// 마지막 실패가 연결이 아니라 위치 때문이다.
    public private(set) var isLocationMissing = false
    /// `forecast` 의 위치 이름: 현재 위치면 "현재 위치", 아니면 도시 이름.
    public private(set) var locationLabel: String?

    /// 곧 비·눈이 시작된다. 갱신 때만 판정하고, 한 번 알리면 `wetNoticeGap` 동안 다시 알리지 않는다.
    @ObservationIgnored public var onWetSoon: ((WetStart) -> Void)?
    @ObservationIgnored private var lastWetNotice: Date?
    static let wetNoticeGap: TimeInterval = 3 * 3600

    /// 실패한 뒤 다시 시도하기까지 최소 간격(초). 펼칠 때마다 요청이 몰리지 않게 한다.
    static let retryThrottle: TimeInterval = 30

    private struct RequestKey: Equatable {
        var mode: LocationMode
        var city: City?
        var unit: TemperatureUnit
    }

    private enum Failure: Error {
        case noLocation, network, decode

        var message: String {
            switch self {
            case .noLocation: String(localized: "위치를 알 수 없습니다 — 설정에서 도시를 고르세요")
            case .network: String(localized: "날씨 서버에 연결하지 못했습니다")
            case .decode: String(localized: "날씨 응답을 읽지 못했습니다")
            }
        }

        var logKind: String {
            switch self {
            case .noLocation: "noLocation"
            case .network: "network"
            case .decode: "decode"
            }
        }
    }

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let locator: any LocationProviding
    @ObservationIgnored private let eventLog: EventLog?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let fetch: @Sendable (URL) async throws -> Data
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private var appliedKey: RequestKey?
    /// 지금 보이는 예보를 받은 설정.
    @ObservationIgnored private var forecastKey: RequestKey?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// 화면이 꺼지거나 잠겼다. 고정해 펼친 날씨 카드의 하늘도 이때 멈춘다.
    public private(set) var paused = false
    @ObservationIgnored private var authRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var needsLocationRetry = false

    public init(settings: SettingsStore,
                locator: any LocationProviding,
                eventLog: EventLog? = nil,
                now: @escaping () -> Date = { Date() },
                fetch: @escaping @Sendable (URL) async throws -> Data = WeatherService.liveFetch) {
        self.settings = settings
        self.locator = locator
        self.eventLog = eventLog
        self.now = now
        self.fetch = fetch
        locator.onAuthorizationGranted = { [weak self] in
            self?.handleLocationAuthorizationGranted()
        }
    }

    // MARK: 갱신

    /// 지금 한 번 가져온다. 이미 가져오는 중이면 아무것도 하지 않는다. 진행 중 위치·도시·단위가 바뀌면 한 번 더 가져온다.
    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        for _ in 0..<2 {
            needsLocationRetry = false
            let key = currentKey
            appliedKey = key
            lastAttempt = now()
            let clock = ContinuousClock()
            let started = clock.now
            func elapsedMs() -> String {
                let d = started.duration(to: clock.now)
                return String(Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000))
            }

            do {
                // 도시 모드에서는 위치를 묻지 않는다(권한 창이 뜨지 않게).
                let current = key.mode == .city ? nil : await locator.currentCoordinate()
                guard let coordinate = resolveCoordinate(mode: key.mode, current: current, city: key.city) else {
                    throw Failure.noLocation
                }
                let url = OpenMeteo.forecastURL(latitude: coordinate.lat, longitude: coordinate.lon, unit: key.unit)
                let data: Data
                do { data = try await fetch(url) } catch { throw Failure.network }
                let decoded: Forecast
                do { decoded = try OpenMeteo.decodeForecast(data) } catch { throw Failure.decode }

                if key == currentKey {
                    forecast = decoded
                    forecastKey = key
                    lastUpdated = now()
                    lastError = nil
                    locationLabel = current != nil ? String(localized: "현재 위치") : key.city?.name
                    noticeWetStart(decoded.wetStart)
                }
                // 좌표·도시 이름은 남기지 않는다. 종류와 걸린 시간만.
                eventLog?.log("weather", "refresh", ["ok": "yes", "ms": elapsedMs(), "src": current != nil ? "current" : "city"])
            } catch {
                if Task.isCancelled { appliedKey = nil; return } // 이 설정으로는 아직 받지 못했다.
                let failure = (error as? Failure) ?? .network
                if key == currentKey {
                    // 다른 도시나 단위의 값이 새 설정의 값처럼 읽히지 않게 비운다.
                    if forecastKey != key { forecast = nil; lastUpdated = nil; locationLabel = nil }
                    lastError = failure.message
                    isLocationMissing = failure == .noLocation
                }
                eventLog?.log("weather", "refresh", ["ok": "no", "kind": failure.logKind, "ms": elapsedMs()])
            }
            if Task.isCancelled || (currentKey == appliedKey && !needsLocationRetry) { break }
        }
    }

    private func noticeWetStart(_ wet: WetStart?) {
        guard let wet, settings.settings.weatherWetNotice else { return }
        if let last = lastWetNotice, now().timeIntervalSince(last) < Self.wetNoticeGap { return }
        lastWetNotice = now()
        onWetSoon?(wet)
    }

    /// 데이터가 없거나, 지난번이 실패였거나, 갱신 주기를 넘었거나, 날씨 설정(위치 모드·도시·단위)이 바뀌었을 때만 가져온다.
    /// 날씨 위젯이 꺼져 있으면 아무것도 하지 않는다.
    public func refreshIfNeeded() async {
        guard settings.settings.enabledWidgets.contains(.weather) else { return }
        if currentKey == appliedKey {
            let age = lastUpdated.map { now().timeIntervalSince($0) } ?? .infinity
            guard forecast == nil || lastError != nil || age >= refreshInterval else { return }
            if let last = lastAttempt, now().timeIntervalSince(last) < Self.retryThrottle { return }
        }
        await refresh()
    }

    /// 앱이 도는 동안 `weatherRefreshMinutes` 마다(실패 중이면 최대 2분마다) 확인한다. 날씨 위젯이 꺼져 있으면 가져오지 않는다.
    public func start() {
        guard !started else { return }
        started = true
        if !paused { startLoop() }
    }

    public func stop() {
        started = false
        loop?.cancel()
        loop = nil
        authRefreshTask?.cancel()
        authRefreshTask = nil
    }

    /// 화면이 꺼지거나 잠긴 동안 주기 네트워크 갱신을 멈추고, 깨어나면 만료된 경우에만 다시 받는다.
    public func setPaused(_ on: Bool) {
        guard paused != on else { return }
        paused = on
        guard started else { return }
        if on {
            loop?.cancel()
            loop = nil
        } else {
            startLoop()
        }
    }

    private func startLoop() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.tick() else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private func handleLocationAuthorizationGranted() {
        guard settings.settings.enabledWidgets.contains(.weather),
              settings.settings.weatherLocationMode != .city else { return }
        // 진행 중이면 끝난 직후 한 번 더 돌리고, 아니면 스로틀·갱신 주기를 건너뛰고 바로 다시 찾는다.
        if isRefreshing {
            needsLocationRetry = true
            return
        }
        authRefreshTask?.cancel()
        authRefreshTask = Task { [weak self] in
            await self?.refresh()
        }
    }

    func tick() async -> TimeInterval {
        await refreshIfNeeded()
        // 잠금 전에 시작한 갱신이 아직 위치를 기다리면 그 결과는 버려진다. 곧 다시 와서 새로 받는다.
        if isRefreshing { return 5 }
        return lastError == nil ? refreshInterval : min(refreshInterval, 120)
    }

    private var refreshInterval: TimeInterval { TimeInterval(max(1, settings.settings.weatherRefreshMinutes)) * 60 }

    private var currentKey: RequestKey {
        let s = settings.settings
        return RequestKey(mode: s.weatherLocationMode, city: s.weatherCity, unit: s.temperatureUnit)
    }

    // MARK: 네트워크

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral // 디스크 캐시·쿠키 없음
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    /// Open-Meteo 두 호스트(https)만 부른다.
    public static let liveFetch: @Sendable (URL) async throws -> Data = { url in try await fetch(url, session: session) }

    /// 리디렉션도 Open-Meteo 두 호스트(https) 안에서만 따라간다.
    static func fetch(_ url: URL, session: URLSession) async throws -> Data {
        guard OpenMeteo.isAllowed(url) else { throw URLError(.unsupportedURL) }
        let (data, response) = try await session.data(for: URLRequest(url: url), delegate: AllowlistRedirects(allow: OpenMeteo.isAllowed))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
