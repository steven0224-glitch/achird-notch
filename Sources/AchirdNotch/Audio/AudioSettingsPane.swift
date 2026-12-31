import AchirdCore
import SwiftUI

/// 출력 장치, 재생 중이거나 저장한 앱의 볼륨, 장치별 EQ와 공간 효과를 조절한다.
/// 슬라이더는 `store.settings` 에 바로 묶고(엔진이 설정 변화를 보고 다시 계획한다), 앱 볼륨만 `AudioCenter` 의 초안·묶음 저장을 거친다
/// (설계 §5.11: 250 ms 묶어 저장은 앱 볼륨만. EQ·공간 효과 슬라이더는 틱마다 저장하지만 값은 맞고 비용만 든다).
struct AudioSettingsPane: View {
    @Bindable var store: SettingsStore
    let center: AudioCenter
    let permissions: PermissionCenter
    /// nil 이면 지금 기본 출력.
    @State private var pickedDeviceUID: String?
    /// 볼륨 슬라이더를 끄는 중인 앱. 100%로 저장돼도 놓을 때까지 줄을 남긴다.
    @State private var heldVolumeApp: String?

    var body: some View {
        SettingsForm {
            audioSection
            Group {
                appVolumeSection
                eqSection
                spatialSection
            }
            .disabled(!store.settings.audioEnabled) // 꺼져 있으면 값만 바뀌고 소리는 그대로다.
        }
        .navigationTitle("오디오")
        .onAppear { permissions.refresh() }
    }

    // MARK: 오디오

