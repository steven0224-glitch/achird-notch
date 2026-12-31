import AchirdCore
import SwiftUI

struct ShelfPane: View {
    @Bindable var store: SettingsStore
    let inbox: FolderInboxWatcher

    private static let languages: [(code: String, name: String)] = [
        ("ko-KR", String(localized: "한국어")), ("en-US", String(localized: "영어")), ("ja-JP", String(localized: "일본어")), ("zh-Hans", String(localized: "중국어 간체")), ("zh-Hant", String(localized: "중국어 번체")),
    ]
    private static let pixelChoices = [1280, 1600, 1920, 2560, 3840]
    private static let retentionChoices: [(hours: Int, name: String)] = [(1, String(localized: "1시간")), (24, String(localized: "하루")), (72, String(localized: "사흘")), (168, String(localized: "일주일"))]

    var body: some View {
        SettingsForm {
            Section {
                Toggle("캡처를 찍으면 선반에 담기", isOn: $store.settings.shelfAddsCaptures)
                if inbox.unreadable.contains(.capture) { unreadableNote(String(localized: "캡처가 저장되는 폴더")) }
                Toggle("다운로드가 끝나면 알리기", isOn: $store.settings.shelfWatchesDownloads)
                if inbox.unreadable.contains(.download) { unreadableNote(String(localized: "다운로드 폴더")) }
            } header: {
                Text("받은 파일")
            } footer: {
                FootNote(String(localized: "켜면 macOS가 그 폴더에 접근해도 되는지 한 번 묻습니다. 파일 내용은 열지 않습니다. 다운로드 알림은 접힌 노치에 6초 동안 보이고, 누르면 선반에 담습니다."))
            }

            Section {
                Toggle("선반에 복사본 보관", isOn: $store.settings.shelfKeepCopies)
                SettingsPicker(String(localized: "오래된 복사본 정리"), selection: $store.settings.shelfRetentionHours) {
                    Text("끔").tag(Int?.none)
                    ForEach(retentionChoices, id: \.hours) { Text("넣은 지 \($0.name) 뒤").tag(Int?.some($0.hours)) }
                }
            } header: {
                Text("보관")
            } footer: {
                FootNote(String(localized: "끄면 원본 경로만 기억하고, 원본이 사라지면 \"없음\"으로 보입니다. 켜면 ~/Library/Application Support/achird notch/Shelf/에 복사합니다. 정리를 켜면 정한 시간이 지난 복사본을 휴지통으로 옮깁니다(한 시간마다 확인). 원본과 경로로만 기억한 항목은 건드리지 않습니다."))
            }

            Section {
                ForEach(Self.languages, id: \.code) { language in
                    Toggle(language.name, isOn: Binding(
                        get: { store.settings.ocrLanguages.contains(language.code) },
                        set: { on in setLanguage(language.code, on: on) }))
                    // 하나는 남겨 둔다(비면 Vision 이 자동 감지로 돌아가 정확도가 떨어진다).
                    .disabled(store.settings.ocrLanguages == [language.code])
                }
                LabeledContent("화면 영역 글자 추출") {
                    HotkeyRecorder(hotkey: $store.settings.ocrHotkey, defaultValue: .ocrDefault,
                                   others: [(store.settings.pickerHotkey, String(localized: "클립보드 빠른 선택 창")), (store.settings.notchHotkey, String(localized: "노치 펼치기"))])
                }
            } header: {
                Text("글자 추출 (OCR)")
            } footer: {
                FootNote(String(localized: "화면 영역 캡처는 처음 쓸 때 화면 기록 권한을 요청합니다. 캡처 이미지는 저장하지 않습니다. PDF는 앞 \(TextRecognizer.maxPDFPages)쪽까지 읽습니다."))
            }

            Section {
                LabeledContent("JPEG·HEIC 품질") {
                    HStack {
                        SteppedSlider(value: $store.settings.mediaJPEGQuality, range: 0.3 ... 1, step: 0.05)
                            .frame(width: 200)
                            .accessibilityLabel("JPEG·HEIC 품질")
                        Text("\(Int((store.settings.mediaJPEGQuality * 100).rounded()))%").monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                }
                SettingsPicker(String(localized: "긴 변 최대 크기"), selection: $store.settings.mediaMaxPixel) {
                    ForEach(choices(Self.pixelChoices, including: store.settings.mediaMaxPixel), id: \.self) { Text(verbatim: "\($0) px").tag($0) }
                }
            } header: {
                Text("용량 줄이기 기본값")
            } footer: {
                FootNote(String(localized: "원본은 그대로 두고 \"이름-optimized\" 새 파일을 만듭니다. PNG는 무손실이라 품질 값을 쓰지 않습니다."))
            }
        }
        .navigationTitle("선반")
    }

    private func unreadableNote(_ folder: String) -> some View {
        HStack {
            Label("\(folder)를 읽지 못했습니다", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Spacer()
            Button("권한 설정 열기") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") { NSWorkspace.shared.open(url) }
            }
        }
    }

    /// `defaults` 로 고른 표에 없는 값도 고를 수 있게 남긴다(0 이하는 끔과 같아 넣지 않는다).
    private var retentionChoices: [(hours: Int, name: String)] {
        guard let current = store.settings.shelfRetentionHours, current > 0,
              !Self.retentionChoices.contains(where: { $0.hours == current }) else { return Self.retentionChoices }
        return (Self.retentionChoices + [(current, String(localized: "\(current)시간"))]).sorted { $0.hours < $1.hours }
    }

    /// 목록 순서를 `languages` 표 순서로 고정해 우선순위가 켠 순서에 흔들리지 않게 한다.
    private func setLanguage(_ code: String, on: Bool) {
        var selected = Set(store.settings.ocrLanguages)
        if on { selected.insert(code) } else { selected.remove(code) }
        let known = Self.languages.map(\.code).filter(selected.contains)
        let unknown = store.settings.ocrLanguages.filter { code2 in !Self.languages.contains { $0.code == code2 } && selected.contains(code2) }
        store.settings.ocrLanguages = known + unknown
    }
}
