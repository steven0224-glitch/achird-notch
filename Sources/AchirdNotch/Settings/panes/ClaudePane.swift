import AchirdCore
import SwiftUI

/// "Claude 연동": 켜기·자동 펼침·끝남 알림, `~/.claude/settings.json` 훅 설치·제거(미리보기 → 쓰기), mod 상태(읽기만).
struct ClaudePane: View {
    @Bindable var store: SettingsStore
    let center: ClaudeCenter
    let log: (String, [String: String]) -> Void

    @State private var modEnabled: Bool?
    @State private var readFailed = false
    @State private var marketplaceKnown = false

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let settingsURL = home.appending(path: ".claude/settings.json")
    private static let marketplacesURL = home.appending(path: ".claude/plugins/known_marketplaces.json")

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Claude 연동 켜기", isOn: $store.settings.claudeEnabled)
                Toggle("승인 요청이 오면 노치 펼치기", isOn: $store.settings.claudeAutoExpand)
                    .disabled(!store.settings.claudeEnabled)
                Toggle("작업이 끝나면 접힌 노치에 알림", isOn: $store.settings.claudeDoneNotice)
                    .disabled(!store.settings.claudeEnabled)
                Toggle("요금제 한도가 90%를 넘거나 초기화되면 접힌 노치에 알림", isOn: $store.settings.claudeLimitNotice)
                    .disabled(!store.settings.claudeEnabled)
                ConnectionProblemRow(problem: center.connectionProblem)
            } footer: {
                FootNote(String(localized: "Claude 앱을 보고 있으면 위성만 보이고, 답하지 않은 채 다른 앱으로 옮기면 펼칩니다. 연동을 끄면 Claude 위성과 페이지를 숨기고 요청을 받지 않습니다(Gemini·GPT 연동도 꺼져 있으면 로컬 서버를 닫습니다). 훅이 남아 있어도 Claude Code가 자체 승인 창을 띄웁니다."))
            }
            HookFileSection(hooks: HookInstaller.claude, url: Self.settingsURL,
                            footer: String(localized: "훅은 승인·질문에 노치에서 답하고 작업이 끝난 때를 아는 데 씁니다."),
                            showsLogi: true, log: log, onReload: reload) {}
            modSection
        }
        .navigationTitle("Claude 연동")
    }

    // MARK: mod

    /// 설치 스크립트가 앱 안에 함께 넣는다. 앱을 새로 설치해도 자리가 같다.
    private static let modURL = Bundle.main.bundleURL.appending(path: "Contents/Resources/mod")

    @ViewBuilder private var modSection: some View {
        Section {
            LabeledContent("마켓 achird-local") { Text(marketplaceKnown ? "등록됨" : "없음").foregroundStyle(.secondary) }
            LabeledContent("achird-bridge") {
                Text(readFailed ? "알 수 없음" : modEnabled == true ? "켜짐" : modEnabled == false ? "꺼짐" : "설치 안 됨")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("설치 명령 (터미널에서)").font(.callout)
                Text(verbatim: "claude plugin marketplace add \"\(Self.modURL.path)\"\nclaude plugin install achird-bridge@achird-local")
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
            }
        } header: {
            Text("mod (요금제 한도·대화창·작업 목록)")
        } footer: {
            FootNote(String(localized: "mod가 없어도 승인·질문·세션 목록은 훅과 세션 파일로 동작합니다. 한도와 대화창 %는 mod가 있어야 보입니다. 이 화면은 상태를 읽기만 합니다."))
        }
    }

    /// 훅 묶음이 설정 파일을 다시 읽을 때 함께 본다.
    private func reload() {
        // 끊긴 심링크는 "없음" 이 아니라 못 읽은 것이다.
        let exists = (try? FileManager.default.attributesOfItem(atPath: Self.settingsURL.path)) != nil
        let data = exists ? try? Data(contentsOf: Self.settingsURL) : Data()
        readFailed = data == nil
        let settings = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        modEnabled = (settings?["enabledPlugins"] as? [String: Any])?["achird-bridge@achird-local"] as? Bool
        let markets = (try? Data(contentsOf: Self.marketplacesURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        marketplaceKnown = markets?["achird-local"] != nil
    }
}
