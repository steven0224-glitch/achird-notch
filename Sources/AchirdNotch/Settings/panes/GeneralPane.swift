import AchirdCore
import SwiftUI

struct GeneralPane: View {
    @Bindable var store: SettingsStore
    let launch: LaunchAtLoginController
    let permissions: PermissionCenter
    let showFaceTest: () -> Void

    var body: some View {
        SettingsForm {
            Section("노치 펼치기") {
                SettingsPicker(String(localized: "펼치는 방법"), selection: $store.settings.expandTrigger) {
                    Text("마우스 올림").tag(ExpandTrigger.hover)
                    Text("클릭").tag(ExpandTrigger.click)
                }
                .pickerStyle(.segmented)
                FootNote(String(localized: "클릭을 고르면 노치를 눌러야 펼쳐지고, 바깥을 누르거나 Esc로 접습니다."))
                LabeledContent("올림 지연") {
                    HStack {
                        SteppedSlider(value: $store.settings.hoverDelay, range: 0 ... 1, step: 0.05)
                            .frame(width: 200)
                            .accessibilityLabel("올림 지연")
                        Text(String(format: String(localized: "%.2f초"), store.settings.hoverDelay)).monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                }
                .disabled(store.settings.expandTrigger != .hover)
                Toggle("마지막으로 본 탭으로 열기", isOn: $store.settings.reopensLastPage)
                FootNote(String(localized: "노치를 다시 펼치면 접기 전에 보던 탭이 나옵니다. 끄면 재생 중인 음악처럼 지금 하는 일에 맞는 탭으로 엽니다. 알림이 떠 있을 때는 그 알림의 탭이 먼저입니다."))
                LabeledContent("단축키") {
                    HotkeyRecorder(hotkey: $store.settings.notchHotkey, defaultValue: .notchDefault,
                                   others: [(store.settings.pickerHotkey, String(localized: "클립보드 빠른 선택 창")), (store.settings.ocrHotkey, String(localized: "화면 영역 글자 추출"))])
                }
                FootNote(String(localized: "어느 앱에서나 노치를 펼치고 접습니다. 펼친 동안 ←와 →로 페이지를 넘기고 Esc로 접습니다. Claude Code·Antigravity·Codex 승인은 마우스로만 답합니다."))
                Toggle("트랙패드 햅틱", isOn: $store.settings.hapticsEnabled)
                FootNote(String(localized: "노치가 펼쳐질 때, 페이지를 넘길 때, 파일을 끌어 오거나 놓을 때 트랙패드가 한 번 톡 칩니다. 마우스로는 느껴지지 않습니다."))
            }
            Section("시작") {
                Toggle("로그인 시 자동 실행", isOn: Binding(
                    get: { launch.isOn },
                    set: { on in
                        launch.setEnabled(on)
                        store.settings.launchAtLogin = launch.isOn
                    }))
                // 승인 대기 안내는 아래 줄이 대신한다(같은 문구를 두 번 보이지 않는다).
                if let message = launch.message, message.isError || launch.status != .requiresApproval {
                    Text(message.text).font(.caption).foregroundStyle(message.isError ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if launch.status == .requiresApproval {
                    LabeledContent {
                        Button("로그인 항목 열기") { permissions.perform(.openSettings, for: .loginItem) }
                    } label: {
                        Text("시스템 설정에서 승인 필요").foregroundStyle(.orange)
                        Text("시스템 설정 > 일반 > 로그인 항목에서 achird notch를 허용해야 켜집니다.")
                    }
                }
                FootNote(String(localized: "macOS 로그인 항목에 등록하거나 해제합니다. 시스템 설정 > 일반 > 로그인 항목에서도 직접 바꿀 수 있습니다."))
            }
            Section("화면") {
                if #available(macOS 26, *) {
                    SettingsPicker(String(localized: "펼친 노치 바탕"), selection: $store.settings.notchMaterial) {
                        Text("유리").tag(NotchMaterial.glass)
                        Text("검정").tag(NotchMaterial.black)
                    }
                    .pickerStyle(.segmented)
                    FootNote(String(localized: "유리를 고르면 노치 바로 아래부터 뒤 화면이 비칩니다. 접힌 노치는 늘 검정입니다. macOS 손쉬운 사용에서 투명도 줄이기·대비 증가·동작 줄이기를 켜면 검정으로 그립니다."))
                }
                SettingsPicker(String(localized: "표시할 화면"), selection: $store.settings.displayPreference) {
                    Text("내장 디스플레이").tag(DisplayPreference.builtIn)
                    Text("메뉴바가 있는 화면").tag(DisplayPreference.main)
                }
                Toggle("메뉴바에 아이콘 표시", isOn: $store.settings.menuBarIconVisible)
                FootNote(String(localized: "메뉴바에서 빼도 노치를 오른쪽 클릭하면 같은 메뉴가 나옵니다. 노치까지 숨겼으면 앱을 다시 열어 노치를 돌아오게 하세요."))
                Toggle("노치 숨기기", isOn: $store.settings.presentationMode)
                FootNote(String(localized: "발표처럼 화면을 보여 줄 때 켭니다. 켠 동안에는 Claude Code·Antigravity·Codex 요청이 와도 나타나지 않고 타이머 소리도 내지 않습니다. 메뉴바에서 다시 보이게 하거나 앱을 다시 열면 돌아옵니다."))
                Toggle("화면 공유·녹화에서 숨기기", isOn: $store.settings.hideFromCapture)
                FootNote(String(localized: "켜면 노치와 클립보드 선택 창을 화면 공유·화면 녹화·스크린샷에서 뺍니다. 선반 미리보기(Quick Look) 창은 빠지지 않습니다. macOS 버전이나 캡처 방식에 따라 찍힐 수 있습니다."))
            }
            Section("카메라") {
                Button("내 얼굴 인식 테스트…", action: showFaceTest)
                    .disabled(store.settings.presentationMode)
                FootNote(String(localized: "등록한 얼굴을 이 Mac에서 비교합니다. 노치를 숨긴 동안에는 사용할 수 없습니다."))
            }
            Section("다른 노치 앱") {
                Toggle("Sapphire·boringNotch가 실행 중이면 알림", isOn: $store.settings.warnOtherNotchApps)
                FootNote(String(localized: "메뉴바 아이콘에 점이 붙고 노치에도 잠깐 알립니다. 다른 앱을 대신 종료하지는 않습니다."))
            }
        }
    }
}
