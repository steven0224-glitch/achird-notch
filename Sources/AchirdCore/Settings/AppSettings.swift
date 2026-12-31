import Foundation

/// 새 위젯은 `defaultPages`의 알맞은 페이지에 넣는다. 직접 정한 순서에서는 누락된 위젯을 끝에 붙인다.
public enum WidgetID: String, Codable, CaseIterable, Sendable {
    case music, battery, shelf, clipboard, weather, system, storage, claude, gemini, gpt

    static let defaultPages: [[WidgetID]] = [
        [.claude], [.gemini], [.gpt], [.shelf, .clipboard], [.music], [.system, .storage], [.battery], [.weather]
    ]
    public static let defaultOrder = defaultPages.flatMap { $0 }
    /// 한 페이지씩 차지하는 AI. 이들끼리 순서를 바꿔도 나머지 페이지는 기본 묶음을 지킨다(`AppSettings.keepsTaskPages`).
    public static let agents: Set<WidgetID> = [.claude, .gemini, .gpt]

    /// `knownWidgets` 키가 없는 설정 파일이 알던 위젯 중 현재도 표시하는 것.
    public static let beforeKnownWidgets: Set<WidgetID> = Set(WidgetID.allCases).subtracting([.claude, .gemini, .gpt])
}

/// 접힌 노치 날개에 띄우는 상황. 종류를 더하는 규칙: 기본 켬·순위는 `AppSettings` 기본값에 넣으면 예전 설정 파일에도
/// 병합된다(`knownActivities`). `initialPage`(Paging.swift)와 설정 화면 `title`·`detail`(SettingsComponents.swift)은
/// switch 라 컴파일러가 빠진 곳을 알려 준다. PagingTests 의 페이지 기댓값에도 더한다.
/// (종류 전체를 적어 둔 SettingsOrderingTests·LiveActivityTests·AppSettingsTests 병합 기댓값도.)
public enum ActivityKind: String, Codable, CaseIterable, Sendable {
    /// `musicPeek` = 곡이 바뀐 뒤 잠깐 접힌 노치 아래로 내려오는 곡명 띠(만료 있음).
    /// `camera`·`microphone` = 어느 앱이든 장치를 쓰는 동안, `caffeine` = 잠자기 방지를 켠 동안(몇 시간씩 이어진다), `timer` = 노치 타이머가 도는 동안.
    /// `earphone` = 블루투스 이어폰·스피커가 연결된 뒤 잠깐(만료 있음).
    /// `claude` = Claude Code 세션, `gemini` = Antigravity(Gemini) 세션, `gpt` = Codex(GPT) 세션(위성 거품).
    case fileDrag, taskProgress, batteryLow, tempAlert, power, musicPeek, music, camera, microphone, caffeine, claude, gemini, gpt, timer, earphone

    /// `knownActivities` 키가 생기기 전(Task 27 이전) 설정 파일이 알던 종류. 바꾸지 않는다.
    public static let beforeKnownActivities: Set<ActivityKind> = [.fileDrag, .taskProgress, .batteryLow, .tempAlert,
                                                                 .power, .music]
}

/// 시스템 상태 위젯의 줄. 설정에서 개별로 숨길 수 있다.
public enum SystemItem: String, Codable, CaseIterable, Sendable {
    case cpu, temperature, gpu, memory, network, disk
}

public enum ExpandTrigger: String, Codable, Sendable { case hover, click }
public enum MusicSourceKind: String, Codable, CaseIterable, Sendable { case pear, nowPlaying }
public enum LocationMode: String, Codable, Sendable { case current, city, currentThenCity }
public enum TemperatureUnit: String, Codable, Sendable { case celsius, fahrenheit }
/// 펼친 노치 바탕. 유리는 macOS 26 이상에서만 그려지고, 접힌 노치는 어느 쪽이든 검정이다.
public enum NotchMaterial: String, Codable, Sendable { case glass, black }
public enum DisplayPreference: String, Codable, Sendable { case builtIn, main }

