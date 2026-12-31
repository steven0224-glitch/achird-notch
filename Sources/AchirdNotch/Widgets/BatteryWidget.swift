import AchirdCore
import SwiftUI

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Live activities/BoringBattery.swift (GPL-3.0):
//   충전 중 번개 · 전원만 연결 시 플러그 아이콘 규칙, 20% 이하 방전 중 빨강 / 충전 중 초록 색 규칙.
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Widgets/Battery/BatteryWidgetView.swift (AGPL-3.0):
//   위젯에 보이는 항목(온도·배터리 최대 용량 %·사이클 수)과 어댑터 연결 상태 표시. 코드는 새로 썼다(스타일 의존 없음).

/// 배터리 위젯이자 전원 연결·분리·부족 경고 라이브 액티비티 제공자.
/// `BatteryMonitor` 는 앱이 도는 동안 계속 전원 변화를 받으므로(펼침과 무관), 접힌 날개의 퍼센트도 항상 최신이다.
/// 펼침 동안에만 `setActive` 로 센서 온도 읽기를 켠다.
@MainActor
final class BatteryWidget: NotchWidget, ActivitySource {
    let id = WidgetID.battery
    let preferredWidth: CGFloat = 180
    /// 정보 유무·어댑터 줄에 맞춘 높이(`WidgetHeights.battery`).
    var preferredHeight: CGFloat {
        WidgetHeights.battery(hasInfo: monitor.info != nil, pluggedIn: monitor.info?.isPluggedIn == true)
    }

    private let monitor: BatteryMonitor

    init(monitor: BatteryMonitor) {
        self.monitor = monitor
        observeContinuously({ [weak self] in _ = self?.monitor.events },
                            onChange: { NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil) })
    }

    // MARK: NotchWidget

    var cardAction: NotchCardAction? {
        NotchCardAction(title: String(localized: "배터리 설정 열기"), wholeCard: true) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(url) }
        }
    }

    func makeExpandedView() -> AnyView { AnyView(BatteryWidgetView(monitor: monitor)) }
    func start() { monitor.setActive(true) }
    func stop() { monitor.setActive(false) }

    // MARK: ActivitySource

    var activities: [LiveActivity] {
        monitor.liveEvents.map { LiveActivity(kind: $0.event.activityKind, id: $0.event.logName, expiresAt: $0.expiresAt) }
    }

    func makeWingsView(for activity: LiveActivity) -> NotchWings {
        let low = activity.kind == .batteryLow
        return NotchWings(leading: BatteryWingView(monitor: monitor, isLowWarning: low, side: .icon),
                          trailing: BatteryWingView(monitor: monitor, isLowWarning: low, side: .percent))
    }
}

/// 날개: 왼쪽 남은 양 고리(가운데 충전 중 번개 · 연결만 플러그 · 부족 느낌표), 오른쪽 퍼센트. 부족 경고는 빨강.
/// 값은 `monitor.info` 를 직접 읽으므로 접힌 동안에도 이벤트 중에 숫자가 따라간다(날개 폭도 다시 잰다).
private struct BatteryWingView: View {
    enum Side { case icon, percent }

    let monitor: BatteryMonitor
    let isLowWarning: Bool
    let side: Side

    var body: some View {
        let info = monitor.info
        let tint: Color = isLowWarning ? .red : (info?.isCharging == true ? .green : .white)
        Group {
            switch side {
            case .icon:
                GaugeRing(percent: Double(info?.percent ?? 0), color: tint, size: 18, symbol: symbol(info))
            case .percent:
                PopNumber(info.map { "\($0.percent)%" } ?? "", size: 12)
                    .accessibilityLabel(wingAccessibilityLabel(info))
            }
        }
        .foregroundStyle(tint)
        .font(.system(size: 12, weight: .semibold))
    }

    private func wingAccessibilityLabel(_ info: BatteryInfo?) -> String {
        guard let info else { return String(localized: "배터리 정보 없음") }
        if isLowWarning { return String(localized: "배터리 부족 \(info.percent)%") }
        if info.isCharging { return String(localized: "배터리 충전 중 \(info.percent)%") }
        if info.isPluggedIn { return String(localized: "전원 연결됨 \(info.percent)%") }
        return String(localized: "배터리 \(info.percent)%")
    }

    private func symbol(_ info: BatteryInfo?) -> String? {
        if isLowWarning { return "exclamationmark" }
        if info?.isCharging == true { return "bolt.fill" }
        return info?.isPluggedIn == true ? "powerplug.fill" : nil
    }
}

