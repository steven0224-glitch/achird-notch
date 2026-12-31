import AchirdCore
import SwiftUI

struct WeatherPane: View {
    @Bindable var store: SettingsStore
    let permissions: PermissionCenter
    @State private var query = ""
    @State private var searching = false
    @State private var outcome: CitySearchOutcome?

    private static let refreshChoices = [15, 30, 60, 120]

    var body: some View {
        SettingsForm {
            Section {
                SettingsPicker(String(localized: "위치 방식"), selection: $store.settings.weatherLocationMode) {
                    Text("현재 위치").tag(LocationMode.current)
                    Text("도시").tag(LocationMode.city)
                    Text("현재 위치, 안 되면 도시").tag(LocationMode.currentThenCity)
                }
                if store.settings.weatherLocationMode != .city {
                    PermissionRow(kind: .location, center: permissions, title: String(localized: "위치 권한"))
                    if permissions.state(.location) == .denied {
                        Text(store.settings.weatherLocationMode == .current
                            ? "위치 권한이 없어 날씨를 표시하지 않습니다. 도시를 쓰려면 위치 방식을 바꾸세요."
                            : store.settings.weatherCity == nil
                                ? "위치 권한이 없고 고른 도시도 없어 날씨를 표시하지 않습니다. 아래에서 도시를 고르세요."
                                : "위치 권한이 없어 고른 도시의 날씨를 표시합니다.")
                            .font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } header: {
                Text("위치")
            } footer: {
                FootNote(String(localized: "현재 위치는 처음 쓸 때 위치 권한을 묻습니다. 도시만 고르면 위치를 묻지 않습니다."))
            }

            Section("도시") {
                LabeledContent("선택한 도시") {
                    Text(store.settings.weatherCity?.name ?? String(localized: "없음")).foregroundStyle(.secondary)
                }
                HStack {
                    TextField("도시 이름", text: $query, prompt: Text("도시 이름 (예: Seoul, 부산)"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(search)
                    Button("검색", action: search).disabled(searching || query.trimmingCharacters(in: .whitespaces).count < 2)
                    if searching { ProgressView().controlSize(.small) }
                }
                resultRows
                if store.settings.weatherLocationMode == .current {
                    FootNote(String(localized: "위치 방식이 \"현재 위치\"라 도시는 쓰이지 않습니다."))
                }
            }

            Section("표시") {
                SettingsPicker(String(localized: "단위"), selection: $store.settings.temperatureUnit) {
                    Text("°C").tag(TemperatureUnit.celsius)
                    Text("°F").tag(TemperatureUnit.fahrenheit)
                }
                .pickerStyle(.segmented)
                SettingsPicker(String(localized: "갱신 주기"), selection: $store.settings.weatherRefreshMinutes) {
                    ForEach(choices(Self.refreshChoices, including: store.settings.weatherRefreshMinutes), id: \.self) {
                        Text($0 < 60 ? "\($0)분" : "\($0 / 60)시간").tag($0)
                    }
                }
                Toggle("곧 비·눈이 오면 알림", isOn: $store.settings.weatherWetNotice)
                FootNote(String(localized: "한 시간 안에 비나 눈이 시작될 것 같으면 접힌 노치에 \"30분 뒤 비\"처럼 잠깐 보입니다. 날씨를 갱신할 때 함께 확인하고, 한 번 알리면 세 시간 동안 다시 알리지 않습니다."))
            }
        }
        .navigationTitle("날씨")
    }

    @ViewBuilder private var resultRows: some View {
        switch outcome {
        case .results(let results)?:
            ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                Button {
                    store.settings.weatherCity = result.city
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(result.city.name)
                            if !result.region.isEmpty { Text(result.region).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if result.city == store.settings.weatherCity { Image(systemName: "checkmark") }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(result.city.name) \(result.region) 선택")
            }
        case .noMatch(let hint)?:
            Text("검색 결과가 없습니다. \(hint)").font(.caption).foregroundStyle(.orange)
        case .tooShort?:
            Text("두 글자 이상 입력하세요.").font(.caption).foregroundStyle(.secondary)
        case .failed?:
            Text("도시 검색에 실패했습니다. 인터넷 연결을 확인하세요.").font(.caption).foregroundStyle(.red)
        case nil:
            EmptyView()
        }
    }

    private func search() {
        guard !searching else { return }
        searching = true
        outcome = nil
        let text = query
        Task {
            let result = await searchCities(text, language: AppLanguage.isKorean ? "ko" : "en", fetch: WeatherService.liveFetch)
            outcome = result
            searching = false
        }
    }
}
