import AchirdCore
import AppKit
import ApplicationServices
import SwiftUI

// Adapted from TheBoredTeam/boring.notch @b7611bb (GPL-3.0):
//   boringNotch/components/Notch/NotchHomeView.swift `MusicSliderView`·`CustomSlider` — 드래그하는 동안 굵어지는 막대,
//   드래그 중에는 보간을 멈추고 놓을 때 한 번만 seek, 0:00 / 3:35 시간 표기.
//   boringNotch/managers/MusicManager.swift `estimatedPlaybackPosition` — 받은 경과 + (지금 − 받은 시각), 0…길이로 자름.
//   boringNotch/components/Music/MusicVisualizer.swift `AudioSpectrum` — 막대 4개(폭 2, 간격 2, 높이 14),
//   0.3초마다 0.35…1.0 사이 무작위 높이로 움직이고 멈추면 0.35 로 돌아감. CALayer 대신 SwiftUI 로 다시 썼다.
//   boringNotch/components/Notch/NotchHomeView.swift `AlbumArtView` — 일시정지면 표지를 어둡게 하는 처리,
//   재생 중 아트 사본 글로우(×1.3/×1.4, 92° 회전, blur 40, 불투명도 0.5). `drawingGroup().compositingGroup()` 은 쓰지 않았다.
// 날개 배치(왼쪽 작은 앨범아트, 오른쪽 오디오 막대)는 lo-cafe/nootch-oc @526ee98
//   NotchNook/components/Notch/TopBar/liveActivities/activities/MediaPlayer/ (PolyForm Noncommercial 1.0.0) 의 구성을 참고했다(코드 복사 없음).

/// 음악 위젯이자 재생 중 `music` 라이브 액티비티, 곡이 바뀐 뒤 3초 `musicPeek`(곡 변경 띠) 제공자.
/// `MusicCoordinator` 는 접힌 동안에도 1초마다 Pear 를 읽으므로 날개 값도 최신이다.
@MainActor
final class MusicWidget: NotchWidget, ActivitySource {
    let id = WidgetID.music
    let preferredWidth: CGFloat = 444
    /// 곡 없음 · 곡 · 곡 + 진행 막대에 맞춘 높이(`WidgetHeights.music`).
    var preferredHeight: CGFloat {
        WidgetHeights.music(hasSong: coordinator.hasSong, hasDuration: coordinator.hasDuration,
                            showsLyrics: settings.settings.musicLyricsEnabled)
    }

    private let coordinator: MusicCoordinator
    private let settings: SettingsStore
    private let audioCenter: AudioCenter?
    private let card: MusicCardState
    private let hero: NotchHero
    private let lyricsClient: LyricsClient
    private var wasActive = false
    private var lastTrackChange: Date?

