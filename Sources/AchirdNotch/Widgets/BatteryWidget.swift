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
    let preferredWidth: CGFloat = 444
    /// 정보 유무·어댑터 줄에 맞춘 높이(`WidgetHeights.battery`).
    var preferredHeight: CGFloat {
        WidgetHeights.battery(hasInfo: monitor.info != nil, pluggedIn: monitor.info?.isPluggedIn == true, detailed: true)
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

/// 왼쪽은 잔량과 12시간 그래프, 오른쪽은 자세한 값.
private struct BatteryWidgetView: View {
    let monitor: BatteryMonitor
    @State private var scrub: Double?

    var body: some View {
        Group {
            if let info = monitor.info {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        header(info)
                        TimelineView(.periodic(from: .now, by: 60)) { graph(info, now: $0.date) }
                    }
                    Rectangle().fill(.white.opacity(0.09)).frame(width: 0.5).accessibilityHidden(true)
                    TimelineView(.periodic(from: .now, by: 60)) { details(info, now: $0.date) }.frame(width: 150)
                }
            } else {
                Text("배터리 정보 없음").foregroundStyle(.notchTertiary)
            }
        }
        .font(.system(size: 11))
        .padding(NotchLayout.cardPadding)
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func graph(_ info: BatteryInfo, now: Date) -> some View {
        let span = monitor.trend.span(now: now)
        let points = monitor.trend.points(percent: info.percent, charging: info.isCharging, now: now)
        let line = points.map { (x: $0.x, y: $0.y) }
        let picked = scrub.flatMap { x in TrendLine.value(at: x, in: line).map { (x: x, y: $0) } }
        return VStack(spacing: 3) {
            BatteryTrendView(points: points, color: isLow(info) ? .red : .white)
                .overlay { if let picked { GraphCrosshair(x: picked.x, marks: [(picked.y, .white)]) } }
                .scrubs($scrub)
            HStack {
                Text(span >= 3600 ? "\(Int(span / 3600))시간 전" : "\(Int(span / 60))분 전")
                Spacer(minLength: 0)
                Text("지금")
            }
            .font(.system(size: 9.5)).foregroundStyle(.notchTertiary)
            .opacity(picked == nil ? 1 : 0)
            .overlay {
                if let picked {
                    let time = now.addingTimeInterval(-span * (1 - picked.x)).formatted(date: .omitted, time: .shortened)
                    ScrubLabel(x: picked.x, text: "\(time)  \(Int((picked.y * 100).rounded()))%")
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// 읽지 못한 값은 줄째 뺀다.
    private func details(_ info: BatteryInfo, now: Date) -> some View {
        var rows: [(name: String, value: String)] = []
        if let watts = info.systemWatts { rows.append((String(localized: "쓰는 전력"), Self.watts(watts))) }
        if info.isCharging, let watts = info.batteryWatts, watts > 0 { rows.append((String(localized: "충전 전력"), Self.watts(watts))) }
        if info.isPluggedIn, let watts = info.adapterWatts { rows.append((String(localized: "어댑터"), "\(watts)W")) }
        if let change = monitor.trend.change(over: 3600, percent: info.percent, now: now) {
            rows.append((String(localized: "최근 1시간"), change == 0 ? String(localized: "변화 없음") : "\(change > 0 ? "+" : "−")\(abs(change))%"))
        }
        if let capacity = info.maxCapacityPercent { rows.append((String(localized: "최대 용량"), "\(capacity)%")) }
        if let cycles = info.cycleCount { rows.append((String(localized: "사이클"), "\(cycles)")) }
        if let degrees = info.temperatureCelsius { rows.append((String(localized: "온도"), formatTemperature(degrees))) }
        return VStack(spacing: 0) {
            ForEach(rows, id: \.name) { row in
                HStack(spacing: 6) {
                    Text(row.name).foregroundStyle(.notchTertiary)
                    Spacer(minLength: 0)
                    Text(row.value).foregroundStyle(.white).monospacedDigit()
                }
                .lineLimit(1)
                .frame(maxHeight: 24)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private static func watts(_ value: Double) -> String { value < 10 ? String(format: "%.1fW", value) : "\(Int(value.rounded()))W" }

    private func isLow(_ info: BatteryInfo) -> Bool { info.percent <= 20 && !info.isPluggedIn }

    private func header(_ info: BatteryInfo) -> some View {
        HStack(alignment: .center, spacing: 4) {
            PopNumber("\(info.percent)%", size: 34)
                .font(.system(size: 34, weight: .semibold))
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
                    Text(status(info)).foregroundStyle(.white)
                }
                .font(.system(size: 12, weight: .medium))
                if let detail = remaining(info) { Text(detail).foregroundStyle(.notchTertiary) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityElement(children: .combine)
        }
        .padding(.vertical, -5) // 큰 숫자 위아래의 빈 줄 높이를 뺀다.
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
