import AchirdCore
import AppKit
import SwiftUI

// 설정 화면이 공유하는 부품과 한국어 표시 이름.

struct SettingsForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(sections: content) { section in
                    VStack(alignment: .leading, spacing: 7) {
                        section.header
                            .font(.headline)
                            .padding(.horizontal, 4)
                            .accessibilityAddTraits(.isHeader)
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(section.content.enumerated()), id: \.element.id) { index, row in
                                if index > 0, !row.containerValues.isNote { Divider().opacity(0.7) }
                                row
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.035)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
                        section.footer
                            .padding(.horizontal, 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .toggleStyle(SettingsSwitchStyle())
            .labeledContentStyle(SettingsRowStyle())
            .padding(24)
        }
    }
}

extension ContainerValues {
    /// 설명 문구. 위 줄에 딸린 글이라 사이에 선을 긋지 않는다.
    @Entry var isNote = false
}

/// 이름은 왼쪽, 선택 상자는 내용만큼의 폭으로 오른쪽 끝.
struct SettingsPicker<Value: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder let options: Options

    init(_ title: String, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title
        _selection = selection
        self.options = options()
    }

    var body: some View {
        LabeledContent(title) {
            Picker(title, selection: $selection) { options }.labelsHidden().fixedSize()
        }
    }
}

/// 이름은 왼쪽, 값·단추는 스위치와 같은 오른쪽 끝.
private struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content.multilineTextAlignment(.trailing)
        }
    }
}

private struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { configuration.isOn.toggle() }
        }
        .toggleStyle(.switch)
    }
}

// MARK: - 표시 이름

extension WidgetID {
    var title: String {
        switch self {
        case .music: String(localized: "음악")
        case .battery: String(localized: "배터리")
        case .shelf: String(localized: "파일 선반")
        case .clipboard: String(localized: "클립보드")
        case .weather: String(localized: "날씨")
        case .system: String(localized: "시스템 상태")
        case .storage: String(localized: "저장공간")
        case .claude: "Claude Code"
        case .gemini: AgentBrand.gemini.name
        case .gpt: AgentBrand.gpt.name
        }
    }
}

extension ActivityKind {
    var title: String {
        switch self {
        case .fileDrag: String(localized: "파일 선반")
        case .taskProgress: String(localized: "작업 진행률")
        case .batteryLow: String(localized: "배터리 부족 경고")
        case .tempAlert: String(localized: "CPU 온도 경고")
        case .power: String(localized: "충전·전원 변화")
        case .musicPeek: String(localized: "곡 변경 띠")
        case .music: String(localized: "음악 재생")
        case .camera: String(localized: "카메라 사용 중")
        case .microphone: String(localized: "마이크 사용 중")
        case .caffeine: String(localized: "잠자기 방지")
        case .timer: String(localized: "타이머")
        case .earphone: String(localized: "이어폰 연결")
        case .claude: String(localized: "Claude Code 작업")
        case .gemini: String(localized: "Antigravity 작업")
        case .gpt: String(localized: "Codex 작업")
        }
    }

    var detail: String {
        switch self {
        case .fileDrag: String(localized: "파일을 끌고 노치 근처에 오면 \"여기에 놓기\", 담거나 다운로드가 끝나면 잠깐")
        case .taskProgress: String(localized: "글자 추출·용량 줄이기·DMG 설치 진행과 타이머·Claude Code·Antigravity·Codex 끝남·비·눈 알림")
        case .batteryLow: String(localized: "20%·10% 이하일 때")
        case .tempAlert: String(localized: "온도 기준은 \"시스템·저장공간\"에서 정합니다. 기본 꺼짐")
        case .power: String(localized: "전원 연결·분리, 충전 시작 때 배터리 %")
        case .musicPeek: String(localized: "곡이 바뀌면 접힌 노치 아래로 3초간 \"제목 - 아티스트\". 펼쳐 있을 때는 띄우지 않습니다")
        case .music: String(localized: "재생 중 앨범아트와 움직이는 막대")
        case .camera: String(localized: "어느 앱이든 카메라를 켜면 노치 왼쪽 위성에 초록 카메라. 어느 앱인지는 알 수 없습니다")
        case .microphone: String(localized: "어느 앱이든 마이크를 켜면 노치 왼쪽 위성에 주황 마이크. 포인터를 올리면 앱 이름")
        case .caffeine: String(localized: "잠자기 방지를 켠 동안 노치 왼쪽 위성에 컵. 포인터를 올리면 남은 시간")
        case .timer: String(localized: "도는 동안 노치 왼쪽 위성에 남은 분. 켜는 곳은 펼친 노치 오른쪽 위와 메뉴바")
        case .earphone: String(localized: "블루투스 이어폰·스피커가 연결되면 이름과 배터리 %를 5초쯤. 배터리는 기종에 따라 나오지 않습니다")
        case .claude: String(localized: "Claude Code 세션이 일하거나 승인을 기다리는 동안 노치 왼쪽 위성에 세션 수. 누르면 Claude Code 페이지")
        case .gemini: String(localized: "Antigravity 세션이 일하거나 승인을 기다리는 동안 노치 왼쪽 위성에 세션 수. 누르면 Antigravity 페이지")
        case .gpt: String(localized: "Codex 세션이 일하거나 승인을 기다리는 동안 노치 왼쪽 위성에 세션 수. 누르면 Codex 페이지")
        }
    }
}

