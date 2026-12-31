import AchirdCore
import AppKit

/// 이 맥에 AI 앱이나 그 설정 폴더가 있는지, 노치의 승인 훅이 설치돼 있는지.
struct AgentPresence {
    var app = false, hook = false

    @MainActor static func look() -> [WidgetID: AgentPresence] {
        let installed = { (ids: [String]) in ids.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil } }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folder = { (name: String) in FileManager.default.fileExists(atPath: home.appending(path: name).path) }
        let read = { (url: URL) in (try? Data(contentsOf: url)) ?? Data() }
        return [
            .claude: AgentPresence(app: folder(".claude"), hook: !HookInstaller.analyze(read(home.appending(path: ".claude/settings.json"))).oursInstalled.isEmpty),
            .gemini: AgentPresence(app: folder(".gemini") || installed([GeminiApp.bundleID, GeminiApp.ideBundleID]),
                                   hook: GeminiHookInstaller.analyze(read(GeminiApp.hooksURL)).isInstalled),
            .gpt: AgentPresence(app: folder(".codex") || installed(CodexApp.bundleIDs),
                                hook: !HookInstaller.analyze(read(CodexApp.hooksURL), hooks: CodexHook.hooks).oursInstalled.isEmpty),
        ]
    }
}

extension SettingsStore {
    /// 위젯 화면에서 페이지를 끈 AI 도 꺼진 것으로 보인다. 여기서 켜면 둘 다 켠다.
    func showsAgent(_ ai: WidgetID) -> Bool {
        settings.enabledWidgets.contains(ai) && (AgentBrand(rawValue: ai.rawValue).map { settings[agent: $0].enabled } ?? settings.claudeEnabled)
    }

    func setAgent(_ ai: WidgetID, shown: Bool) {
        if shown { settings.enabledWidgets.insert(ai) }
        if let brand = AgentBrand(rawValue: ai.rawValue) { settings[agent: brand].enabled = shown } else { settings.claudeEnabled = shown }
    }
}
