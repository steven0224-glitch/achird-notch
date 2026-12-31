import AchirdCore
import SwiftUI

private typealias H = WidgetHeights

/// Claude 기록. 왼쪽은 오늘 일한 시간과 5시간 한도가 오르내린 그래프, 오른쪽은 이레 동안의 하루별 막대. 두 칸의 머리는 같은 꼴이다.
struct ClaudeDayView: View {
    let center: ClaudeCenter
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: H.claudeSpacing) {
            HStack(spacing: 10) {
                Button(action: close) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.backward").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
                        Text("목록")
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.notchSecondary)
                .help("목록으로 돌아가기 (Esc)")
                Text("기록").fontWeight(.semibold)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Capsule().fill(Color.blue.opacity(0.9)).frame(width: 10, height: 4)
                    Text("일한 구간")
                }
                .font(.system(size: 10)).foregroundStyle(.notchTertiary)
                .accessibilityHidden(true)
            }
            .frame(height: H.claudeHeaderHeight)
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                HStack(alignment: .top, spacing: 18) {
                    content(center.daySummary()).frame(maxWidth: .infinity)
                    ClaudeWeekBars(days: center.weekTotals()).frame(width: 160)
                }
            }
        }
        .padding(H.claudePadding)
    }

    @ViewBuilder private func content(_ day: ClaudeDayLog.Summary) -> some View {
        if day.isEmpty {
            Text("오늘은 아직 기록이 없습니다. Claude Code가 일을 시작하면 여기에 쌓입니다.")
                .foregroundStyle(.notchTertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    ClaudeDayTotal(label: String(localized: "오늘"), busy: day.busySeconds, finished: day.finished)
                        .help("여러 세션이 함께 일한 시간은 한 번만 셉니다")
                    Spacer(minLength: 0)
                    if let now = day.limits.last {
                        Text(String(localized: "5시간 한도 ") + Self.percent(now.percent))
                            .font(.system(size: 10)).monospacedDigit().foregroundStyle(.notchTertiary).lineLimit(1)
                    }
                }
                ClaudeDayChart(day: day)
            }
        }
    }

    static func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }
}

/// 두 칸의 머리: 기간 / 일한 시간 · 끝난 작업.
private struct ClaudeDayTotal: View {
    let label: String
    let busy: TimeInterval
    let finished: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 10)).foregroundStyle(.notchTertiary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(KeepAwake.durationText(busy)).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                Text("끝난 작업 \(finished)개").font(.system(size: 10)).foregroundStyle(.notchSecondary)
            }
            .monospacedDigit()
            .lineLimit(1)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// 막대 = 그날 일한 시간, 위 숫자 = 끝난 작업 수. 오늘만 파랑이다.
private struct ClaudeWeekBars: View {
    let days: [ClaudeDayLog.DayTotal]
    @State private var hovered: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let weekday = Date.FormatStyle(locale: AppLanguage.locale).weekday(.abbreviated)
    private static let fullDay = Date.FormatStyle(locale: AppLanguage.locale).month().day().weekday(.abbreviated)

