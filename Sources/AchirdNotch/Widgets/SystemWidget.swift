import AchirdCore
import SwiftUI

/// 시스템 상태 위젯(CPU·온도·GPU·메모리·네트워크·디스크)이자 온도 경고 라이브 액티비티 제공자.
/// 펼침 동안에만 `SystemMonitor` 를 활성으로 두고, 온도 경고는 monitor 가 비활성에서도 온도만 따로 잰다.
@MainActor
final class SystemWidget: NotchWidget, ActivitySource {
    let id = WidgetID.system
    let preferredWidth: CGFloat = 228

    /// 보이는 줄 수에 맞춘 높이(`WidgetHeights.system`). 줄 숨김은 설정이라 바뀌면 컨트롤러가 페이지를 다시 계산한다.
    var preferredHeight: CGFloat {
        let hidden = settings.settings.hiddenSystemItems
        let shown = SystemItem.allCases.filter { !hidden.contains($0) }
        return WidgetHeights.system(visibleRows: shown.filter { !$0.isGraph }.count, graphs: shown.contains(where: \.isGraph))
    }

    private let monitor: SystemMonitor
    private let settings: SettingsStore

    init(monitor: SystemMonitor, settings: SettingsStore) {
        self.monitor = monitor
        self.settings = settings
        applyAlertSettings()
        observeContinuously({ [weak self] in
            _ = self?.settings.settings.enabledActivities
            _ = self?.settings.settings.tempAlertCelsius
            _ = self?.settings.settings.enabledWidgets
            _ = self?.settings.settings.hiddenSystemItems
        }, onChange: { [weak self] in self?.applyAlertSettings() })
        observeContinuously({ [weak self] in _ = self?.monitor.tempAlertActive },
                            onChange: { NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil) })
    }

    private func applyAlertSettings() {
        let s = settings.settings
        monitor.configureTempAlert(enabled: s.enabledActivities.contains(.tempAlert), celsius: s.tempAlertCelsius)
        monitor.configureTrend(enabled: s.enabledWidgets.contains(.system) && SystemItem.allCases.contains { $0.isGraph && !s.hiddenSystemItems.contains($0) })
    }

    // MARK: NotchWidget

    var cardAction: NotchCardAction? {
        NotchCardAction(title: String(localized: "활성 상태 보기 열기"), wholeCard: true) { NotchCardAction.openApp("com.apple.ActivityMonitor") }
    }

    func makeExpandedView() -> AnyView { AnyView(SystemWidgetView(monitor: monitor, settings: settings)) }
    func start() { monitor.setActive(true) }
    func stop() { monitor.setActive(false) }

    // MARK: ActivitySource

    var activities: [LiveActivity] {
        monitor.tempAlertActive ? [LiveActivity(kind: .tempAlert, id: "tempAlert")] : []
    }

    func makeWingsView(for activity: LiveActivity) -> NotchWings {
        NotchWings(leading: Image(systemName: "thermometer.high").foregroundStyle(.red)
                       .font(.system(size: 12, weight: .semibold))
                       .accessibilityHidden(true),
                   trailing: TempAlertWingText(monitor: monitor))
    }
}

/// 온도 경고 오른쪽 날개. monitor 를 직접 읽어 접힌 동안에도 값이 따라간다.
private struct TempAlertWingText: View {
    let monitor: SystemMonitor

    var body: some View {
        let degrees = monitor.alertTemperature.map { Int($0.rounded()) }
        Text(degrees.map { "\($0)°" } ?? "")
            .monospacedDigit()
            .foregroundStyle(.red)
            .font(.system(size: 12, weight: .semibold))
            .accessibilityLabel(degrees.map { "CPU 온도 높음 \($0)도" } ?? "CPU 온도 높음")
    }
}

private struct SystemWidgetView: View {
    let monitor: SystemMonitor
    let settings: SettingsStore
    @State private var scrub: Double?
    private static let dash = "—"

