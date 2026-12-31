import AchirdCore
import SwiftUI

struct PermissionsPane: View {
    let center: PermissionCenter

    var body: some View {
        SettingsForm {
            Section {
                ForEach(PermissionKind.allCases, id: \.self) { PermissionRow(kind: $0, center: center) }
            } footer: {
                FootNote(String(localized: "허용하지 않아도 앱은 그 기능만 쉽니다. 기능을 처음 켜거나 쓸 때 앱이 요청하고, 시스템이 이미 답을 기억한 권한은 \"설정 열기\"로 시스템 설정의 그 화면을 엽니다. 시스템 설정에서 바꾸고 이 창으로 돌아오면 상태를 다시 읽습니다. 화면 기록·입력 모니터링은 허용한 뒤 앱을 다시 실행해야 적용될 수 있습니다."))
            }
            Section("인터넷으로 보내는 것") {
                sent(String(localized: "날씨"), String(localized: "Open-Meteo에 위도·경도(소수 2자리)나 도시 이름을 보냅니다. 도시 검색은 \"검색\"을 누를 때만 입력한 이름을 보냅니다."))
                sent(String(localized: "앨범아트"), String(localized: "ytimg.com·googleusercontent.com·ggpht.com에서 재생 중인 곡의 그림을 받습니다. 그 호스트(Google)는 어떤 곡의 그림인지 알 수 있습니다."))
                sent(String(localized: "가사"), String(localized: "가사 표시를 켜면 lrclib.net에 곡 제목·아티스트(있으면 앨범명·길이)를 보내고, 경우에 따라 music.163.com에 곡명·가수명을, youtube.com에 Pear 곡의 영상 ID를 보냅니다."))
                sent(String(localized: "Antigravity 한도"), String(localized: "이 Mac에 설치된 Antigravity 명령(agy)을 실행하고, 그 명령이 자기 로그인으로 Google에 남은 한도를 묻습니다. 앱은 로그인 정보를 읽지 않습니다."))
                FootNote(String(localized: "앱이 직접 접속하는 곳은 날씨·앨범아트·가사뿐이며 모두 https입니다."))
            }
        }
        .onAppear { center.refresh() }
    }

    private func sent(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 권한 한 줄: 이름, 쓰는 기능, 상태, "요청" 또는 "설정 열기".
struct PermissionRow: View {
    let kind: PermissionKind
    let center: PermissionCenter
    /// 쓰임새를 이미 아는 화면에서는 이름만 보인다.
    var title: String?

    var body: some View {
        let state = center.state(kind)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title ?? kind.title)
                if title == nil { Text(kind.usedBy).font(.caption).foregroundStyle(.secondary) }
                if state != .granted, let hint = kind.switchHint { Text(hint).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text(state.label(for: kind))
                    .foregroundStyle(state == .denied || state == .needsApproval ? Color.orange : Color.secondary)
                switch PermissionPolicy.action(for: kind, state: state) {
                case .none: EmptyView()
                case .request:
                    Button("요청") { center.perform(.request, for: kind) }
                        .accessibilityLabel("\(kind.title) 권한 요청")
                case .openSettings:
                    Button("설정 열기") { center.perform(.openSettings, for: kind) }
                        .accessibilityLabel("\(kind.title) 시스템 설정 열기")
                }
            }
            .fixedSize()
        }
        .accessibilityElement(children: .contain)
    }
}
