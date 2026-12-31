import AchirdCore
import SwiftUI

struct WidgetsPane: View {
    @Bindable var store: SettingsStore

    var body: some View {
        SettingsForm {
            Section {
                ReorderableToggleRows(
                    rows: store.settings.widgetOrder.map {
                        ReorderRow(id: $0.rawValue, title: $0.title, detail: store.offNote($0.rawValue) ?? ([.gemini, .gpt].contains($0) ? String(localized: "\($0.chatName) 채팅도 함께 보입니다") : nil), isOn: store.settings.enabledWidgets.contains($0))
                    },
                    onToggle: { id, on in
                        guard let widget = WidgetID(rawValue: id) else { return }
                        if on { store.settings.enabledWidgets.insert(widget) } else { store.settings.enabledWidgets.remove(widget) }
                    },
                    onMove: { from, to in store.settings.widgetOrder.move(fromOffsets: from, toOffset: to) })
            } header: {
                Text("펼친 화면의 위젯")
            } footer: {
                FootNote(String(localized: "기본 배치는 함께 쓰는 위젯을 한 페이지에 모읍니다. 순서를 바꾸면 위에서 아래로 정한 순서대로 화면 폭에 맞춰 배치합니다. 위젯을 꺼도 클립보드 기록(빠른 선택 창)과 라이브 액티비티에 쓰는 측정(배터리·음악·온도 경고 등)은 계속됩니다."))
                if store.settings.widgetOrder != WidgetID.defaultOrder {
                    Button("기본 순서로 복원") { store.settings.widgetOrder = WidgetID.defaultOrder }
                }
            }
        }
    }
}