extension MusicSourceKind {
    var title: String {
        switch self {
        case .pear: "Pear (YouTube Music)"
        case .nowPlaying: String(localized: "시스템 Now Playing")
        }
    }
}

extension SystemItem {
    /// 카드와 설정에 보이는 순서.
    static let shownOrder: [SystemItem] = [.cpu, .gpu, .memory, .temperature, .network, .disk]

    var title: String {
        switch self {
        case .cpu: String(localized: "CPU 사용률")
        case .temperature: String(localized: "CPU 온도")
        case .gpu: String(localized: "GPU 사용률")
        case .memory: String(localized: "메모리")
        case .network: String(localized: "네트워크 속도")
        case .disk: String(localized: "디스크 속도")
        }
    }
}

/// 현재 값이 고정 선택지에 없어도(손으로 고친 설정) 선택지에 넣어 Picker 가 빈 칸이 되지 않게 한다.
func choices<T: Comparable>(_ fixed: [T], including current: T) -> [T] {
    fixed.contains(current) ? fixed : (fixed + [current]).sorted()
}

// MARK: - 켜기/끄기 + 순서 바꾸기 목록

extension SettingsStore {
    /// 줄을 켜 두어도 연동을 끈 AI 는 나오지 않는다. 위젯과 라이브 액티비티의 AI 이름은 같다.
    func offNote(_ id: String) -> String? {
        let off = AgentBrand(rawValue: id).map { !settings[agent: $0].enabled } ?? (id == WidgetID.claude.rawValue && !settings.claudeEnabled)
        return off ? String(localized: "AI 연결에서 꺼짐") : nil
    }

    /// 위성에서 숨긴 종류의 안내. 스위치를 껐다 켜거나 메뉴에서 되돌린다.
    func hiddenNote(_ kind: ActivityKind) -> String? {
        guard settings.enabledActivities.contains(kind), let end = settings.hiddenBubbles[kind], end > .now else { return nil }
        return end == .distantFuture ? String(localized: "위성에서 숨김. 껐다 켜면 다시 보입니다")
            : String(localized: "위성에서 \(end.formatted(date: .omitted, time: .shortened))까지 숨김. 껐다 켜면 다시 보입니다")
    }
}

struct ReorderRow: Identifiable {
    let id: String
    var title: String
    var detail: String?
    var isOn: Bool
}

/// 줄 아무 데나 잡아 끌면 그 줄이 포인터를 따라오고 다른 줄이 비켜서는 목록. 스위치로 켜고 끈다.
/// 끌지 못하는 사용자는 오른쪽 클릭 메뉴와 손쉬운 사용 동작으로 옮긴다.
/// 움직임(1:1 로 따라오기, 비켜서기, 강성 1156·감쇠 68 의 착지, 들린 줄 바탕)은 uiarc `reorderable-list`(MIT, Elia Kuratli)를 SwiftUI 로 옮긴 것이다.
struct ReorderableToggleRows: View {
    let rows: [ReorderRow]
    let onToggle: (String, Bool) -> Void
    let onMove: (IndexSet, Int) -> Void

    private struct Lift: Equatable {
        var id: String
        var offset: CGFloat
        var landing = false
    }

    @State private var lift: Lift?
    @State private var heights: [String: CGFloat] = [:]
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let space = "reorder"
    private static let settle = Animation.interpolatingSpring(stiffness: 1156, damping: 68)

