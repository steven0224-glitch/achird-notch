import AchirdCore
import SwiftUI

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Widgets/Weather/WeatherWidgetView.swift, Sapphire/Services/Weather/WeatherViewModel.swift (AGPL-3.0):
//   위젯에 보일 항목(멀티컬러 아이콘·현재 기온·도시 이름·상태 문구·시간별 예보)과 값이 없을 때의 "불러오는 중" 자리표시만 참고.
//   코드는 새로 썼다(Sapphire 의 스타일·내비게이션 의존 없음).

/// 날씨 위젯. 값은 `WeatherService` 가 갱신 주기에 맞춰 가져오고, 위젯은 펼칠 때 오래됐으면 한 번 더 확인한다.
@MainActor
final class WeatherWidget: NotchWidget {
    let id = WidgetID.weather
    let preferredWidth: CGFloat = 444
    /// 예보·불러오는 중·오류에 맞춘 높이(`WidgetHeights.weather`).
    var preferredHeight: CGFloat {
        WidgetHeights.weather(hasForecast: service.forecast != nil, hasError: service.lastError != nil, days: service.forecast?.days.count ?? 0)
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

    func makeExpandedView() -> AnyView { AnyView(WeatherWidgetView(service: service, motion: motion, settings: settings)) }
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
    let settings: SettingsStore
    /// 포인터가 가리킨 시간 칸.
    @State private var pointed: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 펼쳐 둔 채 해가 져도 하늘과 아이콘이 따라간다.
        TimelineView(.everyMinute) { card(at: max($0.date, .now)) }
    }

