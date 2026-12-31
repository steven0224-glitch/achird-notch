import AchirdCore
import SwiftUI

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Widgets/Weather/WeatherWidgetView.swift, Sapphire/Services/Weather/WeatherViewModel.swift (AGPL-3.0):
//   위젯에 보일 항목(멀티컬러 아이콘·현재 기온·도시 이름·상태 문구·시간별 예보)과 값이 없을 때의 "불러오는 중" 자리표시만 참고.
//   코드는 새로 썼다(Sapphire 의 스타일·내비게이션 의존 없음).

/// 날씨 위젯(폭 200). 값은 `WeatherService` 가 갱신 주기에 맞춰 가져오고, 위젯은 펼칠 때 오래됐으면 한 번 더 확인한다.
@MainActor
final class WeatherWidget: NotchWidget {
    let id = WidgetID.weather
    let preferredWidth: CGFloat = 200
    /// 예보·불러오는 중·오류에 맞춘 높이(`WidgetHeights.weather`).
    var preferredHeight: CGFloat {
        WidgetHeights.weather(hasForecast: service.forecast != nil, hasError: service.lastError != nil)
    }

    /// 날씨 설정 열기(AppDelegate 가 연결).
    var openSettings: (@MainActor () -> Void)?
    /// 위치를 몰라 예보가 없으면 도시를 고를 설정을, 아니면 날씨 앱을 연다.
    var cardAction: NotchCardAction? {
        if service.forecast == nil, service.lastError != nil {
            return NotchCardAction(title: String(localized: "날씨 설정 열기"), wholeCard: true) { [weak self] in self?.openSettings?() }
        }
        return NotchCardAction(title: String(localized: "날씨 앱 열기"), wholeCard: true) { NotchCardAction.openApp("com.apple.weather") }
    }

    private let service: WeatherService
    private let settings: SettingsStore
    private let motion = SkyMotion()

    private struct ObservedWeatherSettings: Equatable {
        let enabled: Bool
        let mode: LocationMode
        let city: City?
        let unit: TemperatureUnit
        let refreshMinutes: Int

        init(_ s: AppSettings) {
            enabled = s.enabledWidgets.contains(.weather)
            mode = s.weatherLocationMode
            city = s.weatherCity
            unit = s.temperatureUnit
            refreshMinutes = s.weatherRefreshMinutes
        }
    }

    init(service: WeatherService, settings: SettingsStore) {
        self.service = service
        self.settings = settings
        // 위치 모드·도시·단위·갱신 주기가 실제로 바뀌었을 때만 다시 가져온다.
        var last = ObservedWeatherSettings(settings.settings)
        observeContinuously({ [weak self] in _ = self?.settings.settings },
                            onChange: { [weak self] in
            guard let self else { return }
            let next = ObservedWeatherSettings(self.settings.settings)
            guard next != last else { return }
            last = next
            let service = self.service
            Task { await service.refreshIfNeeded() }
        })
    }

    func makeExpandedView() -> AnyView { AnyView(WeatherWidgetView(service: service, motion: motion)) }
    func start() {
        motion.running = true
        Task { [service] in await service.refreshIfNeeded() }
    }
    func stop() { motion.running = false }
}

/// 하늘은 카드가 보이는 동안에만 움직인다.
@MainActor @Observable
private final class SkyMotion {
    var running = false
}