    var body: some View {
        let s = monitor.snapshot
        let hidden = settings.settings.hiddenSystemItems // 설정에서 숨긴 줄은 그리지 않는다.
        VStack(alignment: .leading, spacing: 2) {
            let lines = readings(s).filter { !hidden.contains($0.item) }
            if !lines.isEmpty { chart(lines).padding(.bottom, WidgetHeights.systemGraphSpacing - 2) }
            if !hidden.contains(.temperature) {
                let temp = s?.dieTemp
                let tempState = temp.flatMap { $0.maximum >= 90 ? String(localized: ", 위험") : ($0.maximum >= 82 ? String(localized: ", 높음") : nil) } ?? ""
                pairRow(String(localized: "row.temperature", defaultValue: "온도"), temp.map { (String(localized: "평균 "), "\(Int($0.average.rounded()))°", String(localized: "최고 "), "\(Int($0.maximum.rounded()))°") },
                        secondColor: tempColor(temp?.maximum),
                        accessibility: temp.map { String(localized: "온도, 평균 \(Int($0.average.rounded()))도, 최고 \(Int($0.maximum.rounded()))도\(tempState)") } ?? String(localized: "온도, 정보 없음"))
            }
            if !hidden.contains(.network) {
                let netAccess = s?.netInBytesPerSec.flatMap { down in
                    s?.netOutBytesPerSec.map { String(localized: "네트워크, 받기 \(CompactText.rate(down)), 보내기 \(CompactText.rate($0))") }
                } ?? String(localized: "네트워크, 정보 없음")
                rateRow(String(localized: "row.network", defaultValue: "네트워크"), s?.netInBytesPerSec, "↓ ", s?.netOutBytesPerSec, "↑ ", accessibility: netAccess)
            }
            if !hidden.contains(.disk) {
                let diskAccess = s?.diskReadBytesPerSec.flatMap { read in
                    s?.diskWriteBytesPerSec.map { String(localized: "디스크, 읽기 \(CompactText.rate(read)), 쓰기 \(CompactText.rate($0))") }
                } ?? String(localized: "디스크, 정보 없음")
                rateRow(String(localized: "디스크"), s?.diskReadBytesPerSec, String(localized: "읽기 "), s?.diskWriteBytesPerSec, String(localized: "쓰기 "), accessibility: diskAccess)
            }
        }
        .font(.system(size: 11))
        .padding(NotchLayout.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 그래프의 선 하나. 선 모양은 이름 앞 표식과 같다.
    private struct Reading: Identifiable {
        let item: SystemItem
        let label: String
        let value: Double?
        let points: [(x: Double, y: Double)]
        let tint: Color
        let stroke: StrokeStyle
        let accessibility: String
        var id: SystemItem { item }
    }

    private func readings(_ s: SystemSnapshot?) -> [Reading] {
        let gpu = s?.gpuUtilization.map { Double($0) / 100 }
        let memory = s.flatMap { $0.memoryTotalBytes > 0 ? $0 : nil }
        func usage(_ item: SystemItem, _ label: String, _ value: Double?, _ points: [(x: Double, y: Double)], _ quiet: Double) -> Reading {
            Reading(item: item, label: label, value: value, points: points, tint: usageColor(value).opacity(quiet), stroke: TrendLine.stroke,
                    accessibility: "\(label), \(value.map { "\(Int(($0 * 100).rounded()))%" } ?? String(localized: "정보 없음"))\((value ?? 0) >= 0.9 ? String(localized: ", 높음") : "")")
        }
        return [
            usage(.cpu, "CPU", s?.cpuUsage, monitor.trend.line(\.cpu), 1),
            usage(.gpu, "GPU", gpu, monitor.trend.line(\.gpu), 0.5),
            Reading(item: .memory, label: String(localized: "메모리"), value: memory.map { Double($0.memoryUsedBytes) / Double($0.memoryTotalBytes) },
                    points: monitor.trend.line(\.memory), tint: pressureColor(memory?.memoryPressure ?? 1).opacity(0.7),
                    stroke: StrokeStyle(lineWidth: TrendLine.width, lineCap: .round, dash: [0.1, 3.5]),
                    accessibility: String(localized: "메모리, \(memory.map { CompactText.memory(used: $0.memoryUsedBytes, total: $0.memoryTotalBytes) } ?? String(localized: "정보 없음"))\(pressureLabel(memory?.memoryPressure ?? 1))")),
        ]
    }

    /// 세 값이 같은 0~100% 눈금을 쓰므로 한 그래프에 겹쳐 최근 1분을 보인다.
    private func chart(_ lines: [Reading]) -> some View {
        VStack(spacing: 5) {
            // 셋 다 100% 면 폭이 모자라 글자를 한 단계 줄인다.
            ViewThatFits(in: .horizontal) { legend(lines, size: 11); legend(lines, size: 9.5) }
                .frame(height: 15)
            GeometryReader { proxy in
                TrendLine.grid(proxy.size)
                // 앞선 항목이 위에 오게 거꾸로 그린다.
                ForEach(lines.reversed()) { line in
                    Path { $0.addLines(TrendLine.place(line.points, in: proxy.size)) }.stroke(line.tint, style: line.stroke)
                }
            }
            .clipped()
            .overlay {
                if let scrub {
                    GraphCrosshair(x: scrub, marks: lines.compactMap { line in TrendLine.value(at: scrub, in: line.points).map { ($0, line.tint) } })
                }
            }
            .scrubs($scrub)
            .accessibilityHidden(true)
        }
        .frame(height: WidgetHeights.systemGraphHeight)
        .help("최근 1분")
    }

    private func legend(_ lines: [Reading], size: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(lines) { line in
                if line.id != lines.first?.id { Spacer(minLength: 4) }
                HStack(spacing: 3) {
                    Path { $0.addLines([CGPoint(x: 1, y: 1), CGPoint(x: 9, y: 1)]) }
                        .stroke(line.tint, style: line.stroke).frame(width: 10, height: 2)
                    Text(line.label).font(.system(size: size - 1.5)).foregroundStyle(.notchTertiary)
                    // 그래프를 훑는 동안은 그때의 값.
                    Text((scrub.map { TrendLine.value(at: $0, in: line.points) } ?? line.value).map { "\(Int(($0 * 100).rounded()))%" } ?? Self.dash)
                        .font(.system(size: size, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(line.item == .memory ? pressureColor(monitor.snapshot?.memoryPressure ?? 1) : usageColor(line.value))
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(line.accessibility)
            }
        }
    }

    private func pressureLabel(_ level: Int) -> String {
        switch level {
        case 4: String(localized: ", 압박 위험")
        case 2: String(localized: ", 압박 경고")
        default: ""
        }
    }

    private func usageColor(_ fraction: Double?) -> Color {
        // 바쁘게 일하는 것은 고장이 아니다. 거의 다 쓸 때만 알린다.
        (fraction ?? 0) >= 0.9 ? .orange : .white
    }

    private func tempColor(_ celsius: Double?) -> Color {
        guard let celsius else { return .white }
        if celsius >= 90 { return .red }
        if celsius >= 82 { return .orange }
        return .white
    }

    /// 1 정상, 2 경고, 4 위험.
    private func pressureColor(_ level: Int) -> Color {
        switch level {
        case 4: .red
        case 2: .orange
        default: .white
        }
    }

    private func rateRow(_ label: String, _ a: Double?, _ aMark: String, _ b: Double?, _ bMark: String, accessibility: String) -> some View {
        pairRow(label, a.flatMap { a in b.map { (aMark, CompactText.rate(a), bMark, CompactText.rate($0)) } }, accessibility: accessibility)
    }

    /// 값 둘을 한 줄에. 이름표는 흐리게, 값은 밝게.
    private func pairRow(_ label: String, _ pair: (String, String, String, String)?, secondColor: Color = .white, accessibility: String) -> some View {
        HStack(spacing: 0) {
            Text(label).foregroundStyle(.notchTertiary)
            Spacer(minLength: 4)
            HStack(spacing: 10) {
                if let pair {
                    // 세 줄의 값이 같은 두 세로줄에 선다.
                    Group {
                        Text(pair.0).foregroundStyle(.notchTertiary) + Text(pair.1)
                        Text(pair.2).foregroundStyle(.notchTertiary) + Text(pair.3).foregroundStyle(secondColor)
                    }
                    .frame(width: 76, alignment: .trailing)
                } else {
                    Text(Self.dash)
                }
            }
            .monospacedDigit().foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(height: 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
    }
}

private extension SystemItem {
    /// 1분 그래프의 선으로 보이는 항목. 나머지는 아래 글자 줄이다.
    var isGraph: Bool { self == .cpu || self == .gpu || self == .memory }
}