    @ViewBuilder private var audioSection: some View {
        let state = permissions.state(.systemAudio)
        Section {
            let current = OutputDevices.defaultDevice(in: center.devices)
            SettingsPicker(String(localized: "소리 출력"), selection: Binding(get: { current?.id ?? "" }, set: { uid in
                guard let device = center.devices.first(where: { $0.id == uid }) else { return }
                Task { await center.selectOutput(device) }
            })) {
                if current == nil { Text("출력 장치 없음").tag("") }
                ForEach(center.devices) { device in
                    Label(device.name, systemImage: device.transport.symbol).tag(device.id)
                }
            }
            .disabled(center.devices.isEmpty)
            Toggle("오디오 효과 켜기", isOn: Binding(get: { store.settings.audioEnabled }, set: { on in
                Task {
                    if on { await center.enableAudio() } else { await center.disableAudio() }
                    permissions.refresh()
                }
            }))
            LabeledContent("시스템 오디오 녹음 권한") {
                HStack(spacing: 8) {
                    Text(state.label(for: .systemAudio))
                        .foregroundStyle(state == .denied ? Color.orange : Color.secondary)
                    // 켜기가 부른 시험도 `center.probing` 이라 그 시험이 권한 창을 기다리는 동안 두 번째 시험을 띄우지 않는다.
                    Button(center.probing ? "확인 중…" : state == .notDetermined ? "요청" : "다시 확인") {
                        Task {
                            await center.runProbe()
                            permissions.refresh()
                        }
                    }
                    .disabled(center.probing)
                    if state == .denied {
                        Button("설정 열기") { permissions.perform(.openSettings, for: .systemAudio) }
                            .accessibilityLabel("시스템 오디오 녹음 시스템 설정 열기")
                    }
                }
            }
            if let current, !current.supportsEffects {
                Text("이 출력 장치에서는 앱 볼륨·EQ·공간 효과를 사용할 수 없습니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if center.sapphireRunning {
                Label("Sapphire가 실행 중이어서 소리가 겹칠 수 있습니다.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text("오디오")
        } footer: {
            FootNote(String(localized: "켜면 볼륨을 바꾸거나 음소거한 앱, 또는 EQ·공간 효과가 적용되는 앱의 소리만 이 앱을 거쳐 나갑니다. \"다시 확인\"은 짧은 시험으로 권한을 다시 읽습니다."))
        }
    }

    // MARK: EQ

    /// 효과를 넣을 수 있는 장치만(집합·가상 장치는 전환만 된다).
    private var eqDevices: [OutputDevice] { center.devices.filter(\.supportsEffects) }

    private var eqDeviceUID: String? {
        let devices = eqDevices
        if let picked = pickedDeviceUID, devices.contains(where: { $0.id == picked }) { return picked }
        return (OutputDevices.defaultDevice(in: devices) ?? devices.first)?.id
    }

    private func eqBinding(_ uid: String) -> Binding<DeviceEQ> {
        Binding(get: { store.settings.eq(forDevice: uid) }, set: { store.settings.eqByDevice[uid] = $0 })
    }

    @ViewBuilder private var eqSection: some View {
        Section {
            if let uid = eqDeviceUID {
                let eq = eqBinding(uid)
                SettingsPicker(String(localized: "EQ 편집 장치"), selection: Binding(get: { uid }, set: { pickedDeviceUID = $0 })) {
                    ForEach(eqDevices) { device in
                        Text(device.isDefault ? String(localized: "\(device.name) (지금 출력)") : device.name).tag(device.id)
                    }
                }
                Toggle("EQ 켜기", isOn: eq.enabled)
                HStack {
                    Picker("프리셋", selection: Binding(get: { eq.wrappedValue.preset }, set: { eq.wrappedValue.choose($0) })) {
                        ForEach(EQPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Button("평탄하게") { eq.wrappedValue.choose(.flat) }
                        .disabled(eq.wrappedValue.gains.allSatisfy { $0 == 0 })
                }
                AudioEQCurve(gains: eq.wrappedValue.gains, enabled: eq.wrappedValue.enabled)
                    .frame(height: 35)
                    .accessibilityLabel("EQ 곡선")
                    .accessibilityValue(eq.wrappedValue.enabled ? eq.wrappedValue.preset.title : String(localized: "\(eq.wrappedValue.preset.title), 꺼짐"))
                DisclosureGroup("31밴드 편집") {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 2) {
                            ForEach(0..<AudioEQ.bandCount, id: \.self) { band in
                                bandSlider(band, eq: eq)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            } else {
                Text("효과를 넣을 수 있는 출력 장치가 없습니다.").foregroundStyle(.secondary)
            }
        } header: {
            Text("EQ")
        } footer: {
            FootNote(String(localized: "출력 장치마다 따로 저장합니다. 31개 밴드, ±15 dB. 집합·가상 장치는 목록에 없습니다."))
        }
    }

    private func bandSlider(_ band: Int, eq: Binding<DeviceEQ>) -> some View {
        let label = AudioEQ.label(for: AudioEQ.frequencies[band])
        let gain = Binding(get: { eq.wrappedValue.gains[band] }, set: { eq.wrappedValue.setGain($0, band: band) })
        return VStack(spacing: 4) {
            Text(String(format: "%+.1f", gain.wrappedValue)).font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary)
                .accessibilityHidden(true)
            // 세로 슬라이더: 가로 슬라이더를 돌리고 돌린 뒤의 크기로 틀을 잡는다.
            SteppedSlider(value: gain, range: AudioEQ.gainRange, step: 0.5)
                .controlSize(.mini)
                .frame(width: 140)
                .rotationEffect(.degrees(-90))
                .frame(width: 22, height: 140)
                .accessibilityLabel("\(label) 헤르츠")
                .accessibilityValue(String(format: String(localized: "%.1f 데시벨"), gain.wrappedValue))
            Text(label).font(.system(size: 9)).monospacedDigit()
                .accessibilityHidden(true)
        }
        .frame(width: 26)
    }

    // MARK: 공간 효과

    @ViewBuilder private var spatialSection: some View {
        let mode = store.settings.spatialMode
        Section {
            SettingsPicker(String(localized: "효과"), selection: $store.settings.spatialMode) {
                ForEach(SpatialMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            valueSlider(String(localized: "8D 회전 속도"), value: $store.settings.eightD.rotationSpeed, in: EightDSettings.speedRange, format: "%.2f Hz")
                .disabled(mode != .eightD)
            valueSlider(String(localized: "8D 세기"), value: $store.settings.eightD.intensity, in: 0...1, format: "%.2f")
                .disabled(mode != .eightD)
            valueSlider(String(localized: "서라운드 넓이"), value: $store.settings.surround.width, in: SurroundSettings.widthRange, format: "%.2f")
                .disabled(mode != .surround)
        } header: {
            Text("공간 효과")
        } footer: {
            FootNote(String(localized: "스피커 두 개로 만드는 가상 효과입니다."))
        }
    }

    private func valueSlider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, format: String) -> some View {
        let formatted = String(format: format, value.wrappedValue)
        return LabeledContent(title) {
            HStack {
                Slider(value: value, in: range)
                    .frame(width: 200)
                    .accessibilityLabel(title)
                    .accessibilityValue(formatted)
                Text(formatted).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: 앱 볼륨

    @ViewBuilder private var appVolumeSection: some View {
        let adjusted = store.settings.adjustedApps
        let apps = center.apps
        let live = apps.map(\.id)
        let liveIDs = Set(live)
        let saved = AudioVolume.settingsRows(adjusted: adjusted, holding: heldVolumeApp)
        let rows = live + saved.filter { !liveIDs.contains($0) }
        Section {
            ForEach(rows, id: \.self) { owner in
                let app = apps.first { $0.id == owner }
                AppVolumeRow(owner: owner,
                             name: app?.name ?? owner,
                             playing: app?.isRunningOutput ?? false,
                             muted: store.settings.mutedApps.contains(owner),
                             adjusted: adjusted.contains(owner),
                             bypassed: center.isBypassed(owner),
                             center: center,
                             held: $heldVolumeApp)
            }
            if rows.isEmpty {
                Text("소리를 재생하는 앱이 여기에 표시됩니다.").foregroundStyle(.secondary)
            } else if !adjusted.isEmpty {
                Button("모두 초기화") { adjusted.forEach(center.reset) }
            }
        } header: {
            Text("앱 볼륨")
        } footer: {
            FootNote(String(localized: "100%는 원래 음량입니다. 앱마다 최대 200%까지 높일 수 있습니다."))
        }
    }
}

/// 앱 볼륨 한 줄. 초안(`AudioCenter.pendingVolumes`)은 관찰되지 않으므로 끄는 동안의 값은 `@State` 로 그린다.
private struct AppVolumeRow: View {
    let owner: String
    let name: String
    let playing: Bool
    let muted: Bool
    let adjusted: Bool
    /// 값은 저장돼 있지만 지금은 원래 소리로 나간다.
    let bypassed: Bool
    let center: AudioCenter
    @Binding var held: String?
    /// 끄는 동안만 값이 있다. 놓으면 nil 로 돌아가 `center.volume` 을 다시 읽는다.
    @State private var dragValue: Double?

    var body: some View {
        // 키보드·VoiceOver 조정은 편집 시작을 알리지 않을 수 있다. 그때는 다시 그려진 김에 초안을 읽는다.
        let value = dragValue.flatMap { held == owner ? $0 : nil } ?? center.volume(owner)
        LabeledContent {
            HStack(spacing: 8) {
                Slider(value: Binding(get: { value }, set: { v in
                    let snapped = AudioVolume.snapped(v)
                    dragValue = snapped
                    center.setVolume(snapped, for: owner)
                }), in: AudioVolume.range) { editing in
                    if editing {
                        held = owner
                    } else {
                        center.flushPendingSettings()
                        dragValue = nil
                        if held == owner { held = nil }
                    }
                }
                .frame(minWidth: 64, idealWidth: 135, maxWidth: 150)
                .accessibilityLabel("\(name) 볼륨")
                .accessibilityValue("\(Int((value * 100).rounded()))%")
                Text("\(Int((value * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
                    .accessibilityHidden(true)
                Button {
                    center.setMuted(!muted, for: owner)
                    center.flushPendingSettings()
                } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2")
                        .foregroundStyle(muted ? Color.orange : Color.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(muted ? "음소거 해제" : "음소거")
                .accessibilityLabel(muted ? "\(name) 음소거 해제" : "\(name) 음소거")
                .accessibilityValue(muted ? "음소거됨" : "켜짐")
                Button("초기화") { center.reset(owner) }
                    .disabled(!adjusted)
                    .accessibilityLabel("\(name) 볼륨 초기화")
            }
        } label: {
            HStack(spacing: 6) {
                AudioAppIcon(ownerID: owner).frame(width: 18, height: 18).accessibilityHidden(true)
                Text(name).lineLimit(1).truncationMode(.tail).help(name)
                if playing {
                    Image(systemName: "waveform").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("재생 중")
                }
                if adjusted, bypassed {
                    Text("적용 안 됨").font(.caption).foregroundStyle(.orange).fixedSize()
                        .help("이 앱의 소리를 거치지 못해 원래 음량으로 나갑니다.")
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