private struct WeatherWidgetView: View {
    let service: WeatherService
    let motion: SkyMotion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 펼쳐 둔 채 해가 져도 하늘과 아이콘이 따라간다.
        TimelineView(.everyMinute) { card(at: max($0.date, .now)) }
    }

    /// 날씨 앱의 가로 위젯과 같은 배치: 왼쪽 위 장소와 기온, 오른쪽 위 상태, 아래 시간별 예보.
    private func card(at now: Date) -> some View {
        ZStack(alignment: .topLeading) {
            if let forecast = service.forecast {
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        place(forecast)
                        Spacer(minLength: 2)
                        condition(forecast, now: now)
                    }
                    Spacer(minLength: 0)
                    hourly(forecast, now: now)
                        .padding(.horizontal, -4) // 칸 안 글자의 양끝을 위 글자와 맞춘다.
                }
                .appears(.skeletonReveal)
            } else if service.lastError == nil {
                skeleton.appears(.skeletonReveal)
            } else {
                emptyState
            }
        }
        .foregroundStyle(.white)
        // 밝은 구름이 글자 뒤를 지날 때도 읽히게 한다.
        .shadow(color: .black.opacity(service.forecast == nil ? 0 : 0.35), radius: 1.5, y: 0.5)
        .shadow(color: .black.opacity(service.forecast == nil ? 0 : 0.35), radius: 6) // 밝은 구름이 글자 뒤로 지나갈 때.
        .padding(.horizontal, NotchLayout.cardPadding + 2)
        .padding(.vertical, NotchLayout.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if let forecast = service.forecast {
                WeatherSkyView(scene: WeatherScene(forecast, at: now), running: motion.running && !service.paused, still: reduceMotion)
                    .accessibilityHidden(true)
                    .transition(.opacity.animation(.easeInOut(duration: 0.4))) // 글자와 함께 나타난다.
            }
        }
    }

    private func place(_ f: Forecast) -> some View {
        VStack(alignment: .leading, spacing: -2) {
            HStack(spacing: 3) {
                Text(service.locationLabel ?? "").lineLimit(1).minimumScaleFactor(0.85)
                if service.locationLabel == String(localized: "현재 위치") {
                    Image(systemName: "location.fill").font(.system(size: 8)).accessibilityHidden(true)
                }
            }
            .font(.system(size: 13, weight: .semibold))
            let text = formatTemperature(f.currentTemperature)
            let size: CGFloat = text.count > 3 ? 33 : 36 // "-18°" 가 오른쪽 "최고" 에 붙지 않게.
            PopNumber(text, size: size)
                .font(.system(size: size, weight: .light))
                .fixedSize() // 옆 글자에 눌리면 숫자가 겹친다.
                .offset(x: f.currentTemperature < 0 ? 0 : -2) // 큰 숫자는 왼쪽 여백이 넓어 장소 이름보다 안쪽에서 시작한다.
        }
        .accessibilityElement(children: .combine)
    }

    private func condition(_ f: Forecast, now: Date) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            HStack(spacing: 5) {
                // 마지막 시도가 실패한 채 이전 값을 보이는 중: 얼마나 오래된 값인지 알린다. 10분 안의 값은 지금 날씨와 다르지 않다.
                if service.lastError != nil, let updated = service.lastUpdated, now.timeIntervalSince(updated) >= 600 {
                    let age = ageText(since: updated, now: now)
                    HStack(spacing: 3) {
                        Image(systemName: service.isLocationMissing ? "location.slash" : "wifi.slash").font(.system(size: 9))
                        Text(age).font(.system(size: 10))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(service.isLocationMissing ? String(localized: "위치를 알 수 없음") : String(localized: "연결 안 됨")), 마지막 갱신 \(age)")
                    .help(service.lastError ?? "")
                }
                Image(systemName: symbolName(forWMOCode: f.weatherCode, isDay: f.isDay(at: now)))
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 14))
                    .accessibilityHidden(true) // 아래에 같은 날씨 문구가 있어 중복 읽힘을 막는다.
            }
            .frame(height: 17)
            Text(weatherDescription(forWMOCode: f.weatherCode))
            Text("최고 \(formatTemperature(f.high)) 최저 \(formatTemperature(f.low))").monospacedDigit()
        }
        .font(.system(size: 11, weight: .semibold))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func hourly(_ f: Forecast, now: Date) -> some View {
        HStack(spacing: 0) {
            ForEach(f.slots(now: now), id: \.time) { slot in
                Group {
                    switch slot {
                    case let .hour(p):
                        let icon = symbolName(forWMOCode: p.weatherCode, isDay: p.isDay)
                        column(String(localized: "weather.hour", defaultValue: "\(p.hour)시"), icon, formatTemperature(p.temperature), says: weatherDescription(forWMOCode: p.weatherCode) + " ")
                    case let .sun(e):
                        column(e.clock, e.isRise ? "sunrise.fill" : "sunset.fill", e.isRise ? String(localized: "일출") : String(localized: "일몰"))
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func column(_ time: String, _ icon: String, _ value: String, says: String = "") -> some View {
        VStack(spacing: 3) {
            Text(time).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
            Image(systemName: icon)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 14))
                .frame(height: 17)
            Text(value).font(.system(size: value.count > 3 ? 11 : 12, weight: .semibold))
        }
        .monospacedDigit()
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(time) \(says)\(value)")
    }

    /// 불러오는 동안 실제 배치와 같은 자리의 막대.
    private var skeleton: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBar(width: 62)
                    SkeletonBar(width: 48, height: 28)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 6) {
                    SkeletonBar(width: 30)
                    SkeletonBar(width: 72)
                }
            }
            HStack(spacing: 0) {
                ForEach(0 ..< 6, id: \.self) { _ in
                    SkeletonBar(width: 18, height: 34).frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("날씨를 불러오는 중")
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 20))
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
            Text(service.lastError ?? "")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }
}
