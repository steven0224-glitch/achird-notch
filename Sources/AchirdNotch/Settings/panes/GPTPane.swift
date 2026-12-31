import AchirdCore
import SwiftUI

/// "GPT 연동": 켜기·자동 펼침·끝남·한도 알림, `~/.codex/hooks.json` 승인 훅 설치·제거.
struct GPTPane: View {
    @Bindable var store: SettingsStore
    let center: GeminiCenter
    let connection: ClaudeCenter
    let log: (String, [String: String]) -> Void

    var body: some View {
        SettingsForm {
            Section {
                Toggle("GPT 연동 켜기", isOn: $store.settings.gptEnabled)
                Toggle("승인 요청이 오면 노치 펼치기", isOn: $store.settings.gptAutoExpand)
                    .disabled(!store.settings.gptEnabled)
                Toggle("작업이 끝나면 접힌 노치에 알림", isOn: $store.settings.gptDoneNotice)
                    .disabled(!store.settings.gptEnabled)
                Toggle("요금제 한도가 90%를 넘거나 초기화되면 접힌 노치에 알림", isOn: $store.settings.gptLimitNotice)
                    .disabled(!store.settings.gptEnabled)
                ConnectionProblemRow(problem: connection.connectionProblem)
            } footer: {
                FootNote(String(localized: "ChatGPT 앱과 터미널의 Codex 작업을 보여 줍니다. 일반 ChatGPT 대화는 나오지 않습니다. 한도는 이 Mac의 Codex가 마지막으로 답을 받은 때의 값이라, 다른 기기에서 쓴 만큼은 다음 답을 받아야 반영됩니다."))
            }
            HookFileSection(hooks: CodexHook.hooks, url: CodexApp.hooksURL,
                            footer: String(localized: "훅이 없어도 세션 목록·위성·끝남 알림·한도는 동작합니다. 훅은 승인을 노치에서 답할 때만 씁니다."),
                            savedNote: String(localized: "저장했습니다. Codex는 새 훅을 바로 쓰지 않습니다. ChatGPT 앱의 설정 > Hooks(터미널은 /hooks)에서 이 훅을 허용하세요."),
                            log: log) {
                LabeledContent("Codex 세션 기록") {
                    let exists = CodexApp.databaseURL() != nil
                    Text(!exists ? "없음 (Codex를 쓴 적이 없음)" : center.databaseUnreadable ? "읽지 못함" : "연결됨 (읽기 전용)")
                        .foregroundStyle(exists && center.databaseUnreadable ? .red : .secondary)
                }
                // 설정을 바꾸면 다음 대화부터 달라지므로 가장 최근 대화만 본다.
                if let latest = center.rows.max(by: { $0.lastModified < $1.lastModified }), center.selfReviewed.contains(latest.id) {
                    Text("이 Mac의 Codex는 승인을 스스로 검토하도록 설정돼 있어, 훅을 설치해도 노치에 승인 카드가 뜨지 않습니다. 노치에서 답하려면 Codex의 승인 검토를 \"사용자\"로 바꾸세요.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("GPT 연동")
    }
}
