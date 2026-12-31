import AchirdCore
import Foundation
import Observation

/// 앱 전체 싱글턴 묶음. 이후 Task 들이 서비스 프로퍼티(eventLog 등)를 여기에 추가한다.
@MainActor
final class Services {
    let settings: SettingsStore
    let eventLog: EventLog
    let systemMonitor: SystemMonitor
    let batteryMonitor: BatteryMonitor
    let weatherService: WeatherService
    let musicCoordinator: MusicCoordinator
    let clipboardMonitor: ClipboardMonitor
    let shelfStore: ShelfStore
    let storageCleanup: StorageCleanupModel
    let launchAtLogin: LaunchAtLoginController
    /// 기능이 쓰는 시스템 권한의 상태와 요청(설정 창 "권한" 화면, 기능별 요청 시점).
    let permissions: PermissionCenter
    /// 오래 걸리는 작업의 진행 라이브 액티비티(Task 14–16 이 쓴다).
    let taskProgress = TaskProgressCenter()
    /// 메뉴·설정에서 켜는 잠자기 방지.
    let caffeinate: Caffeinate
    /// 노치 타이머(5·10·25분).
    let timer = NotchTimer()
    /// 블루투스 이어폰·스피커 연결 알림(권한 없음).
    let earphones = EarphoneSource()
    /// 캡처·다운로드 폴더(설정에서 켤 때만 읽는다).
    let folderInbox: FolderInboxWatcher
    /// 카메라·마이크 사용 여부(권한 없음).
    let privacyMonitor = PrivacyMonitor()
    /// Claude Code 데스크탑 세션: 승인 대기열·세션 목록. 서버·파일 감시는 AppDelegate 가 설정에 맞춰 켠다.
    let claude: ClaudeCenter
    let claudeDisk: ClaudeDiskReader
    /// Antigravity(Gemini) 세션: DB 감시·실시간 도구 추적·PreToolUse 승인 대기열.
    let gemini: GeminiCenter
    let geminiDB: GeminiDBReader
    /// ChatGPT 앱·CLI 의 Codex(GPT) 세션: 세션 표·기록 감시와 PermissionRequest 승인 대기열.
    let gpt: GeminiCenter
    let codex = CodexReader()

    func agent(_ brand: AgentBrand) -> GeminiCenter { brand == .gemini ? gemini : gpt }
    // Stage 3
    /// 앱별 볼륨·EQ·출력 장치·공간 효과.
    let audioEngine: AudioEngine

    init(settings: SettingsStore = SettingsStore(),
         eventLog: EventLog = EventLog(directory: EventLog.defaultDirectory)) {
        self.settings = settings
        self.eventLog = eventLog
        folderInbox = FolderInboxWatcher(settings: settings)
        systemMonitor = SystemMonitor(source: HostSensorSource(),
                                      interval: { max(0.5, settings.settings.systemRefreshSeconds) })
        batteryMonitor = BatteryMonitor(defaults: .standard)
        weatherService = WeatherService(settings: settings, locator: LocationResolver(), eventLog: eventLog)
        // 토큰 저장 실패는 OSStatus 만 남긴다.
        let pear = PearClient(tokens: KeychainTokenStore(account: "pear-api-token"),
                              log: { eventLog.log("music", $0, $1) })
        musicCoordinator = MusicCoordinator(client: pear, settings: settings, artwork: ArtworkCache(), eventLog: eventLog,
                                            system: NowPlayingAdapterClient.bundled(log: { eventLog.log("music", $0, $1) }))
        // 기록은 암호화해 저장하고 키는 Keychain 에 둔다. 키를 못 얻으면 메모리에만 둔다(평문으로 쓰지 않는다).
        clipboardMonitor = ClipboardMonitor(
            settings: settings,
            store: ClipboardStore(directory: ClipboardStore.defaultDirectory, keys: KeychainKeyProvider(),
                                  maxItems: settings.settings.clipboardMaxItems),
            eventLog: eventLog)
        shelfStore = ShelfStore(directory: ShelfStore.defaultDirectory, keepCopies: { settings.settings.shelfKeepCopies },
                                retentionHours: { settings.settings.shelfRetentionHours })
        storageCleanup = StorageCleanupModel(settings: settings, eventLog: eventLog)
        caffeinate = Caffeinate(log: { eventLog.log("caffeinate", $0, $1) })
        let loginItems = SMLoginItemService()
        launchAtLogin = LaunchAtLoginController(service: loginItems)
        let system = SystemPermissions(loginItems: loginItems)
        let permissions = PermissionCenter(system: system, log: { eventLog.log("permission", $0, $1) })
        system.onLocationChange = { [weak permissions] in permissions?.refresh() }
        self.permissions = permissions
        let disk = ClaudeDiskReader()
        claudeDisk = disk
        let dayFile = ClaudeDayFile()
        claude = ClaudeCenter(now: Date.init, log: { eventLog.log("claude", $0, $1) },
                              fileSource: { disk.load() }, transcriptTail: { disk.tail($0) },
                              readConversationTail: disk.conversationTail,
                              hiddenQuestionDefaults: .standard,
                              dayLog: dayFile.load(), saveDayLog: { dayFile.save($0) })
        geminiDB = GeminiDBReader()
        gemini = GeminiCenter(now: Date.init,
                              approvalTools: { settings.settings.geminiApprovalTools },
                              log: { eventLog.log("gemini", $0, $1) })
        gpt = GeminiCenter(brand: .gpt, now: Date.init, approvalTools: { [] }, log: { eventLog.log("gpt", $0, $1) })
        // Stage 3
        audioEngine = AudioEngine(settings: settings, eventLog: eventLog, permissions: permissions)
    }
}

/// `read` 가 읽은 관찰 값이 바뀔 때마다 `onChange` 를 메인 액터에서 부르고 다시 등록한다.
@MainActor
func observeContinuously(_ read: @escaping @Sendable @MainActor () -> Void,
                         onChange: @escaping @Sendable @MainActor () -> Void) {
    withObservationTracking(read) {
        Task { @MainActor in
            onChange()
            observeContinuously(read, onChange: onChange)
        }
    }
}
