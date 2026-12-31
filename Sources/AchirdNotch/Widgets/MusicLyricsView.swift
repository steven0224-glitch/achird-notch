import AchirdCore
import SwiftUI

/// 현재 구절을 가운데 두고 앞뒤 가사를 함께 올린다.
struct MusicLyricsView: View {
    let lyrics: TrackLyrics
    let elapsed: Double
    let duration: Double?
    let playing: Bool
    var rate = 1.0
    var playbackLines: [LyricLine] = []
    var scrubbing = false
    var seekGeneration: UInt = 0
    var onReadingChanged: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lastSample = LyricPlaybackSample()
    @State private var roll: LyricRoll?

    var body: some View {
        Group {
            switch lyrics {
            case .synced(let lines):
                syncedLine(in: lines)
            case .plain(let text):
                let verse = LyricDisplayTiming.index(in: playbackLines, at: elapsed).map { playbackLines[$0].text }
                PlainLyricsButton(text: text, estimatedVerse: verse, onReadingChanged: onReadingChanged) {
                    if playbackLines.isEmpty {
                        staticPreview(text)
                    } else {
                        syncedLine(in: playbackLines)
                    }
                }
            case .instrumental:
                notice(String(localized: "연주곡"), symbol: "music.note")
            case .unavailable:
                notice(String(localized: "이 곡의 가사를 찾지 못했습니다"), symbol: "text.quote")
            case .koreanOriginalUnavailable:
                notice(String(localized: "한글 원문을 찾지 못했습니다"), symbol: "text.quote")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: WidgetHeights.musicLyricsHeight)
    }

    private func syncedLine(in lines: [LyricLine]) -> some View {
        let index = LyricDisplayTiming.index(in: lines, at: elapsed)
        let words = index.map { lines[$0].text } ?? ""
        let sample = LyricSample(index: index ?? -1, elapsed: elapsed, playing: playing,
                                 scrubbing: scrubbing, seek: seekGeneration, reduced: reduceMotion)
        let now = Date.now
        let upcoming = roll(for: sample, lines: lines, at: now)
        return Group {
            if let upcoming {
                TimelineView(.animation(paused: !playing)) { frame in
                    let position = upcoming.position(at: frame.date)
                    lineStrip(in: lines, position: position)
                        .onChange(of: position == Double(upcoming.target), initial: true) {
                            if position == Double(upcoming.target), roll == upcoming { roll = nil }
                        }
                }
            } else {
                lineStrip(in: lines, position: Double(sample.index))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: WidgetHeights.musicLyricsHeight)
        .clipped()
        .transaction { $0.animation = nil }
        .help(words.isEmpty ? "연주 구간" : words)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.isEmpty ? "연주 구간" : "현재 가사")
        .accessibilityValue(Text(verbatim: words))
        .onChange(of: sample, initial: true) {
            lastSample.value = sample
            lastSample.date = now
            if roll != upcoming { roll = upcoming }
        }
        .onDisappear {
            lastSample.value = nil
            roll = nil
        }
    }

    /// 재생 시각은 구절만 고른다. 늦게 도착한 구절도 화면에 나타나는 순간부터 한 번 굴린다.
    private func roll(for sample: LyricSample, lines: [LyricLine], at now: Date) -> LyricRoll? {
        guard !sample.reduced, !sample.scrubbing, let prior = lastSample.value,
              !prior.scrubbing, prior.seek == sample.seek else { return nil }
        let delta = sample.elapsed - prior.elapsed
        let wall = now.timeIntervalSince(lastSample.date)
        // 정수 초 단위 플레이어의 보정을 허용한다. 큰 탐색과 장시간 숨겨진 화면은 즉시 따라잡는다.
        guard delta >= -0.25, delta <= max(1.8, 2 * wall + 1) else { return nil }
        if sample.index == prior.index {
            guard sample.playing != prior.playing else { return roll }
            return roll?.withPlayback(sample.playing, at: now)
        }
        guard sample.playing, prior.playing, wall < 3, sample.index == prior.index + 1 else { return nil }
        let start = roll?.position(at: now) ?? Double(prior.index)
        let next = LyricDisplayTiming.nextStart(in: lines, after: sample.index)
        let normalDuration = 0.48
        let span = next.map { min(normalDuration, max(0.12, $0 - sample.elapsed)) } ?? normalDuration
        return LyricRoll(from: start, target: sample.index, duration: span, started: now)
    }

    /// 실제 가사가 있는 이웃만 넣는다. 간주에도 직전 가사와 이어 부를 가사를 보여준다.
    private func visibleRows(in lines: [LyricLine], around center: Int) -> [Int: Int] {
        let sung = lines.indices.contains(center) && !lines[center].text.isEmpty
        var rows = [sung ? center : -1: 0]
        if center > 0, let previous = (0..<center).last(where: { !lines[$0].text.isEmpty }) {
            rows[previous] = -1
        }
        let start = center + 1
        if start < lines.count, let next = (start..<lines.count).first(where: { !lines[$0].text.isEmpty }) {
            rows[next] = 1
        }
        return rows
    }

    private func lineStrip(in lines: [LyricLine], position: Double) -> some View {
        let lower = Int(floor(position))
        let upper = Int(ceil(position))
        let previous = visibleRows(in: lines, around: lower)
        let next = upper == lower ? previous : visibleRows(in: lines, around: upper)
        let fraction = position - Double(lower)
        let ids = Set(previous.keys).union(next.keys).sorted()
        let pitch = WidgetHeights.musicLyricsHeight / 3
        return ZStack(alignment: .leading) {
            ForEach(ids, id: \.self) { row in
                let before = previous[row]
                let after = next[row]
                let start = Double(before ?? (after! + 1))
                let end = Double(after ?? (before! - 1))
                let slot = start + (end - start) * fraction
                let visibility = before == nil ? fraction : (after == nil ? 1 - fraction : 1)
                let focus = max(0, 1 - abs(slot))
                caption(in: lines, id: row)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .opacity(visibility * (0.48 + 0.50 * focus))
                    .scaleEffect(0.93 + 0.07 * focus, anchor: .leading)
                    .offset(y: pitch * slot)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func caption(in lines: [LyricLine], id: Int) -> some View {
        if lines.indices.contains(id) {
            let line = lines[id]
            if reduceMotion {
                Text(verbatim: line.text).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let end = LyricDisplayTiming.nextStart(in: lines, after: id) ?? duration
                LyricCaption(text: line.text, age: elapsed - line.time, span: end.map { $0 - line.time }, rate: playing ? rate : 0)
            }
        } else {
            Text("연주 구간").frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func staticPreview(_ text: String) -> some View {
        let lines = text.split(whereSeparator: \.isNewline).prefix(2).map { LyricLine(time: 0, text: String($0)) }
        return lineStrip(in: lines, position: 0)
            .frame(height: WidgetHeights.musicLyricsHeight)
            .clipped()
    }

    private func notice(_ message: String, symbol: String) -> some View {
        Label(message, systemImage: symbol)
            .font(.system(size: 11))
            .foregroundStyle(.notchTertiary)
    }
}

private struct LyricSample: Equatable {
    let index: Int
    let elapsed: Double
    let playing: Bool
    let scrubbing: Bool
    let seek: UInt
    let reduced: Bool
}

// 자주 바뀌는 관측값은 다음 재생 샘플을 판정할 때만 필요하다.
private final class LyricPlaybackSample {
    var value: LyricSample?
    var date = Date.now
}

private struct LyricRoll: Equatable {
    let from: Double
    let target: Int
    let duration: TimeInterval
    var started: Date?
    var consumed: TimeInterval = 0

    private func age(at date: Date) -> TimeInterval {
        consumed + (started.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    func position(at date: Date) -> Double {
        let t = min(1, age(at: date) / duration)
        if t >= 1 { return Double(target) }
        return from + (Double(target) - from) * t * t * (3 - 2 * t)
    }

    func withPlayback(_ playing: Bool, at date: Date) -> Self {
        var copy = self
        copy.consumed = age(at: date)
        copy.started = playing ? date : nil
        return copy
    }
}

/// 재생 위치에 맞춰 가사를 깨우는 시간표. 구절이 바뀌는 순간과 1초마다만 깨운다.
struct LyricSchedule: TimelineSchedule {
    let lines: [LyricLine]
    let elapsed: Double
    let anchor: Date
    /// 0 이면 멈춘 곡이라 깨우지 않는다.
    let rate: Double

    func entries(from start: Date, mode _: Mode) -> UnfoldFirstSequence<Date> {
        // 재생 중 뒤늦게 펼쳐도 anchor 부터 과거 틱을 전부 훑지 않고 지금 시각부터 깬다.
        sequence(first: max(start, anchor)) { date in
            guard rate > 0 else { return nil }
            return date + LyricDisplayTiming.nextWake(in: lines, at: position(at: date), rate: rate)
        }
    }

    func position(at date: Date) -> Double { elapsed + max(0, date.timeIntervalSince(anchor)) * rate }
}

/// 가사 한 줄. 칸을 넘는 줄만, 부르는 동안에만 흘린다.
private struct LyricCaption: View {
    let text: String
    let age: Double
    let span: Double?
    /// 재생 속도. 멈춘 곡이면 0.
    let rate: Double

    @State private var textWidth: CGFloat = 0
    @State private var width: CGFloat = 0

    var body: some View {
        let flows = rate > 0 && width > 0 && textWidth > width + 0.5 && age > -1 && age < (span ?? .infinity)
        LyricViewport(age: age, span: span) {
            Text(verbatim: text).lineLimit(1).fixedSize()
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { textWidth = $0 }
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .blendMode(.destinationOut)
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .blendMode(.destinationOut)
        }
        .compositingGroup()
        .clipped()
        .opacity(flows ? 0 : 1)
        .overlay {
            if flows {
                LyricTrack(text: text, textWidth: textWidth, span: span, rate: rate, start: .now - age / rate)
                    .accessibilityHidden(true)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }
}

/// 부르는 동안의 긴 구절. 프레임마다 배치를 다시 하면 앱이 코어 하나의 4분의 1을 써서 Core Animation 에 맡긴다.
private struct LyricTrack: NSViewRepresentable {
    let text: String
    let textWidth: CGFloat
    let span: Double?
    let rate: Double
    /// 이 구절을 부르기 시작한 시각.
    let start: Date

    private struct Key: Hashable {
        let text: String
        let textWidth: CGFloat
        let span: Double?
        let rate: Double
        let start: Date
    }

    final class Coordinator {
        var text = ""
        var span: Double?
        var rate = 0.0
        var start = Date.distantPast
        var scheme: ColorScheme?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> SlidingTextView { SlidingTextView() }

    func updateNSView(_ view: SlidingTextView, context: Context) {
        let coordinator = context.coordinator
        // 글자나 밝기 모드가 바뀔 때만 다시 그린다(구절이 굴러 들어오는 동안 매 프레임 불린다).
        let scheme = context.environment.colorScheme
        if coordinator.text != text || coordinator.scheme != scheme {
            coordinator.scheme = scheme
            view.host.rootView = AnyView(Text(verbatim: text).lineLimit(1).fixedSize().environment(\.self, context.environment))
        }
        // 같은 줄·속도의 0.1초 이내 흔들림만 흡수하고, 줄·길이·속도 변경이나 탐색은 즉시 반영한다.
        let identityChanged = coordinator.text != text || coordinator.span != span || coordinator.rate != rate
        if identityChanged || abs(coordinator.start.timeIntervalSince(start)) > 0.1 {
            (coordinator.text, coordinator.span, coordinator.rate, coordinator.start) = (text, span, rate, start)
        }
        let start = coordinator.start, textWidth = textWidth, span = span, rate = rate
        view.run(Key(text: text, textWidth: textWidth, span: span, rate: rate, start: start)) { width in
            Self.motion(overflow: textWidth - width, width: width, span: span, rate: rate, start: start)
        }
    }

    /// `LyricViewport` 와 같은 자리를 지난다. 끝나면 마지막 자리에 멈춰 프레임을 더 쓰지 않는다.
    private static func motion(overflow: CGFloat, width: CGFloat, span: Double?, rate: Double, start: Date) -> SlidingTextView.Motion? {
        guard overflow > 0, width > 2 * LyricViewport.fadeWidth, rate > 0 else { return nil }
        let (hold, travel) = LyricViewport.timing(overflow: overflow, span: span)
        let total = hold + travel
        let slide = CAKeyframeAnimation()
        slide.values = [0, 0, -overflow]
        slide.keyTimes = [0, NSNumber(value: hold / total), 1]

        let fade = min(LyricViewport.fadeWidth, overflow), ramp = travel * fade / overflow
        func edges(_ left: CGFloat, _ right: CGFloat) -> [NSNumber] { [0, NSNumber(value: left / width), NSNumber(value: 1 - right / width), 1] }
        let soften = CAKeyframeAnimation()
        // 칸을 넘는 길이가 흐림 폭 이하이면 같은 시각이 겹치므로 정렬 뒤 중복 시각을 뺀다.
        var times = [0.0]
        for t in [hold, hold + ramp, hold + travel - ramp, total].sorted() where t > times[times.count - 1] + 1e-9 {
            times.append(t)
        }
        soften.values = times.map { t in
            let offset = overflow * min(1, max(0, (t - hold) / travel))
            return edges(min(LyricViewport.fadeWidth, offset), min(LyricViewport.fadeWidth, overflow - offset))
        }
        soften.keyTimes = times.map { NSNumber(value: $0 / total) }
        let duration = total / rate
        for animation in [slide, soften] {
            animation.duration = duration
            animation.fillMode = .both
        }
        // 이미 끝까지 흐른 구절은 끝 지점까지만 과거로 잡아 시작 시각이 0 이하로 내려가지 않게 한다.
        let beginOffset = max(-duration - 1, start.timeIntervalSinceNow)
        return .init(slide: slide, soften: soften, beginOffset: beginOffset)
    }
}

/// 한 구절이 칸을 넘을 때만 앞뒤를 잠시 멈추고 한 번 흘린다.
/// 멈춘 곡과 부르기 전·후의 자리를 잡는다. 부르는 동안에는 `LyricTrack` 이 같은 자리를 지난다.
private struct LyricViewport: Layout {
    let age: Double
    let span: Double?

    static let fadeWidth: CGFloat = 7

    /// 앞에서 멈춰 있는 시간과 흐르는 시간(초).
    static func timing(overflow: CGFloat, span: Double?) -> (hold: Double, travel: Double) {
        let natural = max(1, Double(overflow) / 34)
        let window = max(0.05, span ?? (natural + 1))
        let hold = min(0.5, window * 0.15)
        return (hold, min(natural, window - 2 * hold))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let size = text.sizeThatFits(.unspecified)
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard subviews.count == 3 else { return }
        let text = subviews[0]
        let size = text.sizeThatFits(.unspecified)
        let overflow = max(0, size.width - bounds.width)
        let (hold, travel) = Self.timing(overflow: overflow, span: span)
        let fraction = min(1, max(0, (age - hold) / travel))
        let offset = overflow * fraction
        text.place(at: CGPoint(x: bounds.minX - offset, y: bounds.midY),
                   anchor: .leading, proposal: ProposedViewSize(size))
        // 다음 글자가 칸 밖에 있는 쪽만 옅게 지운다. 첫 글자와 마지막 글자는 제 위치에서 선명하다.
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: min(Self.fadeWidth, offset), height: bounds.height))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: ProposedViewSize(width: min(Self.fadeWidth, overflow - offset), height: bounds.height))
    }
}

private struct PlainLyricsButton<Caption: View>: View {
    let text: String
    let estimatedVerse: String?
    let onReadingChanged: (Bool) -> Void
    @ViewBuilder let caption: () -> Caption
    @State private var reading = false

    var body: some View {
        Button { reading.toggle() } label: {
            HStack(spacing: 7) {
                caption()
                VStack(alignment: .trailing, spacing: 3) {
                    if estimatedVerse != nil { Text("예상").foregroundStyle(.secondary) }
                    HStack(spacing: 2) {
                        Text("전문")
                        Image(systemName: "chevron.forward").font(.system(size: 8, weight: .semibold))
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.notchSecondary)
                .fixedSize()
            }
            .frame(maxWidth: .infinity, minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(estimatedVerse == nil ? "가사 전문 보기" : "곡 길이로 예상한 가사 위치 · 전문 보기")
        .accessibilityLabel(estimatedVerse == nil ? "가사 전문 보기" : "예상 가사, 전문 보기")
        .accessibilityValue(Text(verbatim: estimatedVerse ?? ""))
        .popover(isPresented: $reading, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("가사").font(.headline)
                    Spacer()
                    Button { reading = false } label: {
                        Image(systemName: "xmark").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("가사 닫기")
                }
                let words = Text(verbatim: text)
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                ViewThatFits(in: .vertical) {
                    words
                    ScrollView { words }.scrollIndicators(.hidden)
                }
                .frame(maxHeight: 224, alignment: .top)
            }
            .padding(14)
            .frame(width: 300, alignment: .leading)
            .preferredColorScheme(.dark)
        }
        .onChange(of: reading) { _, open in onReadingChanged(open) }
        .onDisappear {
            if reading { reading = false; onReadingChanged(false) }
        }
    }
}
