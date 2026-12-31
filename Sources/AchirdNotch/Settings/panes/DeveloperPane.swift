import AchirdCore
import AppKit
import SwiftUI

/// 실험 장치(스펙 §8): 음악 출처 상태, 센서 원시 값, 이벤트 로그. 값은 읽기만 하고 클립보드·파일 내용은 보이지 않는다.
struct DeveloperPane: View {
    @Bindable var store: SettingsStore
    let services: Services
    @State private var lines: [String] = []
    @State private var autoScroll = true
    @State private var measuring = false
    /// 권한 시험 기록은 UserDefaults 에만 있어 관찰되지 않으므로 로그와 같은 1초 주기로 다시 읽는다.
    @State private var probeSummary = "—"

    var body: some View {
        SettingsForm {
            musicSection
            claudeSection
            systemSection
            audioSection
            logSection
            Section {
                Toggle("창 윤곽선 표시", isOn: $store.settings.showWindowOutline)
            } header: {
                Text("화면")
            } footer: {
                FootNote(String(localized: "노치 창이 차지하는 영역을 빨간 선으로 보입니다. 다른 노치 앱과 겹치는지 볼 때 씁니다."))
            }
        }
        .navigationTitle("개발자")
        .task {
            while !Task.isCancelled {
                let latest = services.eventLog.recentLines
                if latest != lines { lines = latest }
                let probe = Self.probeSummary(SystemAudioPermissionStore())
                if probe != probeSummary { probeSummary = probe }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: 음악

    @ViewBuilder private var musicSection: some View {
        let music = services.musicCoordinator
        Section("음악") {
            LabeledContent("지금 출처") { Text(Self.sourceName(music.current?.source)).foregroundStyle(.secondary) }
            LabeledContent("Pear 마지막 갱신") { Text(Self.time(music.pearUpdatedAt)).monospacedDigit().foregroundStyle(.secondary) }
            LabeledContent("Now Playing 마지막 갱신") { Text(Self.time(music.systemUpdatedAt)).monospacedDigit().foregroundStyle(.secondary) }
            LabeledContent("곡 변경 → 노치 반영 지연") {
                Text(music.reflectLatencyMs.map { String(format: "%.0f ms", $0) } ?? "—").monospacedDigit().foregroundStyle(.secondary)
            }
            LabeledContent("Now Playing 사용 가능") {
                Text(music.systemSourceAvailable ? "예" : "아니요").foregroundStyle(.secondary)
            }
            LabeledContent("Now Playing 상태") { Text(music.systemState).foregroundStyle(.secondary) }
            LabeledContent("Pear 상태") { Text(music.pearState).foregroundStyle(.secondary) }
            LabeledContent("Pear 경과 시간 멈춤") { Text(music.isStalled ? "예" : "아니요").foregroundStyle(.secondary) }
        }
    }

    // MARK: Claude

    @ViewBuilder private var claudeSection: some View {
        let claude = services.claude
        let stats = claude.stats
        Section {
            LabeledContent("받은 이벤트") {
                Text("훅 \(stats.hookEvents) · mod \(stats.modEvents) · 파일 다시 읽기 \(stats.fileEvents)").monospacedDigit().foregroundStyle(.secondary)
            }
            LabeledContent("요청이 화면에 뜨기까지 (중앙값)") {
                Text(stats.medianCardLatencyMs.map { "\($0) ms (최근 \(stats.cardLatenciesMs.count)건)" } ?? "—")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            LabeledContent("요청 처리 결과") {
                Text("노치 허용 \(stats.notchAllow) · 거절 \(stats.notchDeny) · 질문 답 \(stats.answered) · 다른 곳에서 답함 \(stats.elsewhere) · 시간 초과 \(stats.timeout)")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            LabeledContent("지금") {
                Text("세션 \(claude.rows.count) · 대기 요청 \(claude.pending.count)").monospacedDigit().foregroundStyle(.secondary)
            }
            ForEach(AgentBrand.allCases, id: \.self) { brand in
                let g = services.agent(brand)
                LabeledContent("\(brand.name) 연동") {
                    Text("훅 \(g.hookEventCount) · DB 읽기 \(g.dbRefreshCount) · 세션 \(g.rows.count) · 대기 \(g.pending.count)")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("AI 연동")
        } footer: {
            FootNote(String(localized: "횟수와 지연만 셉니다. \"다른 곳에서 답함\"에는 세션이 끝났거나 훅 연결이 끊긴 요청, 노치 페이지를 숨겨 닫힌 요청도 들어갑니다."))
        }
    }

    // MARK: 시스템

    @ViewBuilder private var systemSection: some View {
        let snapshot = services.systemMonitor.snapshot
        Section {
            HStack {
                Button(measuring ? "측정 중…" : "지금 한 번 측정") {
                    measuring = true
                    Task {
                        _ = await services.systemMonitor.sampleOnce()
                        measuring = false
                    }
                }
                .disabled(measuring)
                Spacer()
                if let snapshot {
                    Text("측정 1회 \(String(format: "%.0f ms", snapshot.sampleDuration * 1000))").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let snapshot {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(snapshot.rawTemperatures.enumerated()), id: \.offset) { _, reading in
                            let status = temperatureRowStatus(reading)
                            HStack {
                                Text(reading.name)
                                Spacer()
                                Text(String(format: "%.1f °C", reading.celsius)).monospacedDigit()
                                Text(Self.label(status)).frame(width: 52, alignment: .trailing)
                            }
                            .foregroundStyle(status == .invalid ? Color.secondary.opacity(0.55) : Color.primary)
                            .accessibilityElement(children: .combine)
                        }
                        if snapshot.rawTemperatures.isEmpty { Text("센서 값이 없습니다.").foregroundStyle(.secondary) }
                    }
                    .font(.system(size: 11, design: .monospaced))
                }
                .frame(height: 170)
            } else {
                Text("아직 측정하지 않았습니다. \"지금 한 번 측정\"을 누르거나 시스템 상태 위젯을 펼쳐 보세요.").foregroundStyle(.secondary)
            }
        } header: {
            Text("시스템 센서")
        } footer: {
            FootNote(String(localized: "센서별 원시 온도 값입니다. 회색은 범위(5 ~ 130 °C) 밖의 무효 값이고, \"집계\"는 CPU 온도 평균·최대에 들어간 값입니다."))
        }
    }

    // MARK: 오디오

    @ViewBuilder private var audioSection: some View {
        let audio = services.audioEngine.center
        Section {
            if audio.sessions.isEmpty {
                Text("실행 중인 오디오 tap이 없습니다.").foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                        GridRow {
                            ForEach([String(localized: "앱"), String(localized: "장치 UID"), "Hz", String(localized: "형식"), String(localized: "호출/초"), String(localized: "최대 µs"), String(localized: "감시"), String(localized: "지연 ms")], id: \.self) {
                                Text($0).foregroundStyle(.secondary)
                            }
                        }
                        ForEach(audio.sessions) { row in
                            GridRow {
                                Text(row.id.ownerID)
                                Text(row.id.deviceUID)
                                Text(String(format: "%.0f", row.sampleRate))
                                Text(row.format)
                                Text("\(row.callsPerSecond)")
                                Text(String(format: "%.0f", row.maxRenderMicros))
                                Text(row.watchdog)
                                Text(String(format: "%.1f", AudioLatency.estimateMs(deviceFrames: row.latencyFrames, sampleRate: row.sampleRate)))
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                }
            }
            LabeledContent("보류") {
                let held = audio.holds.held.sorted { $0.key < $1.key }
                Text(held.isEmpty ? String(localized: "없음") : held.map { "\($0.key) (\(Self.label($0.value)))" }.joined(separator: "\n"))
                    .multilineTextAlignment(.trailing).foregroundStyle(.secondary)
            }
            LabeledContent("상한(\(AudioPlanner.maxTaps)개)으로 잘림") {
                Text(audio.plan.truncated.isEmpty ? String(localized: "없음") : audio.plan.truncated.joined(separator: "\n"))
                    .multilineTextAlignment(.trailing).foregroundStyle(.secondary)
            }
            LabeledContent("권한 시험") { Text(probeSummary).monospacedDigit().foregroundStyle(.secondary) }
        } header: {
            Text("오디오")
        } footer: {
            FootNote(String(localized: "지연은 집합 장치의 버퍼·지연·안전 여유와 리미터 2 ms를 더한 추정값입니다. 소리 데이터·볼륨·EQ 값은 보이지 않습니다."))
        }
    }

    // MARK: 이벤트 로그

    @ViewBuilder private var logSection: some View {
        Section {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            Text(line).id(index)
                        }
                        if lines.isEmpty { Text("아직 기록이 없습니다.").foregroundStyle(.secondary) }
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .frame(height: 240)
                .onChange(of: lines) {
                    if autoScroll, !lines.isEmpty { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
                }
            }
            HStack {
                Toggle("자동 스크롤", isOn: $autoScroll)
                Spacer()
                Text("\(lines.count)줄").foregroundStyle(.secondary).monospacedDigit()
                Button("로그 폴더 열기") { NSWorkspace.shared.open(EventLog.defaultDirectory) }
            }
        } header: {
            Text("이벤트 로그 (최근 500줄)")
        } footer: {
            FootNote(String(localized: "이 Mac 안의 ~/Library/Logs/achird notch/ 에만 남고 7일이 지나면 지웁니다. 클립보드·파일 내용은 기록하지 않고 종류와 길이만 남깁니다."))
        }
    }

    // MARK: 표시

    private static func sourceName(_ source: MusicSourceKind?) -> String {
        switch source {
        case .pear?: "Pear"
        case .nowPlaying?: String(localized: "시스템 Now Playing")
        case nil: String(localized: "없음")
        }
    }

    private static func time(_ date: Date?) -> String {
        date.map { $0.formatted(date: .omitted, time: .standard) } ?? "—"
    }

    private static func label(_ reason: HoldReason) -> String {
        switch reason {
        case .silence: String(localized: "무음")
        case .stalled: String(localized: "멈춤")
        case .createFailed: String(localized: "만들기 실패")
        }
    }

    private static func probeSummary(_ store: SystemAudioPermissionStore) -> String {
        let result: String
        switch store.lastResult {
        case .granted?: result = String(localized: "허용")
        case .failed(let stage, let status)?: result = String(localized: "실패 (\(stage), \(String(status)))")
        case .timedOut?: result = String(localized: "시간 초과")
        case nil: result = store.answer == false ? String(localized: "무음 감시가 거부로 판정") : String(localized: "기록 없음")
        }
        return store.lastAt.map { "\(result) · \(time($0))" } ?? result
    }

    private static func label(_ status: TemperatureRowStatus) -> String {
        switch status {
        case .used: String(localized: "집계")
        case .notAggregated: ""
        case .invalid: String(localized: "무효")
        }
    }
}