    init(coordinator: MusicCoordinator, settings: SettingsStore, audioCenter: AudioCenter? = nil,
         lyricsClient: LyricsClient = LyricsClient(),
         onReadingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.coordinator = coordinator
        self.settings = settings
        self.audioCenter = audioCenter
        self.lyricsClient = lyricsClient
        self.card = MusicCardState(onReadingChanged: onReadingChanged)
        self.hero = NotchHero(widget: .music, smallSize: MusicWingArt.size) { AnyView(MusicHeroArt(coordinator: coordinator, size: $0)) }
        // current 는 경과 때문에 매초 바뀐다. 재생 여부나 곡 변경 시각이 바뀔 때만 알려 날개가 매초 다시 만들어지지 않게 한다.
        observeContinuously({ [weak self] in
            _ = self?.isActive
            _ = self?.coordinator.trackChangedAt
        }, onChange: { [weak self] in
            guard let self, self.isActive != self.wasActive || self.coordinator.trackChangedAt != self.lastTrackChange
            else { return }
            self.wasActive = self.isActive
            self.lastTrackChange = self.coordinator.trackChangedAt
            NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil)
        })
    }

    private var isActive: Bool { coordinator.current?.isPlaying == true && !coordinator.isStalled }

    // MARK: NotchWidget

    var cardAction: NotchCardAction? {
        guard let song = coordinator.current else {
            // 앱이 여럿이면 카드의 아이콘에서 고른다.
            guard let only = MusicPlayers.installed.first, MusicPlayers.installed.count == 1 else { return nil }
            return NotchCardAction(title: String(localized: "\(only.name) 열기"), wholeCard: true) { NotchCardAction.openApp(only.id) }
        }
        return NotchCardAction(title: String(localized: "\(sourceName(song)) 열기")) { openPlayerApp(for: song) }
    }

    func makeExpandedView() -> AnyView {
        AnyView(MusicWidgetView(coordinator: coordinator, settings: settings, audioCenter: audioCenter, card: card, hero: hero, lyricsClient: lyricsClient))
    }
    func start() { card.isShown = true }
    func stop() {
        card.isShown = false
        card.setReading(false)
    }

    // MARK: ActivitySource

    /// 곡 변경 띠는 곡 변경마다 id 가 달라(시각) 노치가 펼쳐 있던 동안의 띠만 골라 버릴 수 있다(`PeekGate`). 만료는 노치가 다시 고른다.
    var activities: [LiveActivity] {
        var items = isActive ? [LiveActivity(kind: .music, id: "music")] : []
        if let at = coordinator.trackChangedAt {
            items.append(LiveActivity(kind: .musicPeek, id: "musicPeek-\(at.timeIntervalSinceReferenceDate)",
                                      expiresAt: at.addingTimeInterval(TrackPeek.duration)))
        }
        return items
    }

    func makeWingsView(for activity: LiveActivity) -> NotchWings {
        var wings = NotchWings(leading: MusicWingArt(coordinator: coordinator), trailing: MusicWingBars(coordinator: coordinator))
        wings.hero = hero
        if activity.kind == .musicPeek {
            wings.strip = { [coordinator] visible in AnyView(MusicPeekStrip(coordinator: coordinator, isVisible: visible)) }
        }
        return wings
    }
}

/// 펼친 카드가 보이는 중인지. 펼침 뷰는 접힌 동안에도 남아 있으므로(투명) 마키가 이 값으로만 돈다.
@MainActor @Observable
private final class MusicCardState {
    var isShown = false
    private var isReading = false
    private let onReadingChanged: (Bool) -> Void

    init(onReadingChanged: @escaping (Bool) -> Void) { self.onReadingChanged = onReadingChanged }

    func setReading(_ reading: Bool) {
        guard isReading != reading, !reading || isShown else { return }
        isReading = reading
        onReadingChanged(reading)
    }
}

// MARK: - 공용 조각

/// 이 Mac 에 있는 재생 앱. 음악 앱만, YouTube Music(Pear)이 먼저.
@MainActor
enum MusicPlayers {
    struct Player: Identifiable { let id: String, name: String }
    /// 앱을 새로 깔면 노치를 다시 펼칠 때 따라오게 잠깐만 기억한다.
    private static var memo: (at: Date, players: [Player])?

    static var installed: [Player] {
        if let memo, Date.now.timeIntervalSince(memo.at) < 10 { return memo.players }
        let all = [Player(id: PearClient.bundleID, name: "YouTube Music")] + MusicApps.known.filter(\.isMusic).map { Player(id: $0.id, name: $0.name) }
        let players = all.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
        memo = (.now, players)
        return players
    }

    private static var icons: [String: NSImage] = [:]

    static func icon(_ bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let hit = icons[bundleID] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = icon
        return icon
    }
}

/// 출처 이름: Pear 는 "YouTube Music", 시스템 출처는 앱 이름(번들 ID 별 캐시).
@MainActor
private enum SourceAppNameCache {
    private static var names: [String: String] = [:]

    static func name(for bundleID: String) -> String? {
        if let cached = names[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let resolved = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        names[bundleID] = resolved
        return resolved
    }
}

@MainActor
private func sourceName(_ song: NowPlaying) -> String {
    if song.source == .pear { return "YouTube Music" }
    if let id = song.appBundleID, let name = SourceAppNameCache.name(for: id) { return name }
    return String(localized: "재생 중")
}

@MainActor
private func openPlayerApp(for song: NowPlaying) {
    let own = song.source == .pear ? nil : song.appBundleID
    let installed = own.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } != nil
    NotchCardAction.openApp(installed ? own ?? PearClient.bundleID : PearClient.bundleID)
}

