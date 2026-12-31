import AchirdCore
import AppKit
import Carbon.HIToolbox
import CoreGraphics

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/System/PlainTextPasteManager.swift, Sapphire/System/GlobalEventTap.swift (AGPL-3.0):
//   keyDown 만 받는 `CGEventTap`, 합성 이벤트에 `eventSourceUserData` 표식을 달아 자기 입력을 건너뛰는 방식,
//   `CGEventSource(.hidSystemState)` + `post(tap: .cghidEventTap)` 로 키를 보내는 방식.
//   Sapphire 의 탭 중앙 관리자(우선순위·격리·복구)는 가져오지 않았다. 탭이 시간 초과로 꺼지면 다시 켜기만 한다.

enum SyntheticKeys {
    /// 이 앱이 합성한 키 이벤트에 붙이는 표식. 스니펫 탭이 자기 입력을 다시 읽지 않게 한다.
    static let marker: Int64 = 0x4143_4844_4E58

    /// `proxy` 가 있으면(이벤트 탭 콜백 안) 그 탭 자리에 넣는다: 아직 탭에 오지 않은 키보다 먼저 앱에 닿는다.
    /// `source` 를 주면 그것으로 만든다(스니펫 탭은 키를 삼키기 전에 만들어 둔다).
    private static func post(keyCode: CGKeyCode, flags: CGEventFlags = [], unicode: [UniChar]? = nil,
                             source: CGEventSource? = nil, via proxy: CGEventTapProxy? = nil) {
        guard let source = source ?? CGEventSource(stateID: .hidSystemState) else { return }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            event.flags = flags
            if let unicode { event.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode) }
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            if let proxy { event.tapPostEvent(proxy) } else { event.post(tap: .cghidEventTap) }
        }
    }

    static func postCommandV(source: CGEventSource? = nil, via proxy: CGEventTapProxy? = nil) {
        post(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand, source: source, via: proxy)
    }
    static func postBackspace(source: CGEventSource? = nil, via proxy: CGEventTapProxy? = nil) {
        post(keyCode: CGKeyCode(kVK_Delete), source: source, via: proxy)
    }

    /// 글자 키 없이 유니코드 문자열을 입력한다. 이벤트 하나에 담을 수 있는 길이가 짧아 16 UTF-16 단위 안팎으로 끊는다.
    static func type(_ text: String, source: CGEventSource? = nil, via proxy: CGEventTapProxy? = nil) {
        var chunk: [UniChar] = []
        for character in text {
            let units = Array(String(character).utf16)
            if chunk.count + units.count > 16 {
                post(keyCode: 0, unicode: chunk, source: source, via: proxy)
                chunk = []
            }
            chunk += units
        }
        if !chunk.isEmpty { post(keyCode: 0, unicode: chunk, source: source, via: proxy) }
    }
}

/// 스니펫 붙여넣기가 빌려 쓰는 `NSPasteboard.general`. 항목·타입을 그대로 읽고 쓴다.
@MainActor
private final class GeneralPasteboard: SnippetPasteboard {
    private let board = NSPasteboard.general

    var changeCount: Int { board.changeCount }

    func items() -> [[String: Data]] {
        (board.pasteboardItems ?? []).map { item in
            Dictionary(item.types.compactMap { type in item.data(forType: type).map { (type.rawValue, $0) } },
                       uniquingKeysWith: { first, _ in first })
        }
    }

    func items(maxBytes: Int) -> [[String: Data]]? {
        var result: [[String: Data]] = []
        var total = 0
        for item in board.pasteboardItems ?? [] {
            var map: [String: Data] = [:]
            for type in item.types where map[type.rawValue] == nil {
                guard let data = item.data(forType: type) else { continue }
                // 상한을 넘는 순간 남은 타입·항목 읽기를 멈춰 이벤트 탭 정지를 줄인다.
                total += data.count
                if total > maxBytes { return nil }
                map[type.rawValue] = data
            }
            result.append(map)
        }
        return result
    }