    var body: some View {
        let longest = max(days.map(\.busySeconds).max() ?? 0, 3600)
        let longestDay = days.filter { $0.busySeconds >= 60 }.max { $0.busySeconds < $1.busySeconds }?.day
        VStack(alignment: .leading, spacing: 10) {
            header
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(days, id: \.day) { day in
                    let today = day.day == days.last?.day
                    VStack(spacing: 3) {
                        GeometryReader { proxy in
                            VStack(spacing: 2) {
                                Spacer(minLength: 0)
                                // 가장 긴 날에만 시간을 적어 막대의 눈금으로 쓴다. 나머지는 올리면 머리에 나온다.
                                if day.day == longestDay {
                                    Text(Self.scale(day.busySeconds)).font(.system(size: 9)).foregroundStyle(.notchSecondary).fixedSize().frame(width: 0)
                                }
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(today ? Color.blue.opacity(0.9) : .white.opacity(hovered == day.day ? 0.55 : 0.32))
                                    .frame(height: max(day.busySeconds > 0 ? 3 : 1, (proxy.size.height - 17) * day.busySeconds / longest))
                                    .animation(reduceMotion ? nil : Ease.out(0.15), value: hovered == day.day)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        Text(day.day.formatted(Self.weekday)).font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(today ? .notchSecondary : .notchTertiary)
                    }
                    .monospacedDigit()
                    .contentShape(Rectangle())
                    .onHover { hovered = $0 ? day.day : (hovered == day.day ? nil : hovered) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(day.day.formatted(Self.fullDay))
                    .accessibilityValue(Self.text(day))
                }
            }
        }
    }

    /// 포인터를 올린 날의 값. 없으면 이레 합계.
    private var header: some View {
        let day = days.first { $0.day == hovered }
        let busy = day?.busySeconds ?? days.reduce(0) { $0 + $1.busySeconds }
        let finished = day?.finished ?? days.reduce(0) { $0 + $1.finished }
        return ClaudeDayTotal(label: day.map { $0.day.formatted(Self.fullDay) } ?? String(localized: "지난 7일"), busy: busy, finished: finished)
    }

    /// 막대 폭에 들어가게 한 단위만: "8시간", "40분".
    private static func scale(_ seconds: TimeInterval) -> String {
        seconds >= 3600 ? String(localized: "\(Int((seconds / 3600).rounded()))시간") : String(localized: "\(Int(seconds / 60))분")
    }

    private static func text(_ day: ClaudeDayLog.DayTotal) -> String {
        String(localized: "일한 시간 \(KeepAwake.durationText(day.busySeconds)), 끝난 작업 \(day.finished)개")
    }
}

/// 선 = 5시간 한도, 아래 띠 = Claude 가 일한 구간. 가로축은 같다.
private struct ClaudeDayChart: View {
    let day: ClaudeDayLog.Summary
    @State private var pointer: CGFloat?

    private static let axisWidth: CGFloat = 30
    private static let busyHeight: CGFloat = 5
    private static let labelHeight: CGFloat = 12
    /// 100% 글자가 자기 선에 걸치도록 위에 남기는 반 줄.
    private static let topInset: CGFloat = 5
    private static let clock = Date.FormatStyle(locale: AppLanguage.locale).hour().minute()

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - Self.axisWidth)
            let height = max(1, proxy.size.height - Self.topInset - Self.busyHeight - Self.labelHeight - 9)
            ZStack(alignment: .topLeading) {
                // 한도가 없을 때 안내 글자를 가로지르는 가운데 선과 세로선은 뺀다.
                ForEach(day.limits.isEmpty ? [0.0, 100] : [0.0, 50, 100], id: \.self) { level in
                    let y = height * (1 - level / 100)
                    Rectangle().fill(.white.opacity(level == 0 ? 0.22 : 0.09)).frame(width: width, height: 0.5).offset(y: y)
                    Text("\(Int(level))%").font(.system(size: 9)).monospacedDigit().foregroundStyle(.notchTertiary)
                        .frame(width: Self.axisWidth, height: 10, alignment: .trailing)
                        .offset(x: width, y: y - 5)
                }
                ForEach(day.limits.isEmpty ? [] : ticks(width: width), id: \.self) { tick in
                    Rectangle().fill(.white.opacity(0.09)).frame(width: 0.5, height: height).offset(x: position(tick, width: width))
                }
                if day.limits.isEmpty {
                    Text("한도 정보가 아직 없습니다").font(.system(size: 10)).foregroundStyle(.notchTertiary)
                        .frame(width: width, height: height)
                } else {
                    let points = line(width: width, height: height)
                    area(points, height: height).fill(.white.opacity(0.10))
                    Path { $0.addLines(points) }
                        .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    if let end = points.last {
                        Circle().fill(.white).frame(width: 8, height: 8).position(end)
                    }
                }
                ForEach(Array(day.busy.enumerated()), id: \.offset) { _, range in
                    let x = position(range.lowerBound, width: width)
                    Capsule().fill(Color.blue.opacity(0.9))
                        .frame(width: max(2, position(range.upperBound, width: width) - x), height: Self.busyHeight)
                        .offset(x: min(x, width - 2), y: height + 6)
                }
                timeLabels(width: width).offset(y: height + Self.busyHeight + 9)
                if let pointer { crosshair(at: min(max(pointer, 0), width), width: width, height: height) }
            }
            .offset(y: Self.topInset)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase { pointer = point.x } else { pointer = nil }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("오늘의 5시간 한도 그래프")
        .accessibilityValue(day.limits.isEmpty ? String(localized: "한도 정보 없음") : day.limits.map { "\($0.at.formatted(Self.clock)) \(ClaudeDayView.percent($0.percent))" }
            .enumerated().filter { day.limits.count <= 12 || $0.offset % (day.limits.count / 12 + 1) == 0 }
            .map(\.element).joined(separator: ", "))
    }