private func timeString(_ seconds: Double) -> String {
    let total = Int(max(0, seconds))
    let h = total / 3600, m = total / 60 % 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// 앨범아트 바이트 → 이미지와 평균색. O(1) 지문 키로 비교해 매 틱(0.5초)에서 대용량 바이트 전체 비교를 피한다.
/// 날개와 펼친 플레이어가 같은 이미지를 공유한다.
@MainActor
enum DecodedArtwork {
    private struct Fingerprint: Equatable {
        let count: Int
        let head: Data
        let mid: Data
        let tail: Data

        init(_ data: Data) {
            count = data.count
            let n = min(32, count)
            head = data.prefix(n)
            let midStart = max(0, count / 2 - n / 2)
            let midEnd = min(count, midStart + n)
            mid = data[data.index(data.startIndex, offsetBy: midStart)..<data.index(data.startIndex, offsetBy: midEnd)]
            tail = data.suffix(n)
        }
    }

    private static var memo: (key: Fingerprint, image: NSImage, tint: TintColor?)?

    static func image(for data: Data?) -> NSImage? { decode(data)?.image }

    /// 아트가 없거나 읽을 수 없으면 nil(부르는 쪽은 흰색 그대로).
    static func tint(for data: Data?, luminance: Double) -> Color? {
        guard let tint = decode(data)?.tint else { return nil }
        let c = ArtworkTint.ensuringLuminance(tint, atLeast: luminance)
        return Color(.sRGB, red: c.red, green: c.green, blue: c.blue)
    }

    private static func decode(_ data: Data?) -> (key: Fingerprint, image: NSImage, tint: TintColor?)? {
        guard let data, !data.isEmpty else { return nil }
        let key = Fingerprint(data)
        if let memo, memo.key == key { return memo }
        guard let image = NSImage(data: data) else { return nil }
        let average = image.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(ArtworkTint.average(of:))
        let entry = (key, image, average.map(ArtworkTint.accent))
        memo = entry
        return entry
    }
}

/// 앨범 표지. 정지해도 자리를 유지하고, 재생 중에는 설정에 따라 표지 색을 가장자리에 비춘다.
private struct ArtworkView: View {
    let data: Data?
    let size: CGFloat
    var isPlaying = true
    var glows = false
    /// 표지가 날개와 이곳 사이를 오가는 동안 제자리 표지는 숨긴다. 번진 빛은 남는다.
    var hidesCover = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(size * 0.18, 9), style: .continuous)
        let image = DecodedArtwork.image(for: data)
        ZStack {
            if glows, let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .scaleEffect(1.18)
                    .blur(radius: 20)
                    .opacity(isPlaying ? 0.34 : 0)
                    .allowsHitTesting(false)
            }
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color.white.opacity(0.10)
                        Image(systemName: "music.note").font(.system(size: size * 0.30, weight: .light)).foregroundStyle(.notchTertiary)
                    }
                }
            }
            .frame(width: size, height: size)
            .overlay(Color.black.opacity(isPlaying ? 0 : 0.12))
            .clipShape(shape)
            .opacity(hidesCover ? 0 : 1)
        }
        .frame(width: size, height: size)
        // 곡이 바뀌면 표지와 번진 빛이 새 표지로 서서히 넘어간다.
        .animation(reduceMotion ? NotchMotion.reducedFade : NotchMotion.crossfade, value: image.map(ObjectIdentifier.init))
        .animation(reduceMotion ? NotchMotion.reducedFade : .spring(response: 0.35, dampingFraction: 0.8), value: isPlaying)
        .accessibilityHidden(true)
    }
}