    private var from: Int? { lift.flatMap { lift in rows.firstIndex { $0.id == lift.id } } }
    private var target: Int? {
        guard let lift, let from else { return nil }
        return dragTarget(from: from, offset: lift.offset, heights: rows.map { heights[$0.id] ?? 0 })
    }

    var body: some View {
        let from = from, target = target
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                let lifted = lift?.id == row.id
                line(row, index: index, lifted: lifted)
                    .overlay(alignment: .top) {
                        Divider().opacity(showsDivider(index, from: from, target: target) ? 0.7 : 0)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[row.id] = $0 }
                    .offset(y: lifted ? lift?.offset ?? 0 : aside(index, from: from, target: target))
                    .animation(lifted || lift == nil || reduceMotion ? nil : Self.settle, value: target)
                    .zIndex(lifted ? 1 : 0)
            }
        }
        .coordinateSpace(.named(Self.space))
        .padding(.vertical, -8)
    }

    private func line(_ row: ReorderRow, index: Int, lifted: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(lifted || hovered == row.id ? .secondary : .tertiary)
                .accessibilityHidden(true)
            Toggle(isOn: Binding(get: { row.isOn }, set: { onToggle(row.id, $0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title)
                    if let detail = row.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityAction(named: Text("위로")) { move(index, by: -1) }
            .accessibilityAction(named: Text("아래로")) { move(index, by: 1) }
        }
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(lifted ? AnyShapeStyle(.background) : AnyShapeStyle(.primary.opacity(hovered == row.id && lift == nil ? 0.05 : 0)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(lifted ? 0.14 : 0)))
                .shadow(color: .black.opacity(lifted ? 0.22 : 0), radius: 8, y: 3)
                .padding(.horizontal, -8)
        }
        .contentShape(Rectangle().inset(by: -4))
        .onHover { inside in
            if inside { hovered = row.id } else if hovered == row.id { hovered = nil }
        }
        .pointerStyle(lifted ? .grabActive : .grabIdle)
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
            .onChanged { drag in
                if lift?.landing == true { land() } // 놓인 줄이 자리를 잡기 전에 다시 잡았다.
                lift = Lift(id: row.id, offset: drag.translation.height)
            }
            .onEnded { _ in drop() })
        .contextMenu {
            Button("위로") { move(index, by: -1) }.disabled(index == 0)
            Button("아래로") { move(index, by: 1) }.disabled(index == rows.count - 1)
        }
    }

    /// 들린 줄과 그 바로 아래에는 선을 긋지 않는다.
    private func showsDivider(_ index: Int, from: Int?, target: Int?) -> Bool {
        guard let from, let target else { return index > 0 }
        guard index != from else { return false }
        let place = index + (index > from && index <= target ? -1 : index < from && index >= target ? 1 : 0)
        return place > 0 && place != target + 1
    }

    /// 들린 줄이 지나간 만큼 비켜서는 거리.
    private func aside(_ index: Int, from: Int?, target: Int?) -> CGFloat {
        guard let from, let target else { return 0 }
        let height = heights[rows[from].id] ?? 0
        return index > from && index <= target ? -height : index < from && index >= target ? height : 0
    }

    private func drop() {
        guard let from, let target else { return lift = nil }
        let slot = target > from ? rows[(from + 1) ... target].reduce(0) { $0 + (heights[$1.id] ?? 0) }
            : -rows[target ..< from].reduce(0) { $0 + (heights[$1.id] ?? 0) }
        guard !reduceMotion else { return land() }
        withAnimation(Self.settle) {
            lift?.offset = slot
            lift?.landing = true
        } completion: {
            if lift?.landing == true { land() }
        }
    }

    /// 실제 순서를 바꾼다. 화면의 줄은 이미 그 자리에 있으므로 움직이지 않는다.
    private func land() {
        guard let from, let target else { return lift = nil }
        withTransaction(Transaction(animation: nil)) {
            lift = nil
            if from != target { onMove([from], dropMoveOffset(from: from, onto: target)) }
        }
    }

    private func move(_ index: Int, by step: Int) {
        guard rows.indices.contains(index + step) else { return }
        withAnimation(reduceMotion ? nil : Self.settle) { onMove([index], dropMoveOffset(from: index, onto: index + step)) }
    }
}

// MARK: - 단축키 기록 필드

