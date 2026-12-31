import AchirdCore
import AppKit
import SwiftUI

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Settings/SettingsWindowController.swift, SettingsView.swift (GPL-3.0):
//   `NSWindow` + `NSHostingView` 로 설정 창을 직접 만들고 이미 열려 있으면 앞으로 가져오는 구조, `NavigationSplitView` +
//   `List(selection:)` 사이드바 구성(`.toolbar(removing: .sidebarToggle)`, 고정 열 폭). 활성화 정책 전환(.regular)은 가져오지 않았다(LSUIElement 유지).

enum SettingsPaneID: String, CaseIterable, Identifiable {
    case general, permissions, widgets, activities, music, audio, clipboard, weather, system, shelf, ai, claude, gemini, gpt, developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "일반")
        case .permissions: String(localized: "권한")
        case .widgets: String(localized: "위젯")
        case .activities: String(localized: "라이브 액티비티")
        case .music: String(localized: "음악")
        case .clipboard: String(localized: "클립보드")
        case .weather: String(localized: "날씨")
        case .system: String(localized: "시스템·저장공간")
        case .shelf: String(localized: "선반")
        case .ai: String(localized: "AI 연결")
        case .claude: String(localized: "Claude 연동")
        case .gemini: String(localized: "Gemini 연동")
        case .gpt: String(localized: "GPT 연동")
        case .developer: String(localized: "개발자")
        case .audio: String(localized: "오디오")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .permissions: "lock.shield"
        case .widgets: "square.grid.2x2"
        case .activities: "waveform"
        case .music: "music.note"
        case .clipboard: "doc.on.clipboard"
        case .weather: "cloud.sun"
        case .system: "cpu"
        case .shelf: "tray.and.arrow.down"
        case .ai: "point.3.connected.trianglepath.dotted"
        case .claude: "asterisk"
        case .gemini: "sparkle"
        case .gpt: "hexagon"
        case .developer: "hammer"
        case .audio: "speaker.wave.2"
        }
    }
}

private extension SettingsPaneID {
    var tileColor: Color {
        switch self {
        case .general, .system, .developer: Color(nsColor: .systemGray)
        case .permissions, .gemini, .shelf: .blue
        case .widgets, .ai: .indigo
        case .activities: .purple
        case .claude: ClaudeBubbleView.orange
        case .music, .audio: .pink
        case .clipboard: .teal
        case .gpt: Color(red: 0.20, green: 0.60, blue: 0.56) // 흰 표시가 보이게 상표 색보다 어둡다.
        case .weather: .cyan
        }
    }
}

/// 창을 닫았다 열어도 보던 화면이 남게 컨트롤러가 들고 있는 선택 상태.
@MainActor @Observable
final class SettingsNavigation {
    var pane: SettingsPaneID = .general
}

struct SettingsRootView: View {
    let services: Services
    @Bindable var navigation: SettingsNavigation
    let showFaceTest: () -> Void

    var body: some View {
        NavigationSplitView {
            List(selection: $navigation.pane) {
                Section("일반") {
                    paneRow(.general)
                    paneRow(.permissions)
                }
                Section("노치") {
                    paneRow(.widgets)
                    paneRow(.activities)
                }
                Section("AI") {
                    paneRow(.ai)
                    paneRow(.claude)
                    paneRow(.gemini)
                    paneRow(.gpt)
                }
                Section("기능") {
                    paneRow(.music)
                    paneRow(.audio)
                    paneRow(.clipboard)
                    paneRow(.shelf)
                    paneRow(.weather)
                    paneRow(.system)
                }
                Section("기타") {
                    paneRow(.developer)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 480)
    }

    @ViewBuilder private func paneRow(_ pane: SettingsPaneID) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            // 기호마다 크기가 달라 줄 높이와 글자 사이가 들쭉날쭉해지므로 같은 칸에 넣는다.
            Group {
                switch pane {
                case .claude: ClaudeMark(size: 11)
                case .gpt: GPTMark(size: 12)
                default: Image(systemName: pane.symbol).font(.system(size: 10.5, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(pane.tileColor.gradient))
        }
        .tag(pane)
    }

    @ViewBuilder private var detail: some View {
        switch navigation.pane {
        case .general: GeneralPane(store: services.settings, launch: services.launchAtLogin, permissions: services.permissions, showFaceTest: showFaceTest)
        case .permissions: PermissionsPane(center: services.permissions)
        case .widgets: WidgetsPane(store: services.settings)
        case .activities: ActivitiesPane(store: services.settings, caffeinate: services.caffeinate)
        case .music: MusicPane(store: services.settings, coordinator: services.musicCoordinator)
        case .clipboard: ClipboardPane(store: services.settings)
        case .weather: WeatherPane(store: services.settings, permissions: services.permissions)
        case .system: SystemStoragePane(store: services.settings)
        case .shelf: ShelfPane(store: services.settings, inbox: services.folderInbox)
        case .ai: AIPane(store: services.settings, open: { navigation.pane = $0 })
        case .claude: ClaudePane(store: services.settings, center: services.claude, log: { services.eventLog.log("claude", $0, $1) })
        case .gemini: GeminiPane(store: services.settings, center: services.gemini, connection: services.claude, log: { services.eventLog.log("gemini", $0, $1) })
        case .gpt: GPTPane(store: services.settings, center: services.gpt, connection: services.claude, log: { services.eventLog.log("gpt", $0, $1) })
        case .developer: DeveloperPane(store: services.settings, services: services)
        case .audio: AudioSettingsPane(store: services.settings, center: services.audioEngine.center, permissions: services.permissions)
        }
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let services: Services
    private let navigation = SettingsNavigation()
    private let showFaceTest: () -> Void
    private var window: NSWindow?

    init(services: Services, showFaceTest: @escaping () -> Void) {
        self.showFaceTest = showFaceTest
        self.services = services
    }

    /// 열려 있으면 앞으로, 없으면 만들어 연다. `pane` 을 주면 그 화면으로 간다.
    func show(pane: SettingsPaneID? = nil) {
        if let pane { navigation.pane = pane }
        services.launchAtLogin.refresh() // 시스템 설정에서 바뀌었을 수 있다.
        services.permissions.refresh()
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsRootView(services: services, navigation: navigation, showFaceTest: showFaceTest))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "achird notch 설정")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 800, height: 580))
            window.minSize = NSSize(width: 720, height: 480)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// 닫으면 창과 안의 뷰를 버린다: 개발자 화면의 로그 갱신처럼 보일 때만 돌아야 하는 작업이 숨은 창에서 계속 돌지 않게.
    func windowWillClose(_ notification: Notification) {
        // 닫는 콜백 안에서 창을 놓지 않고 한 턴 뒤에 버린다(그 사이 다시 열렸으면 남긴다).
        DispatchQueue.main.async { [weak self] in
            if let window = self?.window, !window.isVisible { self?.window = nil }
        }
    }
}
