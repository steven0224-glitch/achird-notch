import AchirdCore
import SwiftUI

struct ActivitiesPane: View {
    @Bindable var store: SettingsStore
    let caffeinate: Caffeinate

    var body: some View {
        SettingsForm {
            Section {
                ReorderableToggleRows(
                    rows: completedOrder(store.settings.activityPriority).map {
                        ReorderRow(id: $0.rawValue, title: $0.title, detail: store.offNote($0.rawValue) ?? store.hiddenNote($0) ?? $0.detail,
                                   isOn: store.settings.enabledActivities.contains($0))
                    },
                    onToggle: { id, on in
                        guard let kind = ActivityKind(rawValue: id) else { return }
                        store.settings.hiddenBubbles[kind] = nil
                        if on { store.settings.enabledActivities.insert(kind) } else { store.settings.enabledActivities.remove(kind) }
                    },
                    onMove: { from, to in
                        var order = completedOrder(store.settings.activityPriority)
                        order.move(fromOffsets: from, toOffset: to)
                        store.settings.activityPriority = order
                    })
            } header: {
                Text("접힌 노치 양옆에 띄울 상황")
            } footer: {
                FootNote(String(localized: "위에 있을수록 우선순위가 높습니다. 날개에는 켜져 있는 것 중 가장 높은 하나만 보입니다. ")
                    + String(localized: "Claude·Gemini·GPT·카메라·마이크·잠자기 방지·타이머는 날개를 쓰지 않고 노치 왼쪽 위성으로 함께 보이며, 위에 있는 것이 노치에 가깝습니다."))
            }
            Section {
                LabeledContent("잠자기 방지") {
                    HStack {
                        status.foregroundStyle(.secondary)
                        Menu(caffeinate.state.isOn(at: .now) ? "시간 바꾸기" : "켜기") {
                            ForEach(KeepAwake.choices.indices, id: \.self) { i in
                                Button(caffeinate.state.choiceTitle(KeepAwake.choices[i], now: .now)) {
                                    caffeinate.choose(KeepAwake.choices[i])
                                }
                            }
                        }
                        .fixedSize()
                        if caffeinate.state.isOn(at: .now) { Button("끄기") { caffeinate.stop() } }
                    }
                }
                FootNote(String(localized: "고른 시간 동안 화면이 저절로 꺼지지 않고 Mac이 잠자기에 들지 않습니다. 시간이 도는 동안 다시 고르면 남은 시간에 더합니다. ")
                    + String(localized: "메뉴바·노치 우클릭 메뉴에서도 켜고 끕니다. 앱을 끝내면 풀리고, 덮개를 닫아 재우는 것은 막지 않습니다."))
            } header: {
                Text("잠자기 방지")
            }
        }
        .navigationTitle("라이브 액티비티")
    }

    @ViewBuilder private var status: some View {
        switch caffeinate.state {
        case .until(let end) where end > .now: KeepAwakeRemainingText(end: end, suffix: String(localized: " 남음"))
        case .indefinitely: Text("무기한")
        default: Text("꺼짐")
        }
    }
}
