import AchirdCore
import AppKit
import SwiftUI

struct SystemStoragePane: View {
    @Bindable var store: SettingsStore

    private static let refreshChoices = [1.0, 2.0, 5.0, 10.0]
    private let home = FileManager.default.homeDirectoryForCurrentUser

    var body: some View {
        SettingsForm {
            Section {
                ForEach(SystemItem.shownOrder, id: \.self) { item in
                    Toggle(item.title, isOn: Binding(
                        get: { !store.settings.hiddenSystemItems.contains(item) },
                        set: { visible in
                            if visible { store.settings.hiddenSystemItems.remove(item) } else { store.settings.hiddenSystemItems.insert(item) }
                        }))
                }
                SettingsPicker(String(localized: "갱신 주기"), selection: $store.settings.systemRefreshSeconds) {
                    ForEach(choices(Self.refreshChoices, including: store.settings.systemRefreshSeconds), id: \.self) {
                        Text(String(format: String(localized: "%g초"), $0)).tag($0)
                    }
                }
            } header: {
                Text("시스템 상태 위젯")
            } footer: {
                FootNote(String(localized: "위젯은 펼친 화면에 보일 때만 측정합니다. 위젯 자체를 끄려면 \"위젯\" 화면에서 끄세요."))
            }

            Section {
                Toggle("CPU 온도 경고", isOn: Binding(
                    get: { store.settings.enabledActivities.contains(.tempAlert) },
                    set: { on in
                        if on { store.settings.enabledActivities.insert(.tempAlert) } else { store.settings.enabledActivities.remove(.tempAlert) }
                    }))
                StepperRow(title: String(localized: "경고 기준"), value: $store.settings.tempAlertCelsius, in: 60 ... 110, step: 5,
                           text: "\(Int(store.settings.tempAlertCelsius)) °C")
                .disabled(!store.settings.enabledActivities.contains(.tempAlert))
            } header: {
                Text("온도 경고")
            } footer: {
                FootNote(String(localized: "가장 뜨거운 다이 온도가 기준 이상이면 접힌 노치 양옆에 경고를 띄웁니다. 켜 두면 위젯이 닫혀 있어도 10초마다 온도만 확인합니다."))
            }

            Section {
                ForEach(store.settings.storageScanFolders, id: \.self) { folder in
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(folder)
                        Spacer()
                        Button(role: .destructive) {
                            store.settings.storageScanFolders.removeAll { $0 == folder }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("\(folder) 스캔 목록에서 빼기")
                    }
                }
                if store.settings.storageScanFolders.isEmpty {
                    Text("스캔할 폴더가 없습니다.").foregroundStyle(.secondary)
                }
                HStack {
                    Button("폴더 추가…", action: addFolders)
                    Button("기본 폴더로 되돌리기") { store.settings.storageScanFolders = AppSettings().storageScanFolders }
                }
            } header: {
                Text("저장공간 스캔 폴더")
            } footer: {
                FootNote(String(localized: "정리 창은 여기 있는 폴더 안의 큰 항목·오래된 항목을 보여 줍니다. 항목은 휴지통으로만 옮기며, 스캔한 폴더 안쪽만 옮길 수 있습니다. 홈의 표준 폴더 자체와 민감한 위치는 목록에 보여도 옮길 수 없습니다."))
            }
        }
        .navigationTitle("시스템·저장공간")
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = home
        panel.prompt = String(localized: "추가")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let next = StorageFolders.adding(url, to: store.settings.storageScanFolders, home: home) {
                store.settings.storageScanFolders = next
            }
        }
    }
}