    func replace(with items: [[String: Data]]) -> Int {
        board.clearContents()
        let objects = items.filter { !$0.isEmpty }.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: .init(type)) }
            return item
        }
        if !objects.isEmpty { board.writeObjects(objects) }
        return board.changeCount
    }
}

/// 설정에 등록한 트리거를 치면 지우고 대체 문구를 입력한다. 기본은 꺼짐이며 켜져 있고 스니펫과 권한이 있을 때만 탭을 만든다.
/// 입력 모니터링 + 손쉬운 사용 권한이 필요하다. 권한 확인(`start`)은 창을 띄우지 않는다. 요청은 켜져 있고 스니펫이 있게 되는 순간 `PermissionCenter` 가 한다.
/// 암호 입력창처럼 보안 입력 모드이면 키가 탭에 오지 않고, 이 앱은 그래도 버퍼를 비운다.
/// 이벤트 로그에는 개수만 남기고 트리거·문구는 남기지 않는다.
/// 대체 문구는 자판(ABC 등)이면 유니코드 키 이벤트로, 입력기(한글 등)이면 클립보드에 잠깐 넣고 ⌘V 로 넣은 뒤 클립보드를 되돌린다(`snippetInsertion`).
@MainActor
final class SnippetExpander {
    private let settings: SettingsStore
    private let eventLog: EventLog
    /// 붙여넣기로 빌린 클립보드 쓰기(대체 글·원본 되돌리기)를 기록 밖에 둔다.
    private let clipboard: ClipboardMonitor
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var buffer = SnippetBuffer()
    private var appSwitchObserver: NSObjectProtocol?
    private let pasteSwap = SnippetPasteSwap(board: GeneralPasteboard())
    /// ⌘V 를 보낸 뒤 앱이 클립보드를 읽을 때까지 기다렸다가 되돌린다(espanso 기본값 300 ms 보다 넉넉히).
    private static let restoreDelay: TimeInterval = 0.5

    init(settings: SettingsStore, eventLog: EventLog, clipboard: ClipboardMonitor) {
        self.settings = settings
        self.eventLog = eventLog
        self.clipboard = clipboard
    }

    /// keyDown + 마우스 누름(캐럿 위치가 바뀌므로 버퍼를 비운다).
    private static let eventMask: CGEventMask = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        .reduce(CGEventMask(0)) { $0 | CGEventMask(1) << CGEventMask($1.rawValue) }

    var isRunning: Bool { tap != nil }

    /// 입력 모니터링은 권한 화면과 같은 값(`SystemPermissions.inputMonitoringAnswer`)을 본다.
    static var hasPermissions: Bool { SystemPermissions.inputMonitoringAnswer == true && AXIsProcessTrusted() }

    /// 스니펫이 켜져 있고 하나라도 있고 권한이 있으면 탭을 만들고 true. 꺼져 있거나 비었거나 권한이 없으면 아무 것도 만들지 않고 false.
    @discardableResult
    func start() -> Bool {
        guard settings.settings.snippetsActive else { return false }
        if tap != nil { return true }
        guard Self.hasPermissions else {
            eventLog.log("snippets", "start", ["ok": "no", "reason": "permission"])
            return false
        }
        let callback: CGEventTapCallBack = { proxy, type, event, refcon in
            if let refcon {
                let expander = Unmanaged<SnippetExpander>.fromOpaque(refcon).takeUnretainedValue()
                // 런루프 소스를 메인 런루프에 달았으므로 콜백은 메인 스레드에서 돈다.
                let swallow = MainActor.assumeIsolated { expander.handle(type: type, event: event, proxy: proxy) }
                if swallow { return nil }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: Self.eventMask,
                                          callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            eventLog.log("snippets", "start", ["ok": "no", "reason": "tap"])
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        buffer = SnippetBuffer()
        // 앱을 바꾸면 캐럿이 다른 곳이므로 버퍼를 비운다.
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.buffer = SnippetBuffer() }
        }
        eventLog.log("snippets", "start", ["ok": "yes", "count": String(settings.settings.snippets.count)])
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        if let appSwitchObserver { NSWorkspace.shared.notificationCenter.removeObserver(appSwitchObserver) }
        appSwitchObserver = nil
        buffer = SnippetBuffer()
        eventLog.log("snippets", "stop")
    }