public struct City: Codable, Equatable, Sendable {
    public var name: String
    public var latitude: Double
    public var longitude: Double

    public init(name: String, latitude: Double, longitude: Double) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct Snippet: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var trigger: String
    public var text: String

    public init(id: UUID = UUID(), trigger: String, text: String) {
        self.id = id
        self.trigger = trigger
        self.text = text
    }
}

public struct Hotkey: Codable, Hashable, Sendable {
    public var keyCode: UInt32
    /// Carbon modifier mask (controlKey 0x1000, optionKey 0x0800, ...).
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// 단축키 기록을 취소하는 Esc. `modifiers` 에는 ⌘⇧⌥⌃ 만 담기므로 Caps Lock·fn 은 영향이 없다.
    public var cancelsRecording: Bool { keyCode == 53 && modifiers == 0 }

    /// ⌃⌥V
    public static let pickerDefault = Hotkey(keyCode: 9, modifiers: 0x1800)
    /// ⌃⌥N
    public static let notchDefault = Hotkey(keyCode: 45, modifiers: 0x1800)
    /// ⌃⌥O
    public static let ocrDefault = Hotkey(keyCode: 31, modifiers: 0x1800)
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var widgetOrder: [WidgetID] = WidgetID.defaultOrder
    // 같은 순서를 나중에 직접 지정한 경우에도 재시작 때 다시 옮기지 않는다.
    private var widgetOrderVersion = 1
    private static let previousWidgetOrder = ["music", "battery", "shelf", "clipboard", "weather", "system", "storage", "audio", "claude"]
    public var enabledWidgets: Set<WidgetID> = Set(WidgetID.allCases)
    /// 이 설정을 쓸 때 앱이 알던 위젯. 읽을 때 여기 없는 위젯은 켜서 병합하고, 병합한 뒤에는 늘 모든 위젯이다(`knownActivities` 와 같은 방식).
    public var knownWidgets: Set<WidgetID> = Set(WidgetID.allCases)
    public var expandTrigger: ExpandTrigger = .hover
    /// 다시 펼치면 마지막으로 보던 탭으로 연다. 끄면 재생 중인 음악처럼 지금 하는 일에 맞는 탭으로 연다.
    public var reopensLastPage = true
    public var notchHotkey: Hotkey = .notchDefault
    public var hoverDelay: Double = 0.15
    public var collapseDelay: Double = 0.3
    public var launchAtLogin = false
    /// 카메라·마이크·잠자기 방지·Claude·Gemini·GPT 는 날개 대신 노치 왼쪽 위성 거품이라(`selectDisplay`) 여기 자리는 거품끼리의 순서다(앞이 노치에 가깝다).
    public var activityPriority: [ActivityKind] = [.fileDrag, .taskProgress, .batteryLow, .tempAlert, .power, .earphone,
                                                .musicPeek, .music, .claude, .gemini, .gpt, .camera, .microphone, .caffeine, .timer]
    public var enabledActivities: Set<ActivityKind> = Set(ActivityKind.allCases).subtracting([.tempAlert])
    /// 사용자가 위성에서 숨긴 종류와 다시 보일 시각(`BubbleHide`). 답을 기다리는 동안에도 숨는다.
    public var hiddenBubbles: [ActivityKind: Date] = [:]
    /// 이 설정을 쓸 때 앱이 알던 활동 종류. 읽을 때 여기 없는 종류는 그 뒤에 생긴 것이라 기본값(켬 여부·순위 자리)으로 병합하고,
    /// 병합한 뒤에는 늘 모든 종류다. 사용자가 끈 종류는 여기 있으므로 다시 켜지지 않는다.
    public var knownActivities: Set<ActivityKind> = Set(ActivityKind.allCases)
    public var musicSourceOrder: [MusicSourceKind] = [.pear, .nowPlaying]
    /// 펼친 음악 카드에서 재생 중 앨범아트 뒤 번진 빛.
    public var musicArtworkGlow = true
    public var musicLyricsEnabled = true
    public var clipboardMaxItems = 200
    public var clipboardIgnoreConcealed = true
    public var clipboardIgnoredBundleIDs: [String] = [
        "com.1password.1password", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
        "com.dashlane.dashlanephonefinal", "in.sinew.Enpass-Desktop", "com.lastpass.LastPass",
        "me.proton.pass.electron", "com.markmcguill.strongbox.mac", "com.apple.keychainaccess",
        "com.apple.Passwords",
    ]
    public var clipboardAutoClearMinutes: Int? = nil
    public var clipboardClearOnLockOrSleep = false
    public var cleanURLEnabled = true
    public var pickerHotkey: Hotkey = .pickerDefault
    public var pickerAutoPaste = false
    public var snippetsEnabled = false
    public var snippets: [Snippet] = []
    /// 키 입력을 볼 까닭이 있는가: 켜져 있어도 등록한 스니펫이 없으면 이벤트 탭도 권한도 필요 없다.
    public var snippetsActive: Bool { snippetsEnabled && !snippets.isEmpty }
    public var weatherLocationMode: LocationMode = .currentThenCity
    public var weatherCity: City? = nil
    public var temperatureUnit: TemperatureUnit = .celsius
    public var weatherRefreshMinutes = 30
    public var weatherWetNotice = true
    public var systemRefreshSeconds = 2.0
    /// 시스템 상태 위젯에서 숨길 줄. 비어 있으면(기본) 전부 보인다 — 앱이 줄을 더해도 기존 설정에서 보이게 하려고 "숨김" 쪽을 저장한다.
    public var hiddenSystemItems: Set<SystemItem> = []
    public var tempAlertCelsius = 90.0
    public var storageScanFolders: [String] = ["~/Downloads", "~/Library/Caches", "~/Desktop"]
    public var shelfKeepCopies = false
    /// 선반 복사본을 넣은 지 이 시간(시간 단위)이 지나면 휴지통으로 옮긴다. nil(기본)·0 이하는 끔(영구 보관).
    public var shelfRetentionHours: Int? = nil
    /// 캡처를 찍으면 선반에 담는다 · 다운로드가 끝나면 알린다. 폴더 접근 권한을 물으므로 사용자가 켠다.
    public var shelfAddsCaptures = false
    public var shelfWatchesDownloads = false
    public var ocrLanguages: [String] = ["ko-KR", "en-US"]
    public var ocrHotkey: Hotkey = .ocrDefault
    public var mediaJPEGQuality = 0.7
    public var mediaMaxPixel = 2560
    public var showWindowOutline = false
    public var warnOtherNotchApps = true
    public var displayPreference: DisplayPreference = .builtIn
    /// 펼친 노치 바탕(유리·검정).
    public var notchMaterial: NotchMaterial = .glass
    /// 펼침·페이지 넘김·드롭 때 트랙패드 햅틱.
    public var hapticsEnabled = true
    /// 노치 패널과 클립보드 선택 창을 화면 공유·녹화에서 뺀다(`sharingType = .none`).
    public var hideFromCapture = false
    /// 메뉴바 아이콘. 꺼도 노치를 오른쪽 클릭하면 같은 메뉴가 나온다.
    public var menuBarIconVisible = true
    /// 노치 패널을 화면에서 숨긴다. 메뉴·설정에서 끄거나 앱을 다시 열 때까지 유지한다.
    public var presentationMode = false
    /// Claude Code 연동(훅 서버·거품·페이지). 끄면 서버를 닫는다.
    public var claudeEnabled = true
    /// 승인·질문 카드가 오면 노치를 스스로 펼친다.
    public var claudeAutoExpand = true
    /// 세션이 끝나면 접힌 노치 아래에 잠깐 끝남 띠.
    public var claudeDoneNotice = true
    /// 5시간·주간 한도가 90% 를 넘으면 접힌 노치에 한 번 알린다.
    public var claudeLimitNotice = true

