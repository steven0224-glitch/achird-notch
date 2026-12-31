import AchirdCore
import AppKit
import SwiftUI

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Settings/SettingsWindowController.swift (GPL-3.0):
//   `NSWindow` + `NSHostingView` 로 설정 창을 직접 만들고 이미 열려 있으면 앞으로 가져오는 구조. 활성화 정책 전환(.regular)은 가져오지 않았다(LSUIElement 유지).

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
        case .claude: "Claude Code"
        case .gemini: AgentBrand.gemini.name
        case .gpt: AgentBrand.gpt.name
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

/// 창을 닫았다 열어도 보던 화면이 남게 컨트롤러가 들고 있는 선택 상태.
@MainActor @Observable
final class SettingsNavigation {
    var pane: SettingsPaneID = .general
}

struct SettingsRootView: View {
    let services: Services
    @Bindable var navigation: SettingsNavigation
    let showFaceTest: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var sidebarFocused: Bool
    @Namespace private var chosen
    @State private var hovered: SettingsPaneID?

    /// 왼쪽 메뉴의 묶음. 제목 없이 간격으로만 나눈다.
    private static let groups: [[SettingsPaneID]] = [
        [.general, .permissions], [.widgets, .activities], [.ai, .claude, .gemini, .gpt],
        [.music, .audio, .clipboard, .shelf, .weather, .system], [.developer],
    ]

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 0) {
                Text(navigation.pane.title)
                    .font(.system(size: 20, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(EdgeInsets(top: 18, leading: 24, bottom: 0, trailing: 24))
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 720, minHeight: 480)
    }

    /// 창 안에 떠 있는 유리판. 닫기 단추도 이 판 위에 놓인다.
    private var sidebar: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return ScrollView {
            VStack(spacing: 11) {
                ForEach(Self.groups, id: \.self) { group in
                    VStack(spacing: 1) { ForEach(group) { paneRow($0) } }
                }
            }
            .padding(EdgeInsets(top: 0, leading: 8, bottom: 8, trailing: 8))
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .padding(.top, 42)
        .frame(width: 196)
        .modifier(SidebarGlass(shape: shape))
        .clipShape(shape)
        .padding(8)
        .focusable()
        .focusEffectDisabled()
        .focused($sidebarFocused)
        .onMoveCommand { direction in
            let all = Self.groups.flatMap { $0 }
            guard let now = all.firstIndex(of: navigation.pane), direction == .up || direction == .down else { return }
            let next = now + (direction == .down ? 1 : -1)
            if all.indices.contains(next) { navigation.pane = all[next] }
        }
        .onAppear { sidebarFocused = true }
    }

    private func paneRow(_ pane: SettingsPaneID) -> some View {
        let on = navigation.pane == pane
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            navigation.pane = pane
            sidebarFocused = true
        } label: {
            HStack(spacing: 8) {
                Group {
                    switch pane {
                    case .claude: ClaudeMark(size: 13)
                    case .gpt: GPTMark(size: 14)
                    default: Image(systemName: pane.symbol).font(.system(size: 14, weight: .medium))
                    }
                }
                .foregroundStyle(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.65)))
                .frame(width: 22)
                Text(pane.title).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 29)
            .background {
                if on { shape.fill(.primary.opacity(0.10)).matchedGeometryEffect(id: "pane", in: chosen) }
                else if hovered == pane { shape.fill(.primary.opacity(0.05)) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? pane : hovered == pane ? nil : hovered }
        .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0), value: on)
        .accessibilityAddTraits(on ? .isSelected : [])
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

/// macOS 26 부터는 유리, 그 전에는 사이드바 재질.
private struct SidebarGlass: ViewModifier {
    let shape: RoundedRectangle

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).overlay(shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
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
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.setContentSize(NSSize(width: 820, height: 600))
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