    // MARK: 이벤트

    /// 이 키 이벤트를 앱에 보내지 않고 삼키면 true(트리거를 끝낸 키).
    private func handle(type: CGEventType, event: CGEvent, proxy: CGEventTapProxy) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            buffer = SnippetBuffer()
            return false
        }
        guard settings.settings.snippetsEnabled else { return false }
        // 마우스 누름 등 키가 아닌 입력과 이 앱이 합성한 키는 버퍼에 넣지 않는다(앞의 것은 버퍼도 비운다).
        guard type == .keyDown else { buffer = SnippetBuffer(); return false }
        guard event.getIntegerValueField(.eventSourceUserData) != SyntheticKeys.marker else { return false }
        // 보안 입력 모드이면 글자를 읽기 전에 버퍼를 비운다.
        if IsSecureEventInputEnabled() { buffer = SnippetBuffer(); return false }
        // 설정과 비활성 클립보드 선택 창에서는 트리거도 그대로 입력할 수 있어야 한다.
        if NSApp.isActive || NSApp.keyWindow is PickerPanel { buffer = SnippetBuffer(); return false }
        let key = Self.typedKey(for: event)
        guard let hit = buffer.handle(key, snippets: settings.settings.snippets), case .text(let typed) = key else { return false }
        // 키를 삼킨 뒤 이벤트를 못 만들면 글자만 사라진다. 먼저 만들어 보고, 안 되면 키를 그대로 보낸다.
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let insertion = snippetInsertion(inputSourceType: Self.inputSourceType)
        // 빠른 입력에서 뒤따르는 키(공백 등)가 지우기보다 먼저 앱에 닿아 같이 지워지던 경쟁을 없앤다:
        // 마지막 키는 삼키고, 지우기·대체 문구를 이 탭 자리에 바로 넣는다(아직 탭에 오지 않은 키보다 앞선다). 이 탭은 자기가 넣은 이벤트를 다시 받지 않는다.
        let replacement = snippetReplacement(deleteCount: hit.deleteCount, text: hit.text, swallowing: typed)
        var generation: Int?
        if insertion == .paste, !replacement.text.isEmpty {
            // 원본이 너무 커 빌릴 수 없으면 펼치지 않고 친 글자를 그대로 둔다. 글자 입력으로 바꾸면 입력기가 다시 조합해 다른 글이 된다.
            generation = clipboard.lend { pasteSwap.put(replacement.text) }
            guard generation != nil else { eventLog.log("snippets", "expand", ["via": "clipboardTooLarge"]); return false }
        }
        eventLog.log("snippets", "expand", ["delete": String(hit.deleteCount), "len": String(hit.text.count),
                                            "via": insertion == .paste ? "paste" : "type"])
        // ⌫ 는 입력기를 거친다: 조합 중인 자모는 입력기가 한 키씩 지우고, 확정된 글자는 앱이 지운다. 삼킨 마지막 키는 입력기에 가지 않았다.
        for _ in 0..<replacement.backspaces { SyntheticKeys.postBackspace(source: source, via: proxy) }
        if insertion == .typeUnicode {
            SyntheticKeys.type(replacement.text, source: source, via: proxy)
        } else if let generation {
            SyntheticKeys.postCommandV(source: source, via: proxy)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.clipboard.lend { self.pasteSwap.restore(generation: generation) }
                }
            }
        }
        return true
    }

    /// 활성 입력 소스의 종류(`kTISPropertyInputSourceType`). TIS 는 메인 스레드에서만 부른다(탭 콜백은 메인 런루프).
    private static var inputSourceType: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    private static func typedKey(for event: CGEvent) -> TypedKey {
        var length = 0
        var units = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        return TypedKey.from(keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                             command: event.flags.contains(.maskCommand), control: event.flags.contains(.maskControl),
                             option: event.flags.contains(.maskAlternate),
                             text: String(utf16CodeUnits: units, count: length))
    }
}