    /// Antigravity(Gemini) 연동(DB 감시·훅·거품·페이지).
    public var geminiEnabled = true
    /// PreToolUse 승인 요청이 오면 노치를 스스로 펼친다.
    public var geminiAutoExpand = true
    /// 세션 턴이 끝나면 접힌 노치에 끝남 알림.
    public var geminiDoneNotice = true
    /// Gemini 5시간·주간 한도가 90% 를 넘으면 접힌 노치에 한 번 알린다.
    public var geminiLimitNotice = true
    /// 노치에서 승인 카드를 띄울 Antigravity 도구 목록. 기본은 터미널 실행(`run_command`)만.
    public var geminiApprovalTools: Set<String> = ["run_command"]

    /// 페이지를 열면 코딩 작업 대신 그 회사의 채팅 웹 화면이 나오는 AI.
    public var chatAgents: Set<WidgetID> = []
    /// 페이지를 열면 코딩 작업 대신 앱에서 나눈 채팅 목록이 나오는 AI(ChatGPT·Gemini).
    public var threadAgents: Set<WidgetID> = []
    /// 노치에 띄우지 않을 음악 앱(`MusicApps` 의 번들 ID 또는 `MusicApps.other`).
    public var mutedMusicApps: Set<String> = []

    /// Codex(GPT) 연동(세션 기록 감시·훅·거품·페이지)과 자동 펼침·끝남·한도 알림.
    public var gptEnabled = true
    public var gptAutoExpand = true
    public var gptDoneNotice = true
    public var gptLimitNotice = true