    /// 날씨 앱의 큰 위젯과 같은 배치: 왼쪽 위 장소와 기온, 오른쪽 위 상태, 시간별 예보, 맨 아래 닷새 예보와 자세한 값.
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
                        .padding(.horizontal, -8) // 칸 안 글자의 양끝을 위 글자와 맞춘다.
                    if !forecast.days.isEmpty {
                        Rectangle().fill(.white.opacity(0.22)).frame(height: 0.5).padding(.vertical, 8)
                        HStack(spacing: 18) {
                            week(forecast)
                            facts(forecast, now: now).frame(width: 118)
                        }
                        .frame(height: CGFloat(forecast.days.count) * WidgetHeights.weatherDayHeight)
                    }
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
        // 시간별 칸을 가리키면 그 시간의 날씨를 여기에 보인다.
        let slots = f.slots(now: now, later: true)
        let hour: HourPoint? = pointed.flatMap { slots.indices.contains($0) ? slots[$0] : nil }.flatMap { if case let .hour(p) = $0 { p } else { nil } }
        return VStack(alignment: .trailing, spacing: 1) {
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
                Image(systemName: hour.map { symbolName(forWMOCode: $0.weatherCode, isDay: $0.isDay) } ?? symbolName(forWMOCode: f.weatherCode, isDay: f.isDay(at: now)))
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 14))
                    .accessibilityHidden(true) // 아래에 같은 날씨 문구가 있어 중복 읽힘을 막는다.
            }
            .frame(height: 17)
            Text(weatherDescription(forWMOCode: hour?.weatherCode ?? f.weatherCode))
            Group {
                if let hour {
                    Text(verbatim: "\(placeClock(hour.hour)) \(formatTemperature(hour.temperature))")
                } else {
                    Text("최고 \(formatTemperature(f.high)) 최저 \(formatTemperature(f.low))")
                }
            }
            .monospacedDigit()
        }
        .font(.system(size: 11, weight: .semibold))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    // 미끄러지는 칸 표시는 uiarc 의 bar-chart 에서 옮겼다(MIT, Elia Kuratli, github.com/kuratlielia/uiarc).
    private func hourly(_ f: Forecast, now: Date) -> some View {
        let slots = f.slots(now: now, later: true)
        return HStack(spacing: 0) {
            ForEach(slots, id: \.time) { slot in
                Group {
                    switch slot {
                    case let .hour(p):
                        let icon = symbolName(forWMOCode: p.weatherCode, isDay: p.isDay)
                        column(placeClock(p.hour), icon, formatTemperature(p.temperature), says: weatherDescription(forWMOCode: p.weatherCode) + " ")
                    case let .sun(e):
                        column(sunClock(e), e.isRise ? "sunrise.fill" : "sunset.fill", e.isRise ? String(localized: "일출") : String(localized: "일몰"))
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .background {
            GeometryReader { proxy in
                let width = proxy.size.width / CGFloat(max(slots.count, 1))
                if let pointed {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.16))
                        .frame(width: width)
                        .offset(x: CGFloat(pointed) * width)
                        .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0), value: pointed)
                        .transition(.opacity.animation(.easeOut(duration: 0.12)))
                }
            }
            .padding(.vertical, -4)
        }
        .overlay {
            GeometryReader { proxy in
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case let .active(at) = phase { pointed = min(max(Int(at.x / proxy.size.width * CGFloat(slots.count)), 0), slots.count - 1) } else { pointed = nil }
                    }
            }
            .accessibilityHidden(true)
        }
    }

    /// 요일 · 날씨 · 최저~최고 막대. 막대는 닷새 전체의 최저~최고에 놓고, 오늘 줄의 점이 지금 기온이다.
    private func week(_ f: Forecast) -> some View {
        let low = f.days.map(\.low).min() ?? 0, high = max(f.days.map(\.high).max() ?? 1, low + 1)
        return VStack(spacing: 0) {
            ForEach(Array(f.days.enumerated()), id: \.offset) { index, day in
                HStack(spacing: 8) {
                    Text(index == 0 ? String(localized: "오늘") : Calendar.current.shortWeekdaySymbols[day.weekday - 1])
                        .frame(width: 36, alignment: .leading) // "Today"
                    Image(systemName: symbolName(forWMOCode: day.weatherCode, isDay: true))
                        .symbolRenderingMode(.multicolor).font(.system(size: 12)).frame(width: 18)
                    Text(formatTemperature(day.low)).foregroundStyle(.white.opacity(0.75)).frame(width: 28, alignment: .trailing)
                    TemperatureBar(low: (day.low - low) / (high - low), high: (day.high - low) / (high - low),
                                   now: index == 0 ? (f.currentTemperature - low) / (high - low) : nil,
                                   colors: [day.low, (day.low + day.high) / 2, day.high].map(tint))
                    Text(formatTemperature(day.high)).frame(width: 28, alignment: .trailing)
                }
                .frame(height: WidgetHeights.weatherDayHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(index == 0 ? String(localized: "오늘") : Calendar.current.weekdaySymbols[day.weekday - 1]) \(weatherDescription(forWMOCode: day.weatherCode)), 최고 \(formatTemperature(day.high)) 최저 \(formatTemperature(day.low))")
            }
        }
        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
    }

    /// 날씨 앱처럼 기온을 색으로 나타낸다(파랑 → 초록 → 주황).
    private func tint(_ value: Double) -> Color {
        let celsius = settings.settings.temperatureUnit == .fahrenheit ? (value - 32) / 1.8 : value
        let stops: [(Double, Color)] = [(-15, Color(red: 0.42, green: 0.55, blue: 0.98)), (0, Color(red: 0.36, green: 0.78, blue: 0.98)),
                                        (12, Color(red: 0.45, green: 0.85, blue: 0.62)), (22, Color(red: 0.98, green: 0.82, blue: 0.35)),
                                        (32, Color(red: 0.98, green: 0.50, blue: 0.28))]
        guard let next = stops.firstIndex(where: { $0.0 >= celsius }) else { return stops[stops.count - 1].1 }
        guard next > 0 else { return stops[0].1 }
        let a = stops[next - 1], b = stops[next]
        return a.1.mix(with: b.1, by: (celsius - a.0) / (b.0 - a.0))
    }

    /// 응답에 없는 값은 줄째 뺀다.
    private func facts(_ f: Forecast, now: Date) -> some View {
        var rows: [(name: String, value: String)] = []
        if let feels = f.apparentTemperature { rows.append((String(localized: "체감"), formatTemperature(feels))) }
        if let chance = f.days.first?.wetChance { rows.append((String(localized: "강수 확률"), "\(Int(chance.rounded()))%")) }
        if let humidity = f.humidity { rows.append((String(localized: "습도"), "\(Int(humidity.rounded()))%")) }
        if let wind = f.windSpeed { rows.append((String(localized: "바람"), Measurement(value: wind, unit: UnitSpeed.kilometersPerHour).formatted(.measurement(width: .abbreviated, usage: .wind, numberFormatStyle: .number.precision(.fractionLength(0)))))) }
        if let uv = f.days.first?.uvIndex { rows.append((String(localized: "자외선"), "\(Int(uv.rounded()))")) }
        return VStack(spacing: 0) {
            ForEach(rows, id: \.name) { row in
                HStack(spacing: 6) {
                    Text(row.name).foregroundStyle(.white.opacity(0.75))
                    Spacer(minLength: 0)
                    Text(row.value).monospacedDigit()
                }
                .frame(height: WidgetHeights.weatherDayHeight)
                .accessibilityElement(children: .combine)
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .lineLimit(1)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func sunClock(_ e: SunEvent) -> String {
        let parts = e.clock.split(separator: ":").compactMap { Int($0) }
        return parts.count == 2 ? placeClock(parts[0], minute: parts[1]) : e.clock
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

/// 하루 최저~최고 막대. 자리는 모두 0…1.
private struct TemperatureBar: View {
    let low: Double
    let high: Double
    let now: Double?
    let colors: [Color]

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width, start = width * low, length = max(width * (high - low), 5)
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.28))
                Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .frame(width: length).offset(x: min(start, width - length))
                if let now {
                    Circle().fill(.white).frame(width: 5, height: 5)
                        .overlay(Circle().strokeBorder(.black.opacity(0.45), lineWidth: 1).padding(-1))
                        .offset(x: min(max(width * now, 0), width) - 2.5)
                }
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