    private func position(_ date: Date, width: CGFloat) -> CGFloat {
        let length = day.span.upperBound.timeIntervalSince(day.span.lowerBound)
        return width * min(max(date.timeIntervalSince(day.span.lowerBound) / length, 0), 1)
    }

    /// 재지 않은 사이는 마지막 값이 이어진다(계단).
    private func line(width: CGFloat, height: CGFloat) -> [CGPoint] {
        var points: [CGPoint] = []
        for limit in day.limits {
            let point = CGPoint(x: position(limit.at, width: width), y: height * (1 - min(max(limit.percent, 0), 100) / 100))
            if let last = points.last, last.y != point.y { points.append(CGPoint(x: point.x, y: last.y)) }
            points.append(point)
        }
        if let last = points.last { points.append(CGPoint(x: width, y: last.y)) }
        return points
    }

    private func area(_ points: [CGPoint], height: CGFloat) -> Path {
        Path { path in
            guard let first = points.first, let last = points.last else { return }
            path.addLines(points)
            path.addLine(to: CGPoint(x: last.x, y: height))
            path.addLine(to: CGPoint(x: first.x, y: height))
            path.closeSubpath()
        }
    }

    private func timeLabels(width: CGFloat) -> some View {
        ZStack {
            HStack {
                Text(day.span.lowerBound.formatted(Self.clock))
                Spacer()
                Text("지금")
            }
            ForEach(ticks(width: width), id: \.self) { tick in
                Text("\(Calendar.current.component(.hour, from: tick))시").fixedSize()
                    .position(x: position(tick, width: width), y: Self.labelHeight / 2)
            }
        }
        .font(.system(size: 9)).monospacedDigit()
        .foregroundStyle(.notchTertiary)
        .frame(width: width, height: Self.labelHeight)
    }

    /// 세로 눈금: 양 끝 글자와 겹치지 않는 정각. 많으면 2·3·4·6시간마다로 성기게.
    private func ticks(width: CGFloat) -> [Date] {
        let hours = day.span.upperBound.timeIntervalSince(day.span.lowerBound) / 3600
        let step = [1, 2, 3, 4, 6].first { hours / Double($0) <= 5 } ?? 6
        let start = Calendar.current.startOfDay(for: day.span.lowerBound)
        return stride(from: step, to: 24, by: step)
            .compactMap { Calendar.current.date(byAdding: .hour, value: $0, to: start) }
            .filter { day.span.contains($0) && (56...max(56, width - 38)).contains(position($0, width: width)) }
    }

    private func crosshair(at x: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        let length = day.span.upperBound.timeIntervalSince(day.span.lowerBound)
        let time = day.span.lowerBound.addingTimeInterval(length * x / width)
        let value = day.limits.last { $0.at <= time }.map { ClaudeDayView.percent($0.percent) }
        let busy = day.busy.contains { $0.contains(time) }
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(.white.opacity(0.45)).frame(width: 1, height: height + Self.busyHeight + 6).offset(x: x)
            Text([time.formatted(Self.clock), value, busy ? String(localized: "일하는 중") : nil].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: NotchTheme.chipCornerRadius, style: .continuous).fill(Color(white: 0.2)))
                .fixedSize()
                .alignmentGuide(.leading) { size in -min(max(x - size.width / 2, 0), max(width - size.width, 0)) }
        }
        .allowsHitTesting(false)
    }
}