/// 오디오 막대 4개. 재생 중에만 움직이고, 동작 줄이기가 켜져 있으면 멈춘 높이로 둔다. 화면 서버가 돌려 앱은 깨어나지 않는다.
private struct AudioBars: View {
    let isPlaying: Bool
    var color: Color = .white
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BarLayers(animating: isPlaying && !reduceMotion, color: NSColor(color))
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }

    private struct BarLayers: NSViewRepresentable {
        let animating: Bool
        let color: NSColor

        func makeNSView(context: Context) -> BarsView { BarsView() }
        func updateNSView(_ view: BarsView, context: Context) { view.apply(animating: animating, color: color) }
    }

    private final class BarsView: NSView {
        private static let weights: [CGFloat] = [0.74, 1.0, 0.92, 0.78]
        private let bars = weights.map { _ in CALayer() }
        private var animating = false

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            for (i, bar) in bars.enumerated() {
                bar.frame = CGRect(x: CGFloat(i) * 4, y: 0, width: 2, height: 14)
                bar.cornerRadius = 1
                bar.transform = CATransform3DMakeScale(1, 0.35, 1)
                layer?.addSublayer(bar)
            }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError(String(localized: "init(coder:) 는 쓰지 않는다")) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply(animating: Bool, color: NSColor) {
            for bar in bars { bar.backgroundColor = color.cgColor }
            guard animating != self.animating else { return }
            self.animating = animating
            restart()
        }

        /// 창에서 빠지면 레이어 애니메이션이 사라지므로 다시 붙을 때 건다.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { restart() }
        }

        private func restart() {
            for (bar, weight) in zip(bars, Self.weights) {
                let shown = bar.presentation()?.value(forKeyPath: "transform.scale.y") as? CGFloat
                bar.removeAnimation(forKey: "bounce")
                guard animating else {
                    // 멈추면 보이던 높이에서 내려앉는다.
                    guard window != nil, let shown else { continue }
                    let settle = CABasicAnimation(keyPath: "transform.scale.y")
                    settle.fromValue = shown
                    settle.duration = 0.2
                    settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    bar.add(settle, forKey: "settle")
                    continue
                }
                var heights = (0 ..< 12).map { _ in max(0.32, CGFloat.random(in: 0.42 ... 1) * weight) }
                heights.append(heights[0])
                let bounce = CAKeyframeAnimation(keyPath: "transform.scale.y")
                bounce.values = heights
                bounce.timingFunctions = heights.dropLast().map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
                bounce.duration = 0.3 * Double(heights.count - 1)
                bounce.repeatCount = .infinity
                bounce.isRemovedOnCompletion = false
                bounce.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                bar.add(bounce, forKey: "bounce")
            }
        }
    }
}

// MARK: - 날개

/// 왼쪽 날개: 앨범아트 20 pt.
private struct MusicWingArt: View {
    static let size: CGFloat = 20
    let coordinator: MusicCoordinator
    @Environment(\.artFlight) private var flight

    var body: some View {
        let song = coordinator.current
        ArtworkView(data: song?.artworkData, size: Self.size)
            .opacity(flight == .small || flight == nil ? 1 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(song.map { "재생 중: \($0.title), \($0.artist)" } ?? "")
    }
}

/// 날개와 카드 사이를 오가는 표지(`ArtFlight`).
private struct MusicHeroArt: View {
    let coordinator: MusicCoordinator
    let size: CGFloat

    var body: some View {
        ArtworkView(data: coordinator.current?.artworkData, size: size)
    }
}

/// 오른쪽 날개: 오디오 막대.
private struct MusicWingBars: View {
    let coordinator: MusicCoordinator

    var body: some View {
        AudioBars(isPlaying: coordinator.current?.isPlaying == true && !coordinator.isStalled,
                  color: DecodedArtwork.tint(for: coordinator.current?.artworkData, luminance: ArtworkTint.barLuminance) ?? .white)
    }
}

/// 곡 변경 띠: "제목 - 아티스트" 한 줄. 넘치면 1초 뒤 흐른다(보이는 동안만).
private struct MusicPeekStrip: View {
    let coordinator: MusicCoordinator
    let isVisible: Bool