    // Stage 3 — audio
    public var audioEnabled = false
    public var appVolumes: [String: Double] = [:]        // 주인 번들 ID → 0...2.0, 1.0 이면 저장하지 않음
    public var mutedApps: Set<String> = []
    public var eqByDevice: [String: DeviceEQ] = [:]      // 출력 장치 UID → 켜짐·프리셋·게인 31개
    public var spatialMode: SpatialMode = .off
    public var eightD = EightDSettings()
    public var surround = SurroundSettings()

    /// 순서가 기본에서 AI 자리만 달라졌고, 함께 쓰는 위젯 사이에 AI 를 끼워 넣지도 않았다.
    public var keepsTaskPages: Bool {
        widgetOrder.filter { !WidgetID.agents.contains($0) } == WidgetID.defaultOrder.filter { !WidgetID.agents.contains($0) }
            && WidgetID.defaultPages.allSatisfy { group in
                widgetOrder.firstIndex(of: group[0]).map { widgetOrder[$0...].prefix(group.count).elementsEqual(group) } ?? true
            }
    }

    /// AI 페이지 순서. 바꾸면 지금 AI 들이 있는 자리에 새 순서로 다시 넣는다.
    public var agentOrder: [WidgetID] {
        get { widgetOrder.filter(WidgetID.agents.contains) }
        set {
            var next = newValue.makeIterator()
            guard Set(newValue) == WidgetID.agents, newValue.count == WidgetID.agents.count else { return }
            widgetOrder = widgetOrder.map { WidgetID.agents.contains($0) ? next.next() ?? $0 : $0 }
        }
    }

    public func appVolume(_ owner: String) -> Double { appVolumes[owner] ?? 1 }

    public mutating func setAppVolume(_ v: Double, for owner: String) {
        let snapped = AudioVolume.snapped(v)
        appVolumes[owner] = snapped == 1 ? nil : snapped
    }

    public func eq(forDevice uid: String) -> DeviceEQ { eqByDevice[uid] ?? DeviceEQ() }

    /// 볼륨을 바꿨거나 음소거한 앱(정렬).
    public var adjustedApps: [String] { Set(appVolumes.keys).union(mutedApps).sorted() }

