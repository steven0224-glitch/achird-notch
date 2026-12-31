import AchirdCore
import SwiftUI

struct MusicPane: View {
    @Bindable var store: SettingsStore
    let coordinator: MusicCoordinator

    var body: some View {
        let rows = musicSourceRows(from: store.settings.musicSourceOrder)
        SettingsForm {
            Section {
                ReorderableToggleRows(
                    rows: rows.map { ReorderRow(id: $0.kind.rawValue, title: $0.kind.title, detail: nil, isOn: $0.isEnabled) },
                    onToggle: { id, on in
                        guard let kind = MusicSourceKind(rawValue: id) else { return }
                        var next = rows
                        if let i = next.firstIndex(where: { $0.kind == kind }) { next[i].isEnabled = on }
                        store.settings.musicSourceOrder = musicSourceOrder(from: next)
                    },
                    onMove: { from, to in
                        var next = rows
                        next.move(fromOffsets: from, toOffset: to)
                        store.settings.musicSourceOrder = musicSourceOrder(from: next)
                    })
            } header: {
                Text("출처 우선순위")
            } footer: {
                FootNote(String(localized: "재생 중인 출처가 있으면 그것을, 둘 다 재생 중이거나 아니면 위에 있는 것을 보입니다. 꺼 둔 출처는 읽지 않습니다."))
            }

            Section {
                ForEach(MusicApps.known.filter { MusicPlayers.icon($0.id) != nil }) { app in
                    appRow(app.id, icon: Image(nsImage: MusicPlayers.icon(app.id) ?? NSImage()), title: Text(verbatim: app.name))
                }
                appRow(MusicApps.other, icon: Image(systemName: "globe"), title: Text("브라우저와 그 밖의 앱"))
            } header: {
                Text("재생을 보일 앱")
            } footer: {
                FootNote(String(localized: "이 Mac에 있는 앱입니다. 끈 앱에서 재생하는 것은 노치에 나오지 않습니다. 설치하면 여기에 추가되는 앱: \(missingApps)"))
            }
            .disabled(!store.settings.musicSourceOrder.contains(.nowPlaying))

            Section {
                Toggle("앨범아트 글로우", isOn: $store.settings.musicArtworkGlow)
            } header: {
                Text("앨범아트")
            } footer: {
                FootNote(String(localized: "노치를 펼치면 재생 중인 앨범아트 뒤에 같은 그림의 빛이 번집니다. 빛이 깜빡이거나 투명하게 보이면 끄세요."))
            }

            Section {
                Toggle("재생에 맞춰 가사 표시", isOn: $store.settings.musicLyricsEnabled)
            } header: {
                Text("가사")
            } footer: {
                FootNote(String(localized: "LRCLIB에서 가사를 찾고, 한글 원문이나 시간표가 필요하면 NetEase Cloud Music에서도 찾습니다. Pear 곡은 YouTube의 영문 곡명으로도 확인합니다. 두 곳에서 찾지 못하면 \(PermissionKind.accessibility.title) 권한이 있을 때 Pear에 열려 있는 가사 탭을 읽습니다. 브라우저의 음악은 ‘이 곡 가사 찾기’를 눌러 조회합니다."))
            }

            Section("Pear (YouTube Music)") {
                LabeledContent("상태") {
                    Label(coordinator.pearSummary.label, systemImage: "circle.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(statusColor)
                        .accessibilityLabel("Pear 상태: \(coordinator.pearSummary.label)")
                }
                LabeledContent("자세히") { Text(coordinator.pearState).foregroundStyle(.secondary) }
                LabeledContent("인증 토큰") { Text(coordinator.pearHasToken ? "저장됨" : "없음").foregroundStyle(.secondary) }
                VStack(alignment: .leading, spacing: 6) {
                    Button("다시 승인") { coordinator.reauthorize() }
                        .disabled(!store.settings.musicSourceOrder.contains(.pear))
                    FootNote(String(localized: "Pear 앱에 승인 창이 뜹니다. 거절했거나 응답이 없었다면 이 버튼으로 다시 요청하세요. Pear의 api-server 플러그인이 켜져 있어야 합니다."))
                }
            }

            Section("시스템 Now Playing") {
                LabeledContent("상태") { Text(coordinator.systemState).foregroundStyle(.secondary) }
            }
        }
    }

    private var missingApps: String {
        MusicApps.known.filter { $0.isMusic && MusicPlayers.icon($0.id) == nil }.map(\.name).joined(separator: ", ")
    }

    private func appRow(_ id: String, icon: Image, title: Text) -> some View {
        Toggle(isOn: Binding { !store.settings.mutedMusicApps.contains(id) } set: { on in
            if on { store.settings.mutedMusicApps.remove(id) } else { store.settings.mutedMusicApps.insert(id) }
        }) {
            Label { title } icon: { icon.resizable().scaledToFit().frame(width: 20, height: 20).foregroundStyle(.secondary) }
        }
    }

    private var statusColor: Color {
        switch coordinator.pearSummary {
        case .connected: .green
        case .needsApproval: .orange
        case .off: .secondary
        case .error: .red
        }
    }
}