    var body: some View {
        let text = coordinator.current.map { $0.artist.isEmpty ? $0.title : "\($0.title) - \($0.artist)" } ?? ""
        MarqueeText(text: text, isActive: isVisible, delay: 1, alignment: .center)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
    }
}

// MARK: - 펼친 위젯

private struct MusicWidgetView: View {
    let coordinator: MusicCoordinator
    let settings: SettingsStore
    let audioCenter: AudioCenter?
    let card: MusicCardState
    let hero: NotchHero
    let lyricsClient: LyricsClient
    @Environment(\.artFlight) private var flight
    @State private var scrubPosition: Double?
    @State private var showingOutputPicker = false

    var body: some View {
        Group {
            if let song = coordinator.current {
                GeometryReader { geometry in
                    let side = max(0, min(geometry.size.height, geometry.size.width * 0.435))
                    let gap: CGFloat = geometry.size.width >= 380 ? 18 : 12
                    HStack(spacing: gap) {
                        Button { openPlayerApp(for: song) } label: {
                            ArtworkView(data: song.artworkData, size: side,
                                        isPlaying: song.isPlaying && !coordinator.isStalled, glows: settings.settings.musicArtworkGlow, hidesCover: flight == .small || flight == .flying)
                                .tilts(true, cornerRadius: min(side * 0.18, 9))
                                .contentShape(RoundedRectangle(cornerRadius: min(side * 0.18, 9), style: .continuous))
                        }
                        .buttonStyle(PressStyle(scale: 0.96))
                        .onGeometryChange(for: CGRect.self) { proxy in
                            let page = proxy.bounds(of: .named(ArtFlight.page)) ?? .zero
                            return CGRect(x: -page.midX, y: -page.minY, width: proxy.size.width, height: proxy.size.height)
                        } action: { hero.expandedRect = $0 }
                        .help("\(sourceName(song)) 열기")
                        .accessibilityLabel("\(sourceName(song)) 열기")
                        VStack(alignment: .leading, spacing: 0) {
                            header(song)
                            Spacer(minLength: 3)
                            if settings.settings.musicLyricsEnabled && coordinator.hasPlaybackPosition {
                                lyrics(for: song)
                                Spacer(minLength: 3)
                            }
                            VStack(spacing: 4) {
                                if let duration = song.duration, coordinator.hasPlaybackPosition {
                                    MusicProgress(coordinator: coordinator, duration: duration, isShown: card.isShown,
                                                  dragValue: $scrubPosition)
                                }
                                controls(song)
                            }
                            // 단추 사이를 잘못 눌러도 앱이 열리지 않게 이 칸의 클릭은 여기서 끝낸다.
                            .contentShape(Rectangle())
                            .onTapGesture {}
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: .infinity)
                }
                .padding(NotchLayout.cardPadding)
            } else {
                emptyState
                    .padding(.horizontal, NotchLayout.cardPadding)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: coordinator.current.flatMap { LyricsTrack(song: $0) }) { scrubPosition = nil }
        .onChange(of: card.isShown) {
            if !card.isShown {
                scrubPosition = nil
                showingOutputPicker = false
            }
        }
        .onChange(of: showingOutputPicker) { _, open in card.setReading(open) }
    }

    private func lyrics(for song: NowPlaying) -> some View {
        Group {
            // 닫히는 동안(표지가 날아가는 중)에는 남겨 다른 글자와 함께 옅어지게 한다.
            if card.isShown || flight == .large || flight == .flying, let track = LyricsTrack(song: song) {
                SongLyricsRow(track: track, automatic: song.looksUpLyricsAutomatically, client: lyricsClient,
                              coordinator: coordinator, scrubPosition: scrubPosition, onReadingChanged: card.setReading)
                    .id(track)
                    .transition(.identity)
            } else if card.isShown {
                Text("가사를 찾지 못했습니다")
                    .font(.caption).foregroundStyle(.notchTertiary)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: WidgetHeights.musicLyricsHeight)
    }

    private func header(_ song: NowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            // 곡이 바뀌면 새 제목과 아티스트가 차례로 올라온다. 나가는 글자와 겹치게 한 줄씩 ZStack 에 둔다.
            ZStack(alignment: .leading) {
                MarqueeText(text: song.title, isActive: card.isShown).font(.system(size: 17, weight: .semibold))
                    .id(song.title).appears(.textReveal())
            }
            ZStack(alignment: .leading) {
                MarqueeText(text: song.artist, isActive: card.isShown).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.notchSecondary)
                    .id("\(song.title)\n\(song.artist)").appears(.textReveal(delay: 0.04))
            }
            HStack(spacing: 4) {
                HStack(spacing: 4) {
                    if let icon = MusicPlayers.icon(song.source == .pear ? PearClient.bundleID : song.appBundleID) {
                        Image(nsImage: icon).resizable().frame(width: 14, height: 14).padding(.leading, -1).accessibilityHidden(true)
                    } else {
                        Image(systemName: "music.note").accessibilityHidden(true)
                    }
                    Text(sourceName(song))
                    if coordinator.isStalled {
                        Text("멈춤")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.leading, 3)
                            .foregroundStyle(.yellow)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 4)
                if let audioCenter, !audioCenter.devices.isEmpty {
                    outputDeviceButton(audioCenter)
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.notchTertiary)
            .lineLimit(1)
            .padding(.top, 2)
        }
    }

    private func outputDeviceButton(_ center: AudioCenter) -> some View {
        let current = OutputDevices.defaultDevice(in: center.devices)
        return Button { showingOutputPicker.toggle() } label: {
            Image(systemName: current?.transport.symbol ?? "speaker.wave.2")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(showingOutputPicker ? 0.95 : 0.6))
                .frame(width: 20, height: 18)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(showingOutputPicker ? 0.14 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(current.map { "출력 장치: \($0.name)" } ?? "소리 출력 장치 전환")
        .accessibilityLabel("소리 출력 장치 전환")
        .accessibilityValue(current?.name ?? String(localized: "없음"))
        // 곡이 사라져 단추가 없어지면 팝오버 상태가 참으로 남아 노치가 안 접힌다.
        .onDisappear { showingOutputPicker = false }
        .popover(isPresented: $showingOutputPicker, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text("소리 출력")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                ForEach(center.devices) { device in
                    Button {
                        showingOutputPicker = false
                        Task { await center.selectOutput(device) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: device.transport.symbol)
                                .frame(width: 16)
                                .foregroundStyle(.white.opacity(0.75))
                                .accessibilityHidden(true)
                            Text(device.name).lineLimit(1)
                            Spacer(minLength: 8)
                            if device.isDefault {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .font(.system(size: 12))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(device.isDefault ? 0.1 : 0)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(device.isDefault ? .isSelected : [])
                }
            }
            .padding(8)
            .frame(minWidth: 210)
            .preferredColorScheme(.dark)
        }
    }

    private func controls(_ song: NowPlaying) -> some View {
        HStack(spacing: 12) {
            MusicControlButton(symbol: "backward.fill", label: String(localized: "이전 곡"), size: 14) { coordinator.send(.previous) }
            MusicControlButton(symbol: song.isPlaying ? "pause.fill" : "play.fill",
                               label: song.isPlaying ? String(localized: "일시정지") : String(localized: "재생"), size: 19) { coordinator.send(.togglePlay) }
            MusicControlButton(symbol: "forward.fill", label: String(localized: "다음 곡"), size: 14) { coordinator.send(.next) }
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            let players = MusicPlayers.installed
            if players.count > 1 {
                HStack(spacing: 6) { ForEach(players.prefix(8)) { PlayerButton(player: $0) } }
            } else {
                Image(systemName: "music.note").font(.system(size: 20)).foregroundStyle(.notchSecondary).accessibilityHidden(true)
            }
            Text("재생 중인 음악 없음").font(.system(size: 12, weight: .medium))
            if coordinator.pearNeedsReapproval {
                HStack(spacing: 8) {
                    Text("YouTube Music 승인 필요").font(.system(size: 10)).foregroundStyle(.notchTertiary)
                    Button("다시 승인") { coordinator.reauthorize() }
                        .buttonStyle(.notchChip)
                        .help("Pear 앱에 승인 창이 다시 뜹니다")
                }
                .padding(.top, 2)
            } else if players.first?.id == PearClient.bundleID {
                Text("YouTube Music: \(coordinator.pearState)").font(.system(size: 10)).foregroundStyle(.notchTertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 재생 중인 곡이 없을 때 누르면 그 음악 앱을 연다.
private struct PlayerButton: View {
    let player: MusicPlayers.Player
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { NotchCardAction.openApp(player.id) } label: {
            Image(nsImage: MusicPlayers.icon(player.id) ?? NSImage()).resizable().frame(width: 26, height: 26)
                .offset(y: hovering && !reduceMotion ? -2 : 0)
                .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0), value: hovering)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .onHover { hovering = $0 }
        .help("\(player.name) 열기")
        .accessibilityLabel("\(player.name) 열기")
    }
}

private struct MusicControlButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            SwapIcon(symbol: symbol)
                .font(.system(size: size))
                .frame(width: 30, height: 26)
                .background(Circle().fill(NotchTheme.hoverFill.opacity(hovering ? 1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle(scale: 0.88))
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
    }
}

/// 이 뷰는 펼친 음악 페이지의 현재 곡에만 존재한다. 페이지를 떠나거나 곡이 바뀌면 조회도 취소된다.
private struct SongLyricsRow: View {
    let track: LyricsTrack
    let automatic: Bool
    let client: LyricsClient
    let coordinator: MusicCoordinator
    let scrubPosition: Double?
    let onReadingChanged: (Bool) -> Void

    @State private var requested = false
    @State private var attempt = 0
    @State private var result: TrackLyrics?
    @State private var failed = false

    private var needsVisibleLyrics: Bool {
        track.youtubeVideoID != nil && (failed || result == .unavailable || result == .koreanOriginalUnavailable)
    }

    var body: some View {
        let fetch = automatic || requested
        Group {
            if !fetch {
                Button("이 곡 가사 찾기", systemImage: "text.quote") { requested = true }
                    .help("현재 곡의 제목과 아티스트로 가사 찾기")
            } else if let result {
                Group {
                    let duration = coordinator.current?.duration
                    if let lines = result.playbackLines(duration: duration) {
                        let playing = coordinator.current?.isPlaying == true && !coordinator.isStalled && scrubPosition == nil
                        let rate = playing ? coordinator.current?.playbackRate ?? 1 : 0
                        let schedule = LyricSchedule(lines: lines, elapsed: coordinator.playbackPosition, anchor: .now, rate: rate)
                        TimelineView(schedule) { tick in
                            // 화면이 한 프레임 일찍 그려도 깨우기로 한 시각의 구절을 고른다.
                            let position = max(coordinator.playbackPosition, schedule.position(at: tick.date))
                            MusicLyricsView(lyrics: result, elapsed: scrubPosition ?? position,
                                            duration: duration, playing: playing, rate: rate, playbackLines: lines, scrubbing: scrubPosition != nil,
                                            seekGeneration: coordinator.seekGeneration, onReadingChanged: onReadingChanged)
                        }
                    } else {
                        MusicLyricsView(lyrics: result, elapsed: 0, duration: nil, playing: false, onReadingChanged: onReadingChanged)
                    }
                }
                // 뼈대가 옅어지는 동안 겹쳐 나타난다. 흐르는 가사 층에 흐림을 걸지 않으려고 투명도만 바꾼다.
                .appears(.opacity.animation(.easeInOut(duration: 0.4)))
            } else if failed {
                Button("가사 다시 불러오기", systemImage: "arrow.clockwise") { attempt += 1 }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    SkeletonBar(width: 150)
                    SkeletonBar(width: 96)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("가사 불러오는 중")
                .appears(.skeletonReveal)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.notchSecondary)
        .buttonStyle(.plain)
        .task(id: fetch ? attempt : nil) {
            guard fetch else { return }
            failed = false
            do {
                let lyrics = try await client.lyrics(for: track)
                guard !Task.isCancelled else { return }
                result = lyrics
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .task(id: needsVisibleLyrics) {
            guard needsVisibleLyrics, AXIsProcessTrusted() else { return }
            var firstRead = true
            while !Task.isCancelled {
                // 처음 한 번 확인하고, 사용자가 Pear에서 뒤늦게 가사 탭을 열어도 원문을 가져온다.
                if firstRead || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == PearClient.bundleID {
                    if let text = await VisiblePearLyrics.read(for: track), !Task.isCancelled,
                       let original = TrackLyrics.visibleOriginal(text, needsHangul: result == .koreanOriginalUnavailable) {
                        result = original
                        failed = false
                        return
                    }
                }
                firstRead = false
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
}

/// 진행 막대와 시간. 드래그하는 동안은 손가락 위치를 보이고, 놓을 때 한 번만 탐색 명령을 보낸다.
private struct MusicProgress: View {
    let coordinator: MusicCoordinator
    let duration: Double
    /// 접혀 있는 동안에도 뷰는 남으므로 타이머를 따로 세운다.
    let isShown: Bool

    @Binding var dragValue: Double?
    /// 끝을 지나 당긴 만큼 막대가 고무줄처럼 늘어난 길이. 부호가 당긴 쪽이다.
    @State private var stretch: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let playing = coordinator.current?.isPlaying == true && !coordinator.isStalled
        // 0.25초 이하로 줄이면 SwiftUI 가 쉬지 않고 화면 주사율마다 뷰를 깨운다(실측 CPU 13% → 0.7%).
        TimelineView(.animation(minimumInterval: 0.5, paused: !isShown || !playing || dragValue != nil)) { _ in
            let value = dragValue ?? coordinator.playbackPosition
            VStack(spacing: 3) {
                track(value)
                HStack {
                    Text(timeString(value))
                    Spacer()
                    Text(timeString(duration))
                }
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.notchTertiary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("재생 위치")
            .accessibilityValue("\(timeString(value)) / \(timeString(duration))")
            .accessibilityAdjustableAction { direction in
                let step: Double = direction == .increment ? 10 : -10
                coordinator.send(.seek(seconds: min(max(0, value + step), duration)))
            }
        }
    }

    private static let maxStretch: CGFloat = 10 // 카드 여백 안에서만 늘어난다.

    // 늘어나는 막대는 uiarc 의 elastic-slider 에서 옮겼다(MIT, Elia Kuratli, github.com/kuratlielia/uiarc): 당길수록 덜 따라오고 가늘어진다.
    private func track(_ value: Double) -> some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let height: CGFloat = (dragValue == nil ? 5 : 8) * (1 - abs(stretch) / Self.maxStretch * 0.32)
            let progress = duration > 0 ? min(max(value / duration, 0), 1) : 0
            let tint = DecodedArtwork.tint(for: coordinator.current?.artworkData, luminance: ArtworkTint.barLuminance) ?? .white
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule()
                    .fill(tint)
                    .animation(reduceMotion ? NotchMotion.reducedFade : NotchMotion.crossfade, value: tint)
                    .frame(width: progress * width)
            }
            // 두께만 튕긴다. 폭까지 타면 먼 곳을 눌렀을 때 채움이 지나쳤다 돌아온다.
            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.7)) { $0.frame(height: height) }
            .scaleEffect(x: 1 + abs(stretch) / width, anchor: stretch < 0 ? .trailing : .leading)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        dragValue = min(max(Double(g.location.x / width) * duration, 0), duration)
                        let over = g.location.x - min(max(g.location.x, 0), width)
                        stretch = reduceMotion ? 0 : (over < 0 ? -1 : 1) * PageStrip.rubberBand(abs(over), dimension: Self.maxStretch)
                    }
                    .onEnded { gesture in
                        withAnimation(.spring(duration: 0.3, bounce: 0)) { stretch = 0 }
                        let seconds = min(max(Double(gesture.location.x / width) * duration, 0), duration)
                        coordinator.send(.seek(seconds: seconds))
                        dragValue = nil
                    }
            )
        }
        .frame(height: 10)
    }
}