private struct BatteryWidgetView: View {
    let monitor: BatteryMonitor
    private static let dash = "—"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let info = monitor.info {
                header(info)
                // 카드가 옆 날씨 카드에 맞춰 커지면 그래프가 남는 높이를 채운다.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let span = monitor.trend.span(now: context.date)
                    VStack(spacing: 2) {
                        BatteryTrendView(points: monitor.trend.points(percent: info.percent, charging: info.isCharging, now: context.date),
                                         color: isLow(info) ? .red : .white)
                        HStack {
                            Text(span >= 3600 ? "\(Int(span / 3600))시간 전" : "\(Int(span / 60))분 전")
                            Spacer(minLength: 0)
                            Text("지금")
                        }
                        .font(.system(size: 9)).foregroundStyle(.notchTertiary)
                    }
                    .accessibilityHidden(true)
                }
                .padding(.top, 7)
                .padding(.bottom, 5)
                HStack(spacing: 0) {
                    fact(String(localized: "사이클"), info.cycleCount.map(String.init))
                    Spacer(minLength: 4)
                    fact(String(localized: "최대 용량"), info.maxCapacityPercent.map { "\($0)%" })
                    Spacer(minLength: 4)
                    // 셋 다 이름을 쓰면 묶음이 붙어 보여 기호를 쓴다. 기호도 없으면 옆 날씨 카드의 기온처럼 읽힌다.
                    HStack(spacing: 2) {
                        Image(systemName: "thermometer.medium").font(.system(size: 8.5)).foregroundStyle(.notchTertiary).accessibilityHidden(true)
                        fact(String(localized: "온도"), info.temperatureCelsius.map(formatTemperature), showsLabel: false)
                    }
                }
            } else {
                Text("배터리 정보 없음").foregroundStyle(.notchTertiary)
            }
        }
        .font(.system(size: 10))
        .padding(NotchLayout.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func isLow(_ info: BatteryInfo) -> Bool { info.percent <= 20 && !info.isPluggedIn }

    private func header(_ info: BatteryInfo) -> some View {
        HStack(alignment: .center, spacing: 4) {
            PopNumber("\(info.percent)%", size: 27)
                .font(.system(size: 27, weight: .semibold))
                .fixedSize() // 100% 와 긴 상태 글이 함께 오면 오른쪽 글이 줄어든다.
                .foregroundStyle(isLow(info) ? .red : .white)
                .accessibilityLabel(isLow(info) ? "배터리 부족 \(info.percent)%" : "배터리 \(info.percent)%")
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                HStack(spacing: 3) {
                    if info.isPluggedIn {
                        Image(systemName: info.isCharging ? "bolt.fill" : "powerplug.fill").font(.system(size: 9))
                            .foregroundStyle(info.isCharging ? .green : .white).accessibilityHidden(true)
                    }
                    Text([status(info), info.isPluggedIn ? info.adapterWatts.map { "\($0)W" } : nil].compactMap { $0 }.joined(separator: " ")).foregroundStyle(.white)
                }
                .font(.system(size: 11))
                if let detail = remaining(info) { Text(detail).foregroundStyle(.notchTertiary) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityElement(children: .combine)
        }
        // 큰 숫자 위아래의 빈 줄 높이를 빼 옆 날씨 카드의 첫 줄과 맞춘다.
        .padding(.vertical, -4)
    }

    private func status(_ info: BatteryInfo) -> String {
        if info.isCharging { return String(localized: "충전 중") }
        if info.isPluggedIn { return info.percent >= 100 ? String(localized: "충전 완료") : String(localized: "충전 멈춤") }
        return String(localized: "배터리 사용 중")
    }

    private func remaining(_ info: BatteryInfo) -> String? {
        guard let minutes = info.minutesRemaining else { return nil }
        return info.isCharging ? String(localized: "\(formatBatteryMinutes(minutes)) 후 완충") : String(localized: "\(formatBatteryMinutes(minutes)) 남음")
    }

    private func fact(_ label: String, _ value: String?, showsLabel: Bool = true) -> some View {
        (Text(showsLabel ? label + " " : "").foregroundStyle(.notchTertiary) + Text(value ?? Self.dash).foregroundStyle(.white))
            .font(.system(size: 10)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.85)
            .accessibilityLabel("\(label), \(value ?? String(localized: "정보 없음"))")
    }
}

/// 최근 잔량 선. 충전한 구간은 초록, 오른쪽 끝 점이 지금이다.
private struct BatteryTrendView: View {
    let points: [BatteryTrend.Point]
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let at = TrendLine.place(points.map { ($0.x, $0.y) }, in: size)
            TrendLine.grid(size)
            // 방금 켰을 때는 오른쪽 끝에 점만 남아 고장 난 그래프처럼 보인다.
            if let first = points.first, first.x > 0.5 {
                Text("잔량 기록을 모으는 중").font(.system(size: 10)).foregroundStyle(.notchTertiary)
                    // 50% 눈금이 글자를 지나지 않게 아래 칸 가운데에 둔다.
                    .frame(width: size.width, height: size.height / 2).offset(y: size.height / 2)
            }
            piece(at, size, charging: false).opacity(0.9)
            piece(at, size, charging: true).opacity(0.9)
            if let last = at.last { Circle().fill(points.last?.charging == true ? .green : color).frame(width: 5, height: 5).position(last) }
        }
    }

    private func piece(_ at: [CGPoint], _ size: CGSize, charging: Bool) -> some View {
        let tint = charging ? Color.green : color
        let segments = at.indices.dropLast().filter { points[$0].charging == charging }
        return ZStack {
            Path { p in
                for i in segments {
                    p.addLines([CGPoint(x: at[i].x, y: size.height), at[i], at[i + 1], CGPoint(x: at[i + 1].x, y: size.height)])
                }
            }
            .fill(tint.opacity(charging ? 0.18 : 0.08))
            Path { p in for i in segments { p.addLines([at[i], at[i + 1]]) } }.stroke(tint, style: TrendLine.stroke)
        }
    }
}
