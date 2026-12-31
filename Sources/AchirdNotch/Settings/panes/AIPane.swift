import AchirdCore
import AppKit
import SwiftUI

/// "AI 연결": 노치에 띄울 AI 를 고르고 순서를 정한다. 승인 훅은 각 연동 화면에서 설치한다.
struct AIPane: View {
    @Bindable var store: SettingsStore
    let open: (SettingsPaneID) -> Void

    @State private var found: [WidgetID: AgentPresence] = [:]

    var body: some View {
        SettingsForm {
            Section {
                ReorderableToggleRows(
                    rows: store.settings.agentOrder.map { ReorderRow(id: $0.rawValue, title: $0.title, detail: Self.source($0), isOn: store.showsAgent($0)) },
                    onToggle: { id, on in WidgetID(rawValue: id).map { store.setAgent($0, shown: on) } },
                    onMove: { from, to in store.settings.agentOrder.move(fromOffsets: from, toOffset: to) })
            } header: {
                Text("노치에 띄울 AI")
            } footer: {
                FootNote(String(localized: "끄면 그 AI의 페이지와 위성을 숨기고 요청을 받지 않습니다. 위에 있는 AI의 페이지가 먼저 나옵니다."))
            }
            Section {
                ForEach(store.settings.agentOrder, id: \.self) { ai in
                    Picker(ai.title, selection: $store.settings[home: ai]) {
                        Text(verbatim: ai.title).tag(AgentTab.work)
                        if ai != .claude { Text(verbatim: ai.chatName).tag(AgentTab.threads) }
                        Text("\(ai.chatName) 웹").tag(AgentTab.web)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(!store.showsAgent(ai))
                }
            } header: {
                Text("페이지를 열면 먼저 보일 화면")
            } footer: {
                FootNote(String(localized: "ChatGPT와 Gemini는 이 Mac의 앱에서 나눈 채팅 목록이고, 누르면 앱에서 그 대화가 열립니다. Claude 앱은 채팅 목록을 Mac에 남기지 않아 웹으로만 볼 수 있습니다. 웹을 고르면 웹 채팅이 노치 안에 열립니다. 처음 한 번은 화면에서 직접 로그인하세요. Google 로그인은 막힐 수 있습니다."))
            }
            Section {
                ForEach(store.settings.agentOrder, id: \.self) { ai in
                    LabeledContent(ai.title) {
                        HStack(spacing: 10) {
                            Text(status(ai)).foregroundStyle(.secondary)
                            Button("설정…") { open(Self.pane(ai)) }
                                .accessibilityLabel("\(ai.title) 연동 설정 열기")
                        }
                    }
                }
            } header: {
                Text("연결 상태")
            } footer: {
                FootNote(String(localized: "승인 요청에 노치에서 답하려면 훅이 필요합니다. 훅이 없으면 승인은 각 앱에서 묻습니다."))
            }
        }
        .onAppear { found = AgentPresence.look() }
    }

    private static func source(_ ai: WidgetID) -> String {
        switch ai {
        case .gemini: String(localized: "Antigravity 앱과 터미널")
        case .gpt: String(localized: "ChatGPT 앱과 터미널의 Codex")
        default: String(localized: "Claude 앱과 터미널의 Claude Code")
        }
    }

    private static func pane(_ ai: WidgetID) -> SettingsPaneID {
        switch ai {
        case .gemini: .gemini
        case .gpt: .gpt
        default: .claude
        }
    }

    private func status(_ ai: WidgetID) -> String {
        guard let f = found[ai] else { return "" }
        return f.hook ? String(localized: "훅 설치됨") : f.app ? String(localized: "훅 설치 안 됨") : String(localized: "이 Mac에 없음")
    }
}