/// 단추를 눌러 기록 상태로 들어가 ⌃ ⌥ ⌘ 중 하나 이상과 함께 키를 누르면 그 조합을 저장한다. Esc 는 취소.
/// 이미 등록된 전역 단축키(다른 기능의 것 포함)는 시스템이 먼저 가져가 여기까지 오지 않는다.
struct HotkeyRecorder: View {
    @Binding var hotkey: Hotkey
    let defaultValue: Hotkey
    let others: [(hotkey: Hotkey, name: String)]
    @State private var recording = false
    @State private var warning: String?
    @State private var monitor: Any?
    /// 기록을 시작한 설정 창. 다른 창(노치·선택 창)의 키는 가로채지 않는다.
    @State private var window: NSWindow?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack {
                Button(recording ? String(localized: "키를 누르세요… (Esc 취소)") : hotkey.displayString) { recording ? stop() : start() }
                    .frame(minWidth: 150, alignment: .trailing)
                    .accessibilityLabel("단축키 기록, 지금 \(hotkey.displayString)")
                Button("기본값") { hotkey = defaultValue }
                    .disabled(hotkey == defaultValue || recording)
            }
            if let warning {
                Text(warning).font(.caption).foregroundStyle(.orange)
            } else if let other = others.first(where: { $0.hotkey == hotkey }) {
                Text("\"\(other.name)\" 단축키와 겹칩니다. 다른 조합을 지정하세요.")
                    .font(.caption).foregroundStyle(.orange)
            } else if HotkeyFailures.shared.failed.contains(hotkey) {
                Text("시스템에 등록하지 못해 동작하지 않습니다. 다른 조합을 지정하세요.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if let window, note.object as? NSWindow === window { stop() }
        }
    }

    private func start() {
        guard let target = NSApp.keyWindow else { return }
        window = target
        warning = nil
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let ours = MainActor.assumeIsolated {
                guard event.window === target else { return false }
                handle(event)
                return true
            }
            return ours ? nil : event // 기록 중인 창의 키는 소리가 나지 않게 삼킨다.
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window = nil
        recording = false
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let candidate = Hotkey(keyCode: UInt32(event.keyCode),
                               modifiers: Hotkey.modifierMask(command: flags.contains(.command), shift: flags.contains(.shift),
                                                              option: flags.contains(.option), control: flags.contains(.control)))
        if candidate.cancelsRecording {
            warning = nil
            stop()
            return
        }
        guard candidate.isAcceptableGlobal else {
            warning = String(localized: "⌃ ⌥ ⌘ 중 하나를 함께 눌러야 합니다 (그냥 글자 키는 타이핑을 가로챕니다).")
            return
        }
        hotkey = candidate
        warning = nil
        stop()
    }
}

// MARK: - 작은 부품

/// 값과 올림·내림 단추가 나란히 오른쪽 끝에 오는 줄.
struct StepperRow<Value: Strideable>: View {
    let title: String
    @Binding var value: Value
    let range: ClosedRange<Value>
    let step: Value.Stride
    let text: String

    init(title: String, value: Binding<Value>, in range: ClosedRange<Value>, step: Value.Stride, text: String) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.text = text
    }

    var body: some View {
        LabeledContent(title) {
            Text(text).monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
            Stepper(title, value: $value, in: range, step: step)
                .labelsHidden()
                .accessibilityValue(text)
        }
    }
}

/// 칸마다 멈추지만 눈금은 그리지 않는 막대. `step:` 을 주면 macOS 가 굵은 눈금을 칸마다 그린다.
struct SteppedSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        Slider(value: Binding(get: { value }, set: { set($0) }), in: range)
            .accessibilityAdjustableAction { set(value + ($0 == .increment ? step : -step)) }
    }

    private func set(_ new: Double) {
        let snapped = min(max((new / step).rounded() * step, range.lowerBound), range.upperBound)
        if snapped != value { value = snapped }
    }
}

/// 훅을 받는 로컬 서버가 멈춰 있을 때만 보이는 줄. 세션 목록은 파일로 갱신돼 겉으로는 멀쩡해 보인다.
struct ConnectionProblemRow: View {
    let problem: String?
    var body: some View {
        if let problem {
            Label("승인·질문을 받지 못하고 있습니다: \(problem). 5초마다 다시 시도합니다.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }
}

/// 설정 화면 맨 아래 설명 문구.
struct FootNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        // `코드` 표시가 있을 때만 마크다운으로 읽는다(주소가 링크로 바뀌지 않게).
        (text.contains("`") ? Text(LocalizedStringKey(text)) : Text(text)).font(.caption).foregroundStyle(.primary.opacity(0.65))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerValue(\.isNote, true)
    }
}