    public mutating func enableAudio() {
        audioEnabled = true
    }

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case widgetOrder, widgetOrderVersion, enabledWidgets, knownWidgets, expandTrigger, reopensLastPage, notchHotkey, hoverDelay, collapseDelay, launchAtLogin
        case activityPriority, enabledActivities, knownActivities, hiddenBubbles, musicSourceOrder, musicArtworkGlow, musicLyricsEnabled
        case clipboardMaxItems, clipboardIgnoreConcealed, clipboardIgnoredBundleIDs
        case clipboardAutoClearMinutes, clipboardClearOnLockOrSleep, cleanURLEnabled
        case pickerHotkey, pickerAutoPaste, snippetsEnabled, snippets
        case weatherLocationMode, weatherCity, temperatureUnit, weatherRefreshMinutes, weatherWetNotice
        case systemRefreshSeconds, hiddenSystemItems, tempAlertCelsius, storageScanFolders, shelfKeepCopies
        case shelfRetentionHours, shelfAddsCaptures, shelfWatchesDownloads
        case ocrLanguages, ocrHotkey, mediaJPEGQuality, mediaMaxPixel
        case showWindowOutline, warnOtherNotchApps, displayPreference
        case notchMaterial, hapticsEnabled, hideFromCapture, menuBarIconVisible, presentationMode
        case claudeEnabled, claudeAutoExpand, claudeDoneNotice, claudeLimitNotice
        case chatAgents, threadAgents, mutedMusicApps, geminiEnabled, geminiAutoExpand, geminiDoneNotice, geminiLimitNotice, geminiApprovalTools
        case gptEnabled, gptAutoExpand, gptDoneNotice, gptLimitNotice
        // Stage 3
        case audioEnabled, appVolumes, mutedApps, eqByDevice, spatialMode, eightD, surround
    }

    /// Every key is optional and a bad value falls back to its default; one broken key never drops the rest.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var s = AppSettings()
        func set<T: Decodable>(_ path: WritableKeyPath<AppSettings, T>, _ key: CodingKeys) {
            if let v = try? c.decodeIfPresent(T.self, forKey: key) { s[keyPath: path] = v }
        }
        func setLossy<T: Decodable>(_ path: WritableKeyPath<AppSettings, [T]>, _ key: CodingKeys) {
            if let v = c.lossyArray(T.self, forKey: key) { s[keyPath: path] = v }
        }

        let usesPreviousDefault = !c.contains(.widgetOrderVersion)
            && (try? c.decode([String].self, forKey: .widgetOrder)) == Self.previousWidgetOrder
        if !usesPreviousDefault, let order = c.lossyArray(WidgetID.self, forKey: .widgetOrder) {
            var seen = Set<WidgetID>()
            let kept = order.filter { seen.insert($0).inserted }
            s.widgetOrder = kept + WidgetID.allCases.filter { !seen.contains($0) }
        }
        if let v = c.lossyArray(WidgetID.self, forKey: .enabledWidgets) { s.enabledWidgets = Set(v) }
        if let v = c.lossyArray(ActivityKind.self, forKey: .enabledActivities) { s.enabledActivities = Set(v) }
        if let v = c.lossyArray(SystemItem.self, forKey: .hiddenSystemItems) { s.hiddenSystemItems = Set(v) }
        setLossy(\.activityPriority, .activityPriority)
        setLossy(\.musicSourceOrder, .musicSourceOrder)
        setLossy(\.snippets, .snippets)

        set(\.hiddenBubbles, .hiddenBubbles)
        set(\.expandTrigger, .expandTrigger)
        set(\.notchHotkey, .notchHotkey)
        set(\.hoverDelay, .hoverDelay)
        set(\.collapseDelay, .collapseDelay)
        set(\.launchAtLogin, .launchAtLogin)
        set(\.musicArtworkGlow, .musicArtworkGlow)
        set(\.musicLyricsEnabled, .musicLyricsEnabled)
        set(\.clipboardMaxItems, .clipboardMaxItems)
        set(\.clipboardIgnoreConcealed, .clipboardIgnoreConcealed)
        set(\.clipboardIgnoredBundleIDs, .clipboardIgnoredBundleIDs)
        set(\.clipboardAutoClearMinutes, .clipboardAutoClearMinutes)
        set(\.clipboardClearOnLockOrSleep, .clipboardClearOnLockOrSleep)
        set(\.cleanURLEnabled, .cleanURLEnabled)
        set(\.pickerHotkey, .pickerHotkey)
        set(\.pickerAutoPaste, .pickerAutoPaste)
        set(\.snippetsEnabled, .snippetsEnabled)
        set(\.weatherLocationMode, .weatherLocationMode)
        set(\.weatherCity, .weatherCity)
        set(\.temperatureUnit, .temperatureUnit)
        set(\.weatherRefreshMinutes, .weatherRefreshMinutes)
        set(\.weatherWetNotice, .weatherWetNotice)
        set(\.systemRefreshSeconds, .systemRefreshSeconds)
        set(\.tempAlertCelsius, .tempAlertCelsius)
        set(\.storageScanFolders, .storageScanFolders)
        set(\.shelfKeepCopies, .shelfKeepCopies)
        set(\.shelfRetentionHours, .shelfRetentionHours)
        set(\.shelfAddsCaptures, .shelfAddsCaptures)
        set(\.shelfWatchesDownloads, .shelfWatchesDownloads)
        set(\.ocrLanguages, .ocrLanguages)
        set(\.ocrHotkey, .ocrHotkey)
        set(\.mediaJPEGQuality, .mediaJPEGQuality)
        set(\.mediaMaxPixel, .mediaMaxPixel)
        set(\.showWindowOutline, .showWindowOutline)
        set(\.warnOtherNotchApps, .warnOtherNotchApps)
        set(\.displayPreference, .displayPreference)
        set(\.notchMaterial, .notchMaterial)
        set(\.hapticsEnabled, .hapticsEnabled)
        set(\.hideFromCapture, .hideFromCapture)
        set(\.menuBarIconVisible, .menuBarIconVisible)
        set(\.reopensLastPage, .reopensLastPage)
        set(\.chatAgents, .chatAgents)
        set(\.threadAgents, .threadAgents)
        set(\.mutedMusicApps, .mutedMusicApps)
        set(\.presentationMode, .presentationMode)
        set(\.claudeEnabled, .claudeEnabled)
        set(\.claudeAutoExpand, .claudeAutoExpand)
        set(\.claudeDoneNotice, .claudeDoneNotice)
        set(\.claudeLimitNotice, .claudeLimitNotice)
        set(\.geminiEnabled, .geminiEnabled)
        set(\.geminiAutoExpand, .geminiAutoExpand)
        set(\.geminiDoneNotice, .geminiDoneNotice)
        set(\.geminiLimitNotice, .geminiLimitNotice)
        if let v = c.lossyArray(String.self, forKey: .geminiApprovalTools) { s.geminiApprovalTools = Set(v) }
        set(\.gptEnabled, .gptEnabled)
        set(\.gptAutoExpand, .gptAutoExpand)
        set(\.gptDoneNotice, .gptDoneNotice)
        set(\.gptLimitNotice, .gptLimitNotice)
        // Stage 3 — audio
        set(\.audioEnabled, .audioEnabled)
        if let v = try? c.decodeIfPresent([String: Lossy<Double>].self, forKey: .appVolumes) {
            s.appVolumes = v.compactMapValues { $0.value.map(AudioVolume.snapped) }.filter { $0.value != 1 }
        }
        if let v = c.lossyArray(String.self, forKey: .mutedApps) { s.mutedApps = Set(v) }
        if let v = try? c.decodeIfPresent([String: Lossy<DeviceEQ>].self, forKey: .eqByDevice) {
            s.eqByDevice = v.compactMapValues { $0.value?.sanitized() }
        }
        set(\.spatialMode, .spatialMode)
        set(\.eightD, .eightD)
        set(\.surround, .surround)
        s.eightD = s.eightD.clamped()
        s.surround = s.surround.clamped()

        let knownWidgets = c.lossyArray(WidgetID.self, forKey: .knownWidgets).map(Set.init)
            ?? WidgetID.beforeKnownWidgets
        s.mergeNewWidgets(knownWhenSaved: knownWidgets)
        // 기존 기본 순서(Claude → 선반 → …)에 새로 들어온 AI 는 앞선 AI 바로 뒤에 둔다. 직접 정한 순서에서는 끝에 붙는다.
        for (new, before) in [(WidgetID.gemini, WidgetID.claude), (.gpt, .gemini)] where !knownWidgets.contains(new) {
            let agents: Set<WidgetID> = knownWidgets.contains(.gemini) ? [.gpt] : [.gemini, .gpt]
            guard s.widgetOrder.filter({ !agents.contains($0) }) == WidgetID.defaultOrder.filter({ !agents.contains($0) }) else { break }
            s.widgetOrder.removeAll { $0 == new }
            s.widgetOrder.insert(new, at: s.widgetOrder.firstIndex(of: before).map { $0 + 1 } ?? 0)
        }
        let known = c.lossyArray(ActivityKind.self, forKey: .knownActivities).map(Set.init)
            ?? ActivityKind.beforeKnownActivities
        s.mergeNewActivities(knownWhenSaved: known)
        self = s
    }

    /// 저장할 때 몰랐던 종류를 기본값대로 더한다: 기본 켬이면 켜고, 순위에 없으면 기본 순위에서 바로 뒤에 오는 종류 앞에 넣는다.
    /// (예전 순위 끝에 붙이면 `musicPeek` 이 늘 떠 있는 `music` 보다 아래라 뽑히지 않는다.)
    private mutating func mergeNewActivities(knownWhenSaved known: Set<ActivityKind>) {
        let defaults = AppSettings()
        var order = activityPriority
        for kind in ActivityKind.allCases where !known.contains(kind) {
            if defaults.enabledActivities.contains(kind) { enabledActivities.insert(kind) }
            guard !order.contains(kind), let at = defaults.activityPriority.firstIndex(of: kind) else { continue }
            let next = defaults.activityPriority[(at + 1)...].compactMap { order.firstIndex(of: $0) }.first
            order.insert(kind, at: next ?? order.endIndex)
        }
        activityPriority = order
        // 곡 변경 띠만 켜져도 음악 폴링이 돈다. 음악 위젯·날개를 모두 꺼 둔 사용자에게는 켜지 않는다(순위에는 둔다).
        if !known.contains(.musicPeek), !enabledActivities.contains(.music), !enabledWidgets.contains(.music) {
            enabledActivities.remove(.musicPeek)
        }
        knownActivities = Set(ActivityKind.allCases)
    }

    /// 저장할 때 몰랐던 위젯은 켠다(위젯은 모두 기본 켬). 순서는 위에서 `widgetOrder` 끝에 붙였다.
    private mutating func mergeNewWidgets(knownWhenSaved known: Set<WidgetID>) {
        enabledWidgets.formUnion(WidgetID.allCases.filter { !known.contains($0) })
        knownWidgets = Set(WidgetID.allCases)
    }

    /// Missing keys take defaults, widgetOrder gains missing widgets and loses duplicates/unknown values, corrupt data yields defaults.
    public static func decodeMerged(_ data: Data?) -> AppSettings {
        guard let data, let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }
}

private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

private extension KeyedDecodingContainer {
    /// Decodes an array element by element, skipping elements that fail (e.g. unknown enum raw values).
    func lossyArray<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T]? {
        (try? decodeIfPresent([Lossy<T>].self, forKey: key))?.compactMap(\.value)
    }
}
